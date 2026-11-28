package auth_test

import (
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
	"pgregory.net/rapid"

	"app/internal/auth"
	"app/internal/testdb"
	"app/internal/testutil/privacy"
)

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

// h is a protected read at GET /r and a write at PUT /w.
func h(a *auth.Auth) http.Handler {
	mux := http.NewServeMux()
	ok := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id, _ := auth.From(r.Context())
		_, _ = io.WriteString(w, id.Kind+":"+id.Name)
	})
	wrote := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id, _ := auth.From(r.Context())
		_, _ = io.WriteString(w, id.Kind+":"+id.Name+" owner="+id.Owner())
	})
	mux.Handle("GET /r", a.Identify(a.Require(ok)))
	mux.Handle("PUT /w", a.Identify(a.Require(wrote)))
	return mux
}

func do(t *testing.T, hh http.Handler, method, path string, set func(*http.Request)) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	req := httptest.NewRequestWithContext(t.Context(), method, path, nil)
	req.RemoteAddr = "10.1.2.3:5555"
	if set != nil {
		set(req)
	}
	hh.ServeHTTP(rec, req)
	return rec
}

// writerPool is the pool an Auth keeps sessions and checks tokens through, as database role
// writer (a missing grant fails the test), and the owner's for setting a test up.
func writerPool(t *testing.T) (owner, writer *pgxpool.Pool) {
	owner = testdb.Migrated(t, "writer")
	return owner, testdb.AsRole(t, owner, "writer")
}

func token(t *testing.T, owner *pgxpool.Pool, name, scope string) string {
	t.Helper()
	tok, hash := auth.NewToken()
	if _, err := owner.Exec(t.Context(), `INSERT INTO api_tokens (name, token_hash, scope) VALUES ($1, $2, $3)`, name, hash, scope); err != nil {
		t.Fatal(err)
	}
	return tok
}

// A token is stored only as its hash; a read token reads but cannot write (403 scope_required); a
// write token writes; a revoked or unknown token is a 401; use moves last_used_at; what a token
// made for a person writes is that person's. The guard sees no token in the logs.
func TestTokens(t *testing.T) {
	g := privacy.NewGuard(t)
	owner, writer := writerPool(t)
	a, err := auth.New(g.Logger(), auth.Config{Mode: auth.ModeNone}, writer)
	if err != nil {
		t.Fatal(err)
	}
	hh := h(a)
	read, write := token(t, owner, "script", "read"), token(t, owner, "mcp", "write")
	g.Forbid(read, write)
	var n int
	if err := owner.QueryRow(t.Context(), `SELECT count(*) FROM api_tokens WHERE position(convert_to($1, 'UTF8') in token_hash) > 0`, read).Scan(&n); err != nil || n != 0 {
		t.Errorf("the token is stored in the clear (%d, %v)", n, err)
	}
	bearer := func(tok string) func(*http.Request) {
		return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+tok) }
	}
	if rec := do(t, hh, "GET", "/r", bearer(read)); rec.Code != 200 || rec.Body.String() != "token:script" {
		t.Errorf("read token GET = %d %s", rec.Code, rec.Body)
	}
	if rec := do(t, hh, "PUT", "/w", bearer(read)); rec.Code != 403 || !strings.Contains(rec.Body.String(), "scope_required") {
		t.Errorf("read token PUT = %d %s", rec.Code, rec.Body)
	}
	if rec := do(t, hh, "PUT", "/w", bearer(write)); rec.Code != 200 || rec.Body.String() != "token:mcp owner=mcp" {
		t.Errorf("write token PUT = %d %s", rec.Code, rec.Body)
	}
	// A token made for a person: the caller is still the token, and what it writes is theirs.
	agent, hash := auth.NewToken()
	g.Forbid(agent)
	if _, err := owner.Exec(t.Context(), `INSERT INTO api_tokens (name, token_hash, scope, person) VALUES ('agent', $1, 'write', $2)`, hash, "email:"+privacy.Synthetic.Emails[0]); err != nil {
		t.Fatal(err)
	}
	if rec := do(t, hh, "PUT", "/w", bearer(agent)); rec.Code != 200 || rec.Body.String() != "token:agent owner=email:"+privacy.Synthetic.Emails[0] {
		t.Errorf("a person's token PUT = %d %s", rec.Code, rec.Body)
	}
	for _, bad := range []string{"app_unknown", "not-a-token", ""} {
		if rec := do(t, hh, "GET", "/r", bearer(bad)); rec.Code != 401 || !strings.Contains(rec.Body.String(), `"unauthorized"`) {
			t.Errorf("token %q = %d %s", bad, rec.Code, rec.Body)
		}
	}
	if _, err := owner.Exec(t.Context(), `UPDATE api_tokens SET revoked_at = now() WHERE name = 'script'`); err != nil {
		t.Fatal(err)
	}
	if rec := do(t, hh, "GET", "/r", bearer(read)); rec.Code != 401 {
		t.Errorf("revoked token = %d", rec.Code)
	}
	if err := owner.QueryRow(t.Context(), `SELECT count(*) FROM api_tokens WHERE last_used_at IS NOT NULL`).Scan(&n); err != nil || n != 3 {
		t.Errorf("tokens with last_used_at = %d, %v", n, err)
	}
}

// Mode none reads and never writes.
func TestNoneReadsOnly(t *testing.T) {
	a, err := auth.New(quiet, auth.Config{Mode: auth.ModeNone}, nil)
	if err != nil {
		t.Fatal(err)
	}
	hh := h(a)
	if rec := do(t, hh, "GET", "/r", nil); rec.Code != 200 {
		t.Errorf("GET = %d", rec.Code)
	}
	if rec := do(t, hh, "PUT", "/w", nil); rec.Code != 403 || !strings.Contains(rec.Body.String(), `"forbidden"`) {
		t.Errorf("PUT = %d %s", rec.Code, rec.Body)
	}
}

// The proxy's header is believed only from the proxy's addresses (the TCP peer; X-Forwarded-For
// counts for nothing), and only for a name on the allowlist when there is one.
func TestProxyHeaderOnlyFromTheProxy(t *testing.T) {
	a, err := auth.New(quiet, auth.Config{
		Mode: auth.ModeProxy, ProxyHeader: "X-Forwarded-User",
		ProxyCIDRs:      []netip.Prefix{netip.MustParsePrefix("10.1.2.0/24")},
		AllowedSubjects: []string{"alice"},
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	hh := h(a)
	user := func(name, peer string) func(*http.Request) {
		return func(r *http.Request) {
			r.Header.Set("X-Forwarded-User", name)
			r.Header.Set("X-Forwarded-For", "10.1.2.3")
			r.RemoteAddr = peer
		}
	}
	if rec := do(t, hh, "GET", "/r", user("alice", "10.1.2.3:1")); rec.Code != 200 || rec.Body.String() != "proxy:alice" {
		t.Errorf("from the proxy = %d %s", rec.Code, rec.Body)
	}
	if rec := do(t, hh, "GET", "/r", user("alice", "10.9.9.9:1")); rec.Code != 401 {
		t.Errorf("spoofed from another peer = %d", rec.Code)
	}
	if rec := do(t, hh, "GET", "/r", user("mallory", "10.1.2.3:1")); rec.Code != 401 {
		t.Errorf("a name not on the allowlist = %d", rec.Code)
	}
	if rec := do(t, hh, "GET", "/r", user("", "10.1.2.3:1")); rec.Code != 401 {
		t.Errorf("no name = %d", rec.Code)
	}
}

// Writes are limited per caller: past the limit a 429 with Retry-After, and one caller's writes
// never count against another's. Reads are not limited here.
func TestWriteRateLimit(t *testing.T) {
	a, err := auth.New(quiet, auth.Config{Mode: auth.ModeProxy, ProxyHeader: "X-User", ProxyCIDRs: []netip.Prefix{netip.MustParsePrefix("10.1.2.0/24")}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	hh := h(a)
	as := func(name string) func(*http.Request) {
		return func(r *http.Request) { r.Header.Set("X-User", name) }
	}
	ok := 0
	for range auth.WritesPerMinute + 10 {
		rec := do(t, hh, "PUT", "/w", as("alice"))
		switch rec.Code {
		case 200:
			ok++
		case 429:
			if !strings.Contains(rec.Body.String(), "rate_limited") || rec.Header().Get("Retry-After") == "" {
				t.Errorf("429: body %s, Retry-After %q", rec.Body, rec.Header().Get("Retry-After"))
			}
		default:
			t.Fatalf("PUT = %d %s", rec.Code, rec.Body)
		}
	}
	if ok != auth.WritesPerMinute {
		t.Errorf("%d writes allowed at once, want %d", ok, auth.WritesPerMinute)
	}
	if rec := do(t, hh, "PUT", "/w", as("bob")); rec.Code != 200 {
		t.Errorf("another caller, with alice over her limit: PUT = %d", rec.Code)
	}
	if rec := do(t, hh, "GET", "/r", as("alice")); rec.Code != 200 {
		t.Errorf("a read by a caller over the write limit = %d", rec.Code)
	}
}

// A session past its idle window or absolute expiry is a 401; the cookie's value is stored only
// as a hash.
func TestSessionExpiry(t *testing.T) {
	owner, writer := writerPool(t)
	a, err := auth.New(quiet, auth.Config{Mode: auth.ModeOIDC, Provider: stub{}, AllowedSubjects: []string{"user-1"}}, writer)
	if err != nil {
		t.Fatal(err)
	}
	hh := h(a)
	for _, tc := range []struct {
		name, lastSeen, expires string
		want                    int
	}{
		{"live", "now()", "now() + interval '1 hour'", 200},
		{"idle", "now() - interval '3 hours'", "now() + interval '1 hour'", 401},
		{"expired", "now()", "now() - interval '1 second'", 401},
	} {
		id := "session-" + tc.name
		if _, err := owner.Exec(t.Context(), `INSERT INTO auth_sessions (id_hash, subject, last_seen_at, expires_at) VALUES ($1, 'sub:user-1', `+tc.lastSeen+`, `+tc.expires+`)`, auth.Hash(id)); err != nil {
			t.Fatal(err)
		}
		rec := do(t, hh, "GET", "/r", func(r *http.Request) { r.AddCookie(&http.Cookie{Name: auth.SessionCookie, Value: id}) })
		if rec.Code != tc.want {
			t.Errorf("%s session = %d, want %d", tc.name, rec.Code, tc.want)
		}
	}
	// Taken off the allowlist: the next request is a 401, without waiting for the session to end.
	b, _ := auth.New(quiet, auth.Config{Mode: auth.ModeOIDC, Provider: stub{}, AllowedSubjects: []string{"someone-else"}}, writer)
	if rec := do(t, h(b), "GET", "/r", func(r *http.Request) { r.AddCookie(&http.Cookie{Name: auth.SessionCookie, Value: "session-live"}) }); rec.Code != 401 {
		t.Errorf("removed from the allowlist = %d", rec.Code)
	}
}

// New refuses a mode without what it needs, and an unknown mode.
func TestNewRefusesIncompleteModes(t *testing.T) {
	_, writer := writerPool(t)
	for name, cfg := range map[string]auth.Config{
		"empty":            {},
		"unknown":          {Mode: "open"},
		"oidc no provider": {Mode: auth.ModeOIDC, AllowedSubjects: []string{"x"}},
		"oidc no allow":    {Mode: auth.ModeOIDC, Provider: stub{}},
		"proxy no cidrs":   {Mode: auth.ModeProxy, ProxyHeader: "X-User"},
	} {
		if _, err := auth.New(quiet, cfg, writer); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

// A session check the database cannot answer is a 503, not a 401: the UI answers a 401 by logging
// in again, which would loop while the database refuses connections.
func TestSessionCheckUnavailable(t *testing.T) {
	owner, _ := writerPool(t)
	down := testdb.AsRole(t, owner, "writer")
	a, err := auth.New(quiet, auth.Config{Mode: auth.ModeOIDC, Provider: stub{}, AllowedSubjects: []string{"user-1"}}, down)
	if err != nil {
		t.Fatal(err)
	}
	down.Close()
	rec := do(t, h(a), "GET", "/r", func(r *http.Request) { r.AddCookie(&http.Cookie{Name: auth.SessionCookie, Value: "any"}) })
	if rec.Code != http.StatusServiceUnavailable || !strings.Contains(rec.Body.String(), `"code":"auth_unavailable"`) {
		t.Errorf("session check with the database down = %d %s, want 503 auth_unavailable", rec.Code, rec.Body)
	}
}

// The permission rule as a property, checked on generated callers and requests (rapid shrinks a
// failure to the smallest case): nobody is a 401; reading is never refused; anything but a GET or
// a HEAD needs a caller who may write (403: scope_required for a token, forbidden otherwise), and
// such a caller is let through until the write limit, then a 429 with Retry-After.
func TestCheckProperties(t *testing.T) {
	rapid.Check(t, func(t *rapid.T) {
		a, err := auth.New(quiet, auth.Config{Mode: auth.ModeNone}, nil)
		if err != nil {
			t.Fatal(err)
		}
		id := auth.Identity{
			Name:  rapid.StringMatching(`[a-z]{1,12}`).Draw(t, "name"),
			Kind:  rapid.SampledFrom([]string{"session", "proxy", "token", "none"}).Draw(t, "kind"),
			Write: rapid.Bool().Draw(t, "write"),
		}
		known := rapid.Bool().Draw(t, "there is a caller")
		method := rapid.SampledFrom([]string{"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"}).Draw(t, "method")
		calls := rapid.IntRange(1, auth.WritesPerMinute+5).Draw(t, "calls")
		for i := range calls {
			r := httptest.NewRequest(method, "/anything", nil)
			if known {
				r = r.WithContext(auth.WithIdentity(r.Context(), id))
			}
			refusal := a.Check(r)
			reads := method == "GET" || method == "HEAD"
			switch {
			case !known:
				if refusal == nil || refusal.Status != 401 {
					t.Fatalf("no caller: %+v, want a 401", refusal)
				}
			case reads:
				if refusal != nil {
					t.Fatalf("a read by %+v was refused: %+v", id, refusal)
				}
			case !id.Write:
				want := "forbidden"
				if id.Kind == "token" {
					want = "scope_required"
				}
				if refusal == nil || refusal.Status != 403 || refusal.Code != want {
					t.Fatalf("a %s by %+v: %+v, want a 403 %s", method, id, refusal, want)
				}
			case i < auth.WritesPerMinute:
				if refusal != nil {
					t.Fatalf("write %d by %+v was refused: %+v", i+1, id, refusal)
				}
			default:
				if refusal == nil || refusal.Status != 429 || refusal.RetryAfter <= 0 {
					t.Fatalf("write %d by %+v, past the limit: %+v, want a 429 with Retry-After", i+1, id, refusal)
				}
			}
		}
	})
}
