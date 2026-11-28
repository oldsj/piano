package auth

import "context"

// WithIdentity is a context that says who is calling, as Identify would have left it: for tests
// of Check that need a caller of any kind.
func WithIdentity(ctx context.Context, id Identity) context.Context {
	return context.WithValue(ctx, identityKey{}, id)
}
