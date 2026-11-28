// Package server wires the HTTP stack together and implements api.StrictServerInterface.
package server

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"sync/atomic"
	"time"

	"github.com/getkin/kin-openapi/openapi3filter"
	"github.com/jackc/pgx/v5/pgxpool"
	nethttpmiddleware "github.com/oapi-codegen/nethttp-middleware"

	"app/internal/api"
	"app/internal/auth"
	"app/internal/db/dbq"
	"app/internal/httpx"
	"app/internal/writes"
	"app/web"
)

// MaxBodyBytes caps every API request body.
const MaxBodyBytes = 1 << 20

// Options are the server's settings that are not about who is calling.
type Options struct {
	// AllowedHosts are the Host names answered (httpx.AllowHosts); any other is a 421.
	AllowedHosts []string
	// TrustedProxies are the peers whose X-Forwarded-For is believed, for rate limits only.
	TrustedProxies []netip.Prefix
	// MCP serves the MCP server for agents at /mcp (MCP_ENABLED). Off by default.
	MCP bool
}

// mountMCP is set by mcp.go, which exists only in an app generated with the template's mcp
// option. Without it, turning MCP on is refused at start.
var mountMCP func(s *Server, app *http.ServeMux, api http.Handler)

// Server holds what the handlers need. Its database access is exactly two things: read, which
// queries as database role reader and cannot change anything, and writes, the only way to change
// something, each change with its audit row. It holds no pool: a handler cannot write around
// internal/writes (TestServerReadsAsReaderAndWritesOnlyThroughWrites).
type Server struct {
	log      *slog.Logger
	read     *dbq.Queries
	writes   *writes.Store
	auth     *auth.Auth
	opt      Options
	draining atomic.Bool
}

var _ api.StrictServerInterface = (*Server)(nil)

// New makes a Server. reader is database role reader's pool. w makes the writes. a decides who
// is calling: there is no server without one.
func New(log *slog.Logger, reader *pgxpool.Pool, w *writes.Store, a *auth.Auth, opt Options) *Server {
	return &Server{log: log, read: dbq.New(reader), writes: w, auth: a, opt: opt}
}

// Drain makes /readyz fail, so the load balancer stops sending traffic before shutdown.
func (s *Server) Drain() { s.draining.Store(true) }

// Handler is the whole application: probes, the API under /api, the login routes and the SPA.
func (s *Server) Handler() (http.Handler, error) {
	apiHandler, err := s.apiHandler()
	if err != nil {
		return nil, err
	}

	app := http.NewServeMux()
	app.Handle("/api/", http.StripPrefix("/api", apiHandler))
	// The browser's login redirects (oidc mode only). A sign-in proxy must let these two paths
	// and nothing else of /auth through.
	s.auth.Mount(app)
	if s.opt.MCP {
		if mountMCP == nil {
			return nil, errors.New("MCP_ENABLED: this app was generated without the mcp option (copier update --data mcp=true adds it)")
		}
		mountMCP(s, app, apiHandler)
	}
	app.HandleFunc("/auth/", func(w http.ResponseWriter, _ *http.Request) {
		httpx.WriteError(w, http.StatusNotFound, "not_found", "No such page.")
	})
	app.Handle("/", web.Handler(web.Dist()))

	// Go's CSRF defence: refuses cross-origin unsafe requests using Sec-Fetch-Site and Origin.
	// Together with SameSite=Lax cookies this needs no tokens. A request with neither header
	// (a script with a bearer token) passes: it carries no browser's cookie.
	csrf := http.NewCrossOriginProtection()
	csrf.SetDenyHandler(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		httpx.WriteError(w, http.StatusForbidden, "cross_origin", "Cross-origin request refused.")
	}))

	root := http.NewServeMux()
	// Probes skip the access log and middleware; they would only add noise. The kubelet calls
	// them by pod address, so they are outside the host allowlist too.
	root.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	root.HandleFunc("GET /readyz", s.ready)
	root.Handle("/", httpx.Chain(app,
		httpx.Recover(s.log),
		httpx.ClientIP(s.opt.TrustedProxies),
		httpx.AccessLog(s.log),
		httpx.SecurityHeaders,
		httpx.AllowHosts(s.opt.AllowedHosts),
		csrf.Handler,
	))
	return root, nil
}

func (s *Server) ready(w http.ResponseWriter, r *http.Request) {
	if s.draining.Load() {
		http.Error(w, "draining", http.StatusServiceUnavailable)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if _, err := s.read.Ping(ctx); err != nil {
		http.Error(w, "database unavailable", http.StatusServiceUnavailable)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) apiHandler() (http.Handler, error) {
	spec, err := api.GetSpec()
	if err != nil {
		return nil, err
	}
	spec.Servers = nil // mounted under /api with the prefix stripped

	validator := nethttpmiddleware.OapiRequestValidatorWithOptions(spec, &nethttpmiddleware.Options{
		DoNotValidateServers: true,
		Options: openapi3filter.Options{
			// An operation that declares a security scheme needs a caller, and for anything but
			// a GET a caller who may write. Which scheme it names does not matter: auth.Identify
			// has already decided who is calling.
			AuthenticationFunc: func(_ context.Context, in *openapi3filter.AuthenticationInput) error {
				if refusal := s.auth.Check(in.RequestValidationInput.Request); refusal != nil {
					return refusal
				}
				return nil
			},
		},
		ErrorHandlerWithOpts: s.validationError,
	})

	strict := api.NewStrictHandlerWithOptions(s, nil, api.StrictHTTPServerOptions{
		RequestErrorHandlerFunc: func(w http.ResponseWriter, _ *http.Request, _ error) {
			httpx.WriteError(w, http.StatusBadRequest, "bad_request", "The request body could not be read.")
		},
		ResponseErrorHandlerFunc: func(w http.ResponseWriter, r *http.Request, err error) {
			s.log.ErrorContext(r.Context(), "handler failed", "path", r.URL.Path, "err", err)
			httpx.WriteError(w, http.StatusInternalServerError, "internal", "Something went wrong.")
		},
	})
	handler := api.HandlerWithOptions(strict, api.StdHTTPServerOptions{BaseRouter: http.NewServeMux()})

	return httpx.Chain(handler,
		noStore,
		httpx.MaxBody(MaxBodyBytes),
		s.auth.Identify,
		validator,
	), nil
}

func noStore(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func (s *Server) validationError(_ context.Context, err error, w http.ResponseWriter, _ *http.Request, opts nethttpmiddleware.ErrorHandlerOpts) {
	var secErr *openapi3filter.SecurityRequirementsError
	switch {
	case errors.As(err, &secErr):
		// One refusal per scheme the operation accepts, all the same: auth.Check decided.
		for _, e := range secErr.Errors {
			var refusal *auth.Refusal
			if errors.As(e, &refusal) {
				refusal.Write(w)
				return
			}
		}
		httpx.WriteError(w, http.StatusUnauthorized, "unauthorized", "Sign in, or send a valid token.")
	case opts.MatchedRoute == nil && opts.StatusCode == http.StatusNotFound:
		httpx.WriteError(w, http.StatusNotFound, "not_found", "No such endpoint.")
	case opts.StatusCode == http.StatusMethodNotAllowed:
		httpx.WriteError(w, http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed.")
	default:
		httpx.WriteError(w, http.StatusBadRequest, "invalid_request", validationMessage(err))
	}
}

// validationMessage keeps the first line of the validator's message, which names the field and
// the rule, and drops the schema dump that follows.
func validationMessage(err error) string {
	msg, _, _ := strings.Cut(err.Error(), "\n")
	if len(msg) > 300 {
		msg = msg[:300]
	}
	return msg
}
