package auth

import (
	"context"
	"crypto/subtle"
	"net"
	"net/http"
	"strings"
	"time"

	"app/internal/db/dbq"
	"app/internal/httpx"
)

// loginTTL bounds the time from /auth/login to the callback.
const loginTTL = 10 * time.Minute

// Mount adds the browser's login routes: in oidc mode GET /auth/login and GET /auth/callback; in
// the other modes none (the proxy, or nobody, logs people in). Signing out is the API's
// POST /auth/logout, which calls Logout.
func (a *Auth) Mount(mux *http.ServeMux) {
	if a.cfg.Mode != ModeOIDC {
		return
	}
	mux.HandleFunc("GET "+LoginPath, a.limited(a.login))
	mux.HandleFunc("GET /auth/callback", a.limited(a.callback))
}

// limited rate-limits the /auth routes per client address.
func (a *Auth) limited(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		client := httpx.ClientIPFrom(r.Context())
		if client == "" {
			client, _, _ = net.SplitHostPort(r.RemoteAddr)
		}
		if ok, wait := a.logins.Allow(client); !ok {
			(&Refusal{Status: http.StatusTooManyRequests, Code: "rate_limited", Message: "Too many attempts; try again in a minute.", RetryAfter: wait}).Write(w)
			return
		}
		h(w, r)
	}
}

// login starts the authorization code flow with PKCE. state, nonce and the PKCE verifier go in a
// short-lived __Host- cookie (HttpOnly, SameSite=Lax so the provider's redirect back carries it).
func (a *Auth) login(w http.ResponseWriter, r *http.Request) {
	state, nonce, verifier := randomString(), randomString(), randomString()
	http.SetCookie(w, &http.Cookie{
		Name: LoginCookie, Value: state + "." + nonce + "." + verifier, Path: "/",
		MaxAge: int(loginTTL.Seconds()), Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode,
	})
	w.Header().Set("Cache-Control", "no-store")
	http.Redirect(w, r, a.cfg.Provider.AuthCodeURL(state, nonce, verifier), http.StatusFound)
}

func (a *Auth) callback(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	http.SetCookie(w, &http.Cookie{Name: LoginCookie, Value: "", Path: "/", MaxAge: -1, Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode})
	c, err := r.Cookie(LoginCookie)
	parts := []string{}
	if err == nil {
		parts = strings.Split(c.Value, ".")
	}
	state := r.URL.Query().Get("state")
	if len(parts) != 3 || state == "" || subtle.ConstantTimeCompare([]byte(parts[0]), []byte(state)) != 1 {
		httpx.WriteError(w, http.StatusBadRequest, "login_state", "The login expired or did not start here; log in again.")
		return
	}
	code := r.URL.Query().Get("code")
	if code == "" {
		httpx.WriteError(w, http.StatusUnauthorized, "login_failed", "The provider did not log you in.")
		return
	}
	claims, err := a.cfg.Provider.Exchange(r.Context(), code, parts[2], parts[1])
	if err != nil {
		a.log.WarnContext(r.Context(), "login failed", "stage", "exchange")
		httpx.WriteError(w, http.StatusUnauthorized, "login_failed", "The login could not be verified.")
		return
	}
	who := a.allowedAs(claims)
	if who == "" {
		a.log.WarnContext(r.Context(), "login refused", "reason", "not_allowed")
		httpx.WriteError(w, http.StatusForbidden, "forbidden", "This account may not use this app.")
		return
	}
	id := randomString()
	now := a.now()
	if err := a.q.CreateSession(r.Context(), dbq.CreateSessionParams{IDHash: Hash(id), Subject: who, ExpiresAt: now.Add(a.cfg.SessionMax)}); err != nil {
		a.log.WarnContext(r.Context(), "login failed", "stage", "session")
		httpx.WriteError(w, http.StatusServiceUnavailable, "session_unavailable", "Could not start a session; try again.")
		return
	}
	_, _ = a.q.DeleteExpiredSessions(r.Context())
	http.SetCookie(w, &http.Cookie{
		Name: SessionCookie, Value: id, Path: "/", MaxAge: int(a.cfg.SessionMax.Seconds()),
		Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode,
	})
	a.log.InfoContext(r.Context(), "login")
	http.Redirect(w, r, "/", http.StatusFound)
}

// allowedAs is the stored session subject, "sub:<subject>" or "email:<address>", or "" when
// the login is on neither allowlist. An email counts only when the provider verified it.
func (a *Auth) allowedAs(c Claims) string {
	for _, s := range a.cfg.AllowedSubjects {
		if c.Subject != "" && s == c.Subject {
			return "sub:" + s
		}
	}
	if c.EmailVerified && c.Email != "" {
		for _, e := range a.cfg.AllowedEmails {
			if strings.EqualFold(e, c.Email) {
				return "email:" + e
			}
		}
	}
	return ""
}

// Logout ends the browser session the request came with, if any, and returns the Set-Cookie
// value that clears its cookie. The request must have been through Identify.
func (a *Auth) Logout(ctx context.Context) (clearCookie string, err error) {
	if hash, ok := ctx.Value(sessionKey{}).([]byte); ok && a.q != nil {
		if err := a.q.DeleteSession(ctx, hash); err != nil {
			return "", err
		}
	}
	c := &http.Cookie{Name: SessionCookie, Value: "", Path: "/", MaxAge: -1, Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode}
	return c.String(), nil
}
