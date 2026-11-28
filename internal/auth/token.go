package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"strings"
)

// TokenPrefix starts every machine token, so a leaked one is easy to recognise and to scan for.
const TokenPrefix = "app_"

// NewToken returns a new random token (256 bits) and the hash that is stored. The token itself
// is shown once and never stored.
func NewToken() (token string, hash []byte) {
	token = TokenPrefix + randomString()
	return token, Hash(token)
}

// Hash is the SHA-256 that is stored for a token or a session id. Both are 256 random bits, so
// a fast hash is enough: there is nothing to brute-force.
func Hash(s string) []byte {
	h := sha256.Sum256([]byte(s))
	return h[:]
}

func randomString() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b) // crypto/rand.Read never fails
	return base64.RawURLEncoding.EncodeToString(b)
}

// bearer returns the token in an Authorization header, or "" if there is none of the right shape.
func bearer(h string) string {
	t, ok := strings.CutPrefix(h, "Bearer ")
	if !ok || !strings.HasPrefix(t, TokenPrefix) || len(t) > 128 {
		return ""
	}
	return t
}
