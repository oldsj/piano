-- What each database role may do. Migrate runs this after the migrations, every time, so this
-- file is the whole truth: each role's table privileges are revoked and granted again.
--
-- It is not a migration because the roles are not the schema's to create. In production the
-- database cluster manages them (and may add them after the first migration ran); on a
-- developer's database they may not exist at all, and then their block is skipped (the owner
-- stands in for them there).
--
-- New table in a migration? Add it here, or no role but the owner can touch it, and
-- TestEveryTableIsInGrants fails. New job? Give it its own role and its own block.
DO $$
DECLARE
    role_name name;
BEGIN
    -- Replicas starting together would otherwise race on the same ACLs.
    PERFORM pg_advisory_xact_lock(hashtext('app:grants'));

    -- A hardened cluster revokes CONNECT from PUBLIC, so each role is let into this database
    -- here. format('%I') quotes the two identifiers; nothing else is interpolated.
    FOR role_name IN
        SELECT rolname FROM pg_roles WHERE rolname IN ('reader', 'writer', 'backup')
    LOOP
        EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', current_database(), role_name);
    END LOOP;

    -- reader: `app serve` answers every read as this role. Read-only, and only what a read
    -- needs: not the auth state (auth_sessions, api_tokens), and not audit_log, which no read
    -- returns. A table an endpoint starts to read is added here.
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'reader') THEN
        REVOKE ALL ON ALL TABLES IN SCHEMA public FROM reader;
        GRANT SELECT ON notes TO reader;
    END IF;

    -- writer: `app serve`'s second pool, used only by internal/writes and internal/auth. It
    -- changes notes and adds the audit row for each change (never updates or deletes one), and
    -- keeps the auth state: sessions, and a token's last use. Not tokens themselves:
    -- `app token` runs as the owner, so the server cannot mint, widen or revoke one.
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'writer') THEN
        REVOKE ALL ON ALL TABLES IN SCHEMA public FROM writer;
        GRANT SELECT, INSERT, UPDATE, DELETE ON notes TO writer;
        GRANT INSERT ON audit_log TO writer;
        GRANT SELECT, INSERT, UPDATE, DELETE ON auth_sessions TO writer;
        GRANT SELECT (token_hash, revoked_at, name, scope, person), UPDATE (last_used_at) ON api_tokens TO writer;
    END IF;

    -- backup: the `app backup` job. It reads every table a backup holds (internal/backup) and
    -- changes nothing. Not sessions: a backup leaves them out.
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'backup') THEN
        REVOKE ALL ON ALL TABLES IN SCHEMA public FROM backup;
        GRANT SELECT ON notes, api_tokens, audit_log TO backup;
    END IF;
END
$$;
