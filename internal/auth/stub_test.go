package auth_test

import (
	"context"
	"errors"

	"app/internal/auth"
)

type stub struct{}

func (stub) AuthCodeURL(_, _, _ string) string { return "https://id.example/authorize" }
func (stub) Exchange(context.Context, string, string, string) (auth.Claims, error) {
	return auth.Claims{}, errors.New("stub")
}
