-- name: CreateSession :exec
INSERT INTO auth_sessions (id_hash, subject, expires_at) VALUES (@id_hash, @subject, @expires_at);

-- name: TouchSession :one
-- A live session: not past its absolute expiry, and seen within the idle window. Seeing it
-- moves last_seen_at.
UPDATE auth_sessions SET last_seen_at = now()
WHERE id_hash = @id_hash AND expires_at > now() AND last_seen_at > now() - make_interval(secs => @idle_seconds::float8)
RETURNING subject;

-- name: DeleteSession :exec
DELETE FROM auth_sessions WHERE id_hash = @id_hash;

-- name: DeleteExpiredSessions :execrows
DELETE FROM auth_sessions WHERE expires_at <= now();

-- name: UseToken :one
-- A token that is not revoked; using it moves last_used_at.
UPDATE api_tokens SET last_used_at = now()
WHERE token_hash = @token_hash AND revoked_at IS NULL
RETURNING name, scope, person;

-- name: CreateToken :one
INSERT INTO api_tokens (name, token_hash, scope, person) VALUES (@name, @token_hash, @scope, sqlc.narg(person)) RETURNING id;

-- name: ListTokens :many
SELECT name, scope, person, created_at, last_used_at, revoked_at FROM api_tokens ORDER BY name;

-- name: RevokeToken :execrows
UPDATE api_tokens SET revoked_at = now() WHERE name = @name AND revoked_at IS NULL;

-- name: DeleteSessionsOf :execrows
DELETE FROM auth_sessions WHERE subject = @subject;

-- name: RevokeTokensOf :execrows
-- The tokens made for a person (their agents). The owner's alone, like every change to a token.
UPDATE api_tokens SET revoked_at = now() WHERE person = @person AND revoked_at IS NULL;
