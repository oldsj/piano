// Package oidc is the app's OpenID Connect relying party: the only code that talks to the identity
// provider (discovery, the JWKS and the token endpoint, all at the configured issuer). It runs the
// authorization code flow with PKCE (S256) and verifies the ID token's signature, issuer,
// audience, expiry and nonce. Errors carry the stage only, never a URL, code or token.
package oidc

import (
	"context"
	"crypto/subtle"
	"errors"
	"net/http"
	"time"

	gooidc "github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"

	"app/internal/auth"
)

// Provider is a configured relying party.
type Provider struct {
	oauth    oauth2.Config
	verifier *gooidc.IDTokenVerifier
	client   *http.Client
}

// Errors, by stage.
var (
	ErrDiscovery = errors.New("oidc: discovery failed")
	ErrExchange  = errors.New("oidc: the code exchange failed")
	ErrToken     = errors.New("oidc: the ID token did not verify")
)

// New discovers the issuer and returns a Provider. client may be nil (a client with a timeout,
// verified TLS and no redirects off the issuer is used); tests pass the fake provider's client.
func New(ctx context.Context, issuer, clientID, clientSecret, redirectURL string, client *http.Client) (*Provider, error) {
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	}
	ctx = gooidc.ClientContext(ctx, client)
	p, err := gooidc.NewProvider(ctx, issuer)
	if err != nil {
		return nil, ErrDiscovery
	}
	return &Provider{
		oauth: oauth2.Config{
			ClientID: clientID, ClientSecret: clientSecret, RedirectURL: redirectURL,
			Endpoint: p.Endpoint(), Scopes: []string{gooidc.ScopeOpenID, "email"},
		},
		verifier: p.Verifier(&gooidc.Config{ClientID: clientID}),
		client:   client,
	}, nil
}

// AuthCodeURL is where /auth/login sends the browser.
func (p *Provider) AuthCodeURL(state, nonce, verifier string) string {
	return p.oauth.AuthCodeURL(state, gooidc.Nonce(nonce), oauth2.S256ChallengeOption(verifier))
}

// Exchange trades the code for tokens and verifies the ID token, including its nonce.
func (p *Provider) Exchange(ctx context.Context, code, verifier, nonce string) (auth.Claims, error) {
	ctx = gooidc.ClientContext(ctx, p.client)
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	tok, err := p.oauth.Exchange(ctx, code, oauth2.VerifierOption(verifier))
	if err != nil {
		return auth.Claims{}, ErrExchange
	}
	raw, ok := tok.Extra("id_token").(string)
	if !ok || raw == "" {
		return auth.Claims{}, ErrToken
	}
	idt, err := p.verifier.Verify(ctx, raw)
	if err != nil {
		return auth.Claims{}, ErrToken
	}
	if subtle.ConstantTimeCompare([]byte(idt.Nonce), []byte(nonce)) != 1 {
		return auth.Claims{}, ErrToken
	}
	var c struct {
		Email         string `json:"email"`
		EmailVerified bool   `json:"email_verified"`
	}
	if err := idt.Claims(&c); err != nil {
		return auth.Claims{}, ErrToken
	}
	return auth.Claims{Subject: idt.Subject, Email: c.Email, EmailVerified: c.EmailVerified}, nil
}
