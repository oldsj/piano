-- One row per write a person or an agent makes, in the write's own transaction (internal/writes).
-- It says who did what to which row: ids and short codes only, never what a person wrote.

-- +goose Up
CREATE TABLE audit_log (
    id        uuid PRIMARY KEY DEFAULT uuidv7(),
    at        timestamptz NOT NULL DEFAULT now(),
    -- Who: the session's subject, the proxy's user, the token's name, or "cli".
    caller    text NOT NULL CHECK (caller <> ''),
    auth_kind text NOT NULL CHECK (auth_kind IN ('session', 'proxy', 'token', 'cli')),
    -- What: <table>.<verb>, such as note.create.
    action    text NOT NULL CHECK (action ~ '^[a-z_]+\.[a-z_]+$'),
    target_id uuid NOT NULL,
    -- A code or an id that says what changed (a status, another row's id), when the action has
    -- one. Never free text.
    detail    text CHECK (detail ~ '^[A-Za-z0-9_.:-]{1,100}$')
);
CREATE INDEX audit_log_at_idx ON audit_log (at);
CREATE INDEX audit_log_target_id_idx ON audit_log (target_id);

-- +goose Down
DROP TABLE audit_log;
