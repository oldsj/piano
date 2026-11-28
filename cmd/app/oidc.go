package main

import (
	"context"

	"app/internal/auth"
	"app/internal/config"
	"app/internal/oidc"
)

// The oidc option: this file and internal/oidc. It gives newAuth its provider.
func init() {
	newOIDCProvider = func(ctx context.Context, cfg config.Config) (auth.Provider, error) {
		return oidc.New(ctx, cfg.OIDCIssuerURL, cfg.OIDCClientID, cfg.OIDCClientSecret, cfg.OIDCRedirectURL, nil)
	}
}
