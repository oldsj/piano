// Package auth decides who is calling `app serve` and what they may do. One mode per install,
// with no default:
//
//   - oidc: the app is an OIDC relying party. A login makes a server-side session; the browser
//     holds only its random id, in a __Host- cookie (Secure, HttpOnly, SameSite=Lax).
//   - proxy: a sign-in proxy in front of the app names the user in a header, believed only from
//     the proxy's addresses.
//   - none: anyone who can reach the server may read; nobody may write.
//
// In every mode a machine may send a bearer token (`app token create`), stored only as a hash and
// scoped read or write. Refusals are 401, 403 and 429 in the JSON error shape. Cross-site writes
// are refused before this package sees them, by http.CrossOriginProtection in internal/server.
package auth

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/db/dbq"
	"app/internal/httpx"
)

// The modes.
const (
	ModeOIDC  = "oidc"
	ModeProxy = "proxy"
	ModeNone  = "none"
)

// Cookie names. The __Host- prefix makes the browser refuse them unless Secure, Path=/ and with
// no Domain, so no other host can set or read them.
const (
	SessionCookie = "__Host-session"
	LoginCookie   = "__Host-login"
)

// LoginPath is where a browser starts an OIDC login.
const LoginPath = "/auth/login"

// Limits, per minute: writes per caller, and requests to the /auth routes per client address.
const (
	WritesPerMinute = 60
	LoginsPerMinute = 20
)

// Identity is who is calling.
type Identity struct {
	// Name is the session's subject ("sub:<subject>" or "email:<address>"), the proxy's user, the
	// token's name, or "anonymous".
	Name string
	// Kind is session, proxy, token or none.
	Kind string
	// Write: may use the operations that change something.
	Write bool
	// Person is whose data the caller's writes become: the session's or the proxy's name, or the
	// person a token was made for. Empty for a token of its own and for "anonymous".
	Person string
}

// Owner is the name a row this caller writes is stored under (its owner column).
func (id Identity) Owner() string {
	if id.Person != "" {
		return id.Person
	}
	return id.Name
}

// Claims are what a login proved, from a verified ID token.
type Claims struct {
	Subject       string
	Email         string
	EmailVerified bool
}

// Provider is the OIDC relying party (internal/oidc). It verifies the ID token's signature,
// issuer, audience, expiry and nonce.
type Provider interface {
	AuthCodeURL(state, nonce, verifier string) string
	Exchange(ctx context.Context, code, verifier, nonce string) (Claims, error)
}

// Config is an install's auth.
type Config struct {
	Mode string
	// AllowedSubjects and AllowedEmails: who may log in (oidc) or be named by the proxy (proxy,
	// AllowedSubjects only; empty there means anyone the proxy names).
	AllowedSubjects []string
	AllowedEmails   []string
	// ProxyHeader and ProxyCIDRs: the header naming the user, and the peers it is believed from.
	ProxyHeader string
	ProxyCIDRs  []netip.Prefix
	// SessionIdle and SessionMax: a session ends after this long unused, or this long after login.
	SessionIdle time.Duration
	SessionMax  time.Duration
	// Provider is required in oidc mode.
	Provider Provider
}

// Auth identifies callers and serves the /auth routes.
type Auth struct {
	cfg    Config
	log    *slog.Logger
	q      *dbq.Queries // nil: no tokens, no sessions
	writes *httpx.RateLimiter
	logins *httpx.RateLimiter
	now    func() time.Time
}

// New makes an Auth. pool is where sessions and tokens live. Without it no token or session is
// accepted (oidc mode needs it).
func New(log *slog.Logger, cfg Config, pool *pgxpool.Pool) (*Auth, error) {
	switch cfg.Mode {
	case ModeOIDC:
		if cfg.Provider == nil || pool == nil {
			return nil, errors.New("auth: oidc needs a provider and a database")
		}
		if len(cfg.AllowedSubjects)+len(cfg.AllowedEmails) == 0 {
			return nil, errors.New("auth: oidc needs at least one allowed subject or email")
		}
	case ModeProxy:
		if cfg.ProxyHeader == "" || len(cfg.ProxyCIDRs) == 0 {
			return nil, errors.New("auth: proxy needs a header and the proxy's addresses")
		}
	case ModeNone:
	default:
		return nil, errors.New("auth: the mode must be oidc, proxy or none")
	}
	if cfg.SessionIdle <= 0 {
		cfg.SessionIdle = 2 * time.Hour
	}
	if cfg.SessionMax <= 0 {
		cfg.SessionMax = 12 * time.Hour
	}
	a := &Auth{
		cfg: cfg, log: log, now: time.Now,
		writes: httpx.NewRateLimiter(WritesPerMinute), logins: httpx.NewRateLimiter(LoginsPerMinute),
	}
	if pool != nil {
		a.q = dbq.New(pool)
	}
	return a, nil
}

// LoginPath is where to send a browser to sign in, or "" when this mode has no sign-in page.
func (a *Auth) LoginPath() string {
	if a.cfg.Mode == ModeOIDC {
		return LoginPath
	}
	return ""
}

type (
	identityKey struct{}
	sessionKey  struct{}
)

// From returns the caller Identify found, if any.
func From(ctx context.Context) (Identity, bool) {
	id, ok := ctx.Value(identityKey{}).(Identity)
	return id, ok
}

// Identify puts the caller, when the request names one, in the context. It refuses nothing but
// a request it could not check (503): whether a route needs a caller is Check's business.
func (a *Auth) Identify(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id, ok, unavailable := a.identify(r)
		if unavailable {
			// Not a 401: the UI answers a 401 by logging in again, which cannot help here.
			httpx.WriteError(w, http.StatusServiceUnavailable, "auth_unavailable", "Could not check the session; try again.")
			return
		}
		ctx := r.Context()
		if c, err := r.Cookie(SessionCookie); err == nil && c.Value != "" && len(c.Value) <= 128 {
			ctx = context.WithValue(ctx, sessionKey{}, Hash(c.Value))
		}
		if ok {
			ctx = context.WithValue(ctx, identityKey{}, id)
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// A Refusal is why Check turned a request away, as the response to send.
type Refusal struct {
	Status        int
	Code, Message string
	// RetryAfter is set on a 429.
	RetryAfter time.Duration
}

func (r *Refusal) Error() string { return "auth: " + r.Code }

// Write sends the refusal in the JSON error shape.
func (r *Refusal) Write(w http.ResponseWriter) {
	if r.RetryAfter > 0 {
		w.Header().Set("Retry-After", httpx.Seconds(r.RetryAfter))
	}
	httpx.WriteError(w, r.Status, r.Code, r.Message)
}

// Check decides whether r, already through Identify, may reach a route that needs a caller. It
// returns nil, or the refusal: 401 without a caller; for any method but GET and HEAD, 403 for a
// caller who may only read and 429 past the write limit.
func (a *Auth) Check(r *http.Request) *Refusal {
	id, ok := From(r.Context())
	if !ok {
		return &Refusal{Status: http.StatusUnauthorized, Code: "unauthorized", Message: "Sign in, or send a valid token."}
	}
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		return nil
	}
	if !id.Write {
		if id.Kind == "token" {
			return &Refusal{Status: http.StatusForbidden, Code: "scope_required", Message: "This token may only read."}
		}
		return &Refusal{Status: http.StatusForbidden, Code: "forbidden", Message: "Writes are off for this install."}
	}
	if ok, wait := a.writes.Allow(id.Kind + ":" + id.Name); !ok {
		return &Refusal{Status: http.StatusTooManyRequests, Code: "rate_limited", Message: "Too many writes; try again in a minute.", RetryAfter: wait}
	}
	return nil
}

// Require is Check as middleware, for routes outside the OpenAPI contract.
func (a *Auth) Require(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if refusal := a.Check(r); refusal != nil {
			refusal.Write(w)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// identify names the caller. unavailable is true when the database could not answer, which is not
// the same as no caller.
func (a *Auth) identify(r *http.Request) (id Identity, ok, unavailable bool) {
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	// A request with an Authorization header is a token request, whatever else it carries.
	if h := r.Header.Get("Authorization"); h != "" {
		t := bearer(h)
		if t == "" || a.q == nil {
			return Identity{}, false, false
		}
		row, err := a.q.UseToken(ctx, Hash(t))
		if err != nil {
			if !errors.Is(err, pgx.ErrNoRows) {
				a.log.WarnContext(ctx, "token check failed", "err_kind", "database")
				return Identity{}, false, true
			}
			return Identity{}, false, false
		}
		return Identity{Name: row.Name, Kind: "token", Write: row.Scope == "write", Person: row.Person.String}, true, false
	}
	switch a.cfg.Mode {
	case ModeOIDC:
		c, err := r.Cookie(SessionCookie)
		if err != nil || c.Value == "" || len(c.Value) > 128 {
			return Identity{}, false, false
		}
		who, err := a.q.TouchSession(ctx, dbq.TouchSessionParams{IDHash: Hash(c.Value), IdleSeconds: a.cfg.SessionIdle.Seconds()})
		if err != nil {
			if !errors.Is(err, pgx.ErrNoRows) {
				a.log.WarnContext(ctx, "session check failed", "err_kind", "database")
				return Identity{}, false, true
			}
			return Identity{}, false, false
		}
		// The allowlist is checked on every request, so removing someone takes effect at once.
		if !a.stillAllowed(who) {
			return Identity{}, false, false
		}
		return Identity{Name: who, Kind: "session", Write: true, Person: who}, true, false
	case ModeProxy:
		name := r.Header.Get(a.cfg.ProxyHeader)
		if name == "" || len(name) > 256 || !a.fromProxy(r) {
			return Identity{}, false, false
		}
		if len(a.cfg.AllowedSubjects) > 0 && !slices.Contains(a.cfg.AllowedSubjects, name) {
			return Identity{}, false, false
		}
		return Identity{Name: name, Kind: "proxy", Write: true, Person: name}, true, false
	case ModeNone:
		return Identity{Name: "anonymous", Kind: "none"}, true, false
	}
	return Identity{}, false, false
}

// fromProxy: the TCP peer, never a forwarded-for header, is one of the proxy's addresses.
func (a *Auth) fromProxy(r *http.Request) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return false
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return false
	}
	ip = ip.Unmap()
	for _, p := range a.cfg.ProxyCIDRs {
		if p.Contains(ip) {
			return true
		}
	}
	return false
}

// A session's subject is stored as "sub:<subject>" or "email:<address>": whichever allowed it.
func (a *Auth) stillAllowed(stored string) bool {
	if s, ok := strings.CutPrefix(stored, "sub:"); ok {
		return slices.Contains(a.cfg.AllowedSubjects, s)
	}
	if e, ok := strings.CutPrefix(stored, "email:"); ok {
		return slices.ContainsFunc(a.cfg.AllowedEmails, func(x string) bool { return strings.EqualFold(x, e) })
	}
	return false
}
