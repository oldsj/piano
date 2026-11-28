-- Who may use the app is decided outside the database (AUTH_MODE: an OIDC provider, a sign-in
-- proxy, or nobody), so it holds no accounts and no passwords. The users and password sessions of
-- 00001 go, and a note belongs to the install, not to a user: everyone who may use the app sees
-- every note, and `owner` records who wrote it. An app that already has several users' notes
-- must not take this migration as it is: it makes them visible to each other.

-- +goose Up
DROP TABLE sessions;
-- owner is who wrote the note: the caller's name (internal/auth). It is a label, for a person's
-- export and deletion of their own data, never an access control.
ALTER TABLE notes ADD COLUMN owner text CHECK (owner <> '');
UPDATE notes SET owner = 'email:' || users.email FROM users WHERE users.id = notes.user_id;
ALTER TABLE notes ALTER COLUMN owner SET NOT NULL;
-- Dropping the column drops notes_user_id_created_at_idx with it.
ALTER TABLE notes DROP COLUMN user_id;
CREATE INDEX notes_owner_idx ON notes (owner);
CREATE INDEX notes_created_at_idx ON notes (created_at DESC);
DROP TABLE users;

-- A browser session after an OIDC login. The cookie holds a random id; only its SHA-256 is here.
-- subject is who logged in: "sub:<subject>" or "email:<address>", whichever allowed them.
CREATE TABLE auth_sessions (
    id_hash      bytea PRIMARY KEY CHECK (length(id_hash) = 32),
    subject      text NOT NULL CHECK (subject <> ''),
    created_at   timestamptz NOT NULL DEFAULT now(),
    last_seen_at timestamptz NOT NULL DEFAULT now(),
    expires_at   timestamptz NOT NULL
);
CREATE INDEX auth_sessions_expires_at_idx ON auth_sessions (expires_at);

-- A bearer token for a machine (`app token create`). Only the SHA-256 of the token is stored.
CREATE TABLE api_tokens (
    id           uuid PRIMARY KEY DEFAULT uuidv7(),
    name         text NOT NULL UNIQUE CHECK (name ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
    token_hash   bytea NOT NULL UNIQUE CHECK (length(token_hash) = 32),
    scope        text NOT NULL CHECK (scope IN ('read', 'write')),
    -- Whose agent this is, as that person's name is stored (notes.owner): what the token writes
    -- is theirs. NULL: the token's own name owns it.
    person       text CHECK (person <> ''),
    created_at   timestamptz NOT NULL DEFAULT now(),
    last_used_at timestamptz,
    revoked_at   timestamptz
);

-- +goose Down
DROP TABLE api_tokens;
DROP TABLE auth_sessions;

CREATE TABLE users (
    id            uuid PRIMARY KEY DEFAULT uuidv7(),
    email         text NOT NULL UNIQUE CHECK (email = lower(email)),
    password_hash text NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE sessions (
    token_hash bytea PRIMARY KEY,
    user_id    uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL
);
CREATE INDEX sessions_user_id_idx ON sessions (user_id);
CREATE INDEX sessions_expires_at_idx ON sessions (expires_at);

-- A note needs an owner again, and nothing says who it was.
DELETE FROM notes;
DROP INDEX notes_created_at_idx;
ALTER TABLE notes DROP COLUMN owner;
ALTER TABLE notes ADD COLUMN user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE;
CREATE INDEX notes_user_id_created_at_idx ON notes (user_id, created_at DESC);
