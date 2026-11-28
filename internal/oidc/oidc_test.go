package oidc_test

import (
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"app/internal/auth"
	"app/internal/oidc"
	"app/internal/server"
	"app/internal/testdb"
	"app/internal/writes"
)

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

const redirect = "https://app.example/auth/callback"

func provider(t *testing.T, f *fakeProvider) *oidc.Provider {
	t.Helper()
	p, err := oidc.New(t.Context(), f.URL, f.ClientID, f.ClientSecret, redirect, f.Client())
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// login runs the code flow with PKCE against the fake, as a browser would, and returns the
// callback's response.
func login(t *testing.T, h http.Handler, f *fakeProvider) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "https://app.example/auth/login", nil))
	if rec.Code != http.StatusFound {
		t.Fatalf("login = %d", rec.Code)
	}
	cookies := rec.Result().Cookies()
	c := f.Client()
	c.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	req, _ := http.NewRequestWithContext(t.Context(), http.MethodGet, rec.Header().Get("Location"), nil)
	res, err := c.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = res.Body.Close()
	back, err := url.Parse(res.Header.Get("Location"))
	if err != nil || res.StatusCode != http.StatusFound || back.Path != "/auth/callback" {
		t.Fatalf("authorize = %d %v", res.StatusCode, err)
	}
	cb := httptest.NewRequestWithContext(t.Context(), http.MethodGet, back.String(), nil)
	cb.Header.Set("Sec-Fetch-Site", "cross-site") // the provider's redirect is a cross-site navigation
	cb.Header.Set("Sec-Fetch-Mode", "navigate")
	for _, k := range cookies {
		cb.AddCookie(k)
	}
	out := httptest.NewRecorder()
	h.ServeHTTP(out, cb)
	return out
}

func handler(t *testing.T, f *fakeProvider, cfg auth.Config) http.Handler {
	t.Helper()
	owner := testdb.Migrated(t, "reader", "writer")
	writer := testdb.AsRole(t, owner, "writer")
	cfg.Mode, cfg.Provider = auth.ModeOIDC, provider(t, f)
	a, err := auth.New(quiet, cfg, writer)
	if err != nil {
		t.Fatal(err)
	}
	h, err := server.New(quiet, testdb.AsRole(t, owner, "reader"), writes.New(quiet, writer), a, server.Options{AllowedHosts: []string{"app.example"}}).Handler()
	if err != nil {
		t.Fatal(err)
	}
	return h
}

// notes is the status of a read that needs a caller, and me is what /api/me says about the
// request: signed in or not, and where to log in.
func notes(t *testing.T, h http.Handler, session *http.Cookie) int {
	t.Helper()
	rec := get(t, h, "/api/notes", session)
	return rec.Code
}

func me(t *testing.T, h http.Handler, session *http.Cookie) (signedIn bool, name, loginPath string) {
	t.Helper()
	rec := get(t, h, "/api/me", session)
	var out struct {
		SignedIn  bool   `json:"signedIn"`
		Name      string `json:"name"`
		LoginPath string `json:"loginPath"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || rec.Code != http.StatusOK {
		t.Fatalf("/api/me = %d %s (%v)", rec.Code, rec.Body, err)
	}
	return out.SignedIn, out.Name, out.LoginPath
}

func get(t *testing.T, h http.Handler, path string, session *http.Cookie) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "https://app.example"+path, nil)
	if session != nil {
		req.AddCookie(session)
	}
	h.ServeHTTP(rec, req)
	return rec
}

func sessionCookie(rec *httptest.ResponseRecorder) *http.Cookie {
	for _, c := range rec.Result().Cookies() {
		if c.Name == auth.SessionCookie && c.Value != "" {
			return c
		}
	}
	return nil
}

// A login through the fake provider makes a session whose cookie is __Host-, Secure, HttpOnly
// and SameSite=Lax, and the session reads the API; without it the API is a 401 and /api/me says
// where to log in. Logging out ends it, and another site cannot log you out.
func TestLoginMakesASession(t *testing.T) {
	f := newFake(t)
	h := handler(t, f, auth.Config{AllowedSubjects: []string{"user-1"}})
	if code := notes(t, h, nil); code != http.StatusUnauthorized {
		t.Fatalf("before login: /api/notes = %d, want 401", code)
	}
	if in, _, path := me(t, h, nil); in || path != auth.LoginPath {
		t.Fatalf("before login: /api/me says signedIn=%v loginPath=%q", in, path)
	}
	rec := login(t, h, f)
	if rec.Code != http.StatusFound || rec.Header().Get("Location") != "/" {
		t.Fatalf("callback = %d to %q: %s", rec.Code, rec.Header().Get("Location"), rec.Body)
	}
	c := sessionCookie(rec)
	if c == nil || !c.Secure || !c.HttpOnly || c.SameSite != http.SameSiteLaxMode || c.Path != "/" || c.Domain != "" {
		t.Fatalf("session cookie = %+v", c)
	}
	if code := notes(t, h, c); code != http.StatusOK {
		t.Errorf("with the session: /api/notes = %d", code)
	}
	if in, name, _ := me(t, h, c); !in || name != "user-1" {
		t.Errorf("with the session: /api/me says signedIn=%v name=%q", in, name)
	}
	out := func(site string) int {
		rec := httptest.NewRecorder()
		req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "https://app.example/api/auth/logout", nil)
		req.AddCookie(c)
		req.Header.Set("Sec-Fetch-Site", site)
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	if code := out("cross-site"); code != http.StatusForbidden {
		t.Errorf("logout from another site = %d, want 403", code)
	}
	if code := notes(t, h, c); code != http.StatusOK {
		t.Errorf("after another site's logout attempt: /api/notes = %d", code)
	}
	if code := out("same-origin"); code != http.StatusNoContent {
		t.Errorf("logout = %d", code)
	}
	if code := notes(t, h, c); code != http.StatusUnauthorized {
		t.Errorf("after logout: /api/notes = %d, want 401", code)
	}
}

// Each way a login can be wrong ends without a session: a user on no allowlist, an unverified
// email, a wrong nonce, issuer or audience, an expired token, and a forged signature.
func TestLoginFailures(t *testing.T) {
	forged, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		set  func(*fakeProvider)
		want int
	}{
		{"not allowed", func(f *fakeProvider) { f.Subject = "someone-else" }, http.StatusForbidden},
		{"unverified email", func(f *fakeProvider) { f.Subject, f.Email, f.EmailVerified = "x", "a@example.com", false }, http.StatusForbidden},
		{"wrong nonce", func(f *fakeProvider) { f.Tamper = func(c map[string]any) { c["nonce"] = "other" } }, http.StatusUnauthorized},
		{"wrong issuer", func(f *fakeProvider) { f.Tamper = func(c map[string]any) { c["iss"] = "https://evil.example" } }, http.StatusUnauthorized},
		{"wrong audience", func(f *fakeProvider) { f.Tamper = func(c map[string]any) { c["aud"] = "another-client" } }, http.StatusUnauthorized},
		{"expired", func(f *fakeProvider) { f.Tamper = func(c map[string]any) { c["exp"] = int64(1) } }, http.StatusUnauthorized},
		{"forged", func(f *fakeProvider) { f.SignWith = forged }, http.StatusUnauthorized},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newFake(t)
			h := handler(t, f, auth.Config{AllowedSubjects: []string{"user-1"}, AllowedEmails: []string{"a@example.com"}})
			tc.set(f)
			rec := login(t, h, f)
			if rec.Code != tc.want || sessionCookie(rec) != nil {
				t.Errorf("callback = %d (session %v), want %d", rec.Code, sessionCookie(rec) != nil, tc.want)
			}
		})
	}
}

// A verified email on the allowlist logs in; a callback whose state does not match the login
// cookie is refused before any exchange.
func TestEmailAllowlistAndState(t *testing.T) {
	f := newFake(t)
	f.Subject, f.Email, f.EmailVerified = "x", "A@Example.com", true
	h := handler(t, f, auth.Config{AllowedEmails: []string{"a@example.com"}})
	if rec := login(t, h, f); rec.Code != http.StatusFound || sessionCookie(rec) == nil {
		t.Errorf("verified email login = %d", rec.Code)
	}
	rec := httptest.NewRecorder()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "https://app.example/auth/callback?code=abc&state=forged", nil)
	req.AddCookie(&http.Cookie{Name: auth.LoginCookie, Value: "real.nonce.verifier"})
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest || sessionCookie(rec) != nil {
		t.Errorf("forged state = %d", rec.Code)
	}
}

// The provider's errors carry the stage only, never the issuer or the client secret.
func TestErrorsCarryNoDetail(t *testing.T) {
	f := newFake(t)
	_, err := oidc.New(t.Context(), f.URL+"/nowhere", f.ClientID, f.ClientSecret, redirect, f.Client())
	if !errors.Is(err, oidc.ErrDiscovery) || strings.Contains(err.Error(), f.URL) {
		t.Errorf("discovery error = %v", err)
	}
	p := provider(t, f)
	_, err = p.Exchange(t.Context(), "not-a-code", "v", "n")
	if !errors.Is(err, oidc.ErrExchange) || strings.Contains(err.Error(), f.ClientSecret) || strings.Contains(err.Error(), "not-a-code") {
		t.Errorf("exchange error = %v", err)
	}
}
