package db_test

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/db"
	"app/internal/testdb"
)

// tables is every table the migrations make. A new one goes here, into grants.sql and into the
// expectations of TestRoleGrantsAreExact: TestEveryTableIsInGrants fails until it has.
var tables = []string{"notes", "auth_sessions", "api_tokens", "audit_log"}

// roles is every database role grants.sql knows (the owner is not one of them): this test's own
// list, held to db.Roles in TestEveryTableIsInGrants.
var roles = []string{"reader", "writer", "backup"}

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

func tableExists(t *testing.T, pool *pgxpool.Pool, name string) bool {
	t.Helper()
	var ok bool
	if err := pool.QueryRow(t.Context(), `SELECT to_regclass('public.' || quote_ident($1)) IS NOT NULL`, name).Scan(&ok); err != nil {
		t.Fatal(err)
	}
	return ok
}

// Every migration has a Down that works: all the way down, one step at a time, with a row in the
// tables, and up again.
func TestMigrationsGoDownAndUpAgain(t *testing.T) {
	pool := testdb.New(t)
	ctx := t.Context()
	for _, name := range tables {
		if !tableExists(t, pool, name) {
			t.Errorf("after up: table %s is missing", name)
		}
	}
	if _, err := pool.Exec(ctx, `INSERT INTO notes (owner, title, body) VALUES ('ada', 'a title', 'a body')`); err != nil {
		t.Fatal(err)
	}
	var version int64
	if err := pool.QueryRow(ctx, `SELECT max(version_id) FROM goose_db_version`).Scan(&version); err != nil {
		t.Fatal(err)
	}
	if version < 3 {
		t.Fatalf("the newest migration is %d", version)
	}
	for v := version - 1; v >= 0; v-- {
		if err := db.MigrateDownTo(ctx, pool, v); err != nil {
			t.Fatalf("down to %d: %v", v, err)
		}
	}
	for _, name := range append([]string{"users", "sessions"}, tables...) {
		if tableExists(t, pool, name) {
			t.Errorf("after down to 0: table %s is still there", name)
		}
	}
	if err := db.Migrate(ctx, pool, quiet); err != nil {
		t.Fatalf("up again: %v", err)
	}
	for _, name := range tables {
		if !tableExists(t, pool, name) {
			t.Errorf("after up again: table %s is missing", name)
		}
	}
}

// as runs sql as role, in a transaction that is rolled back.
func as(t *testing.T, pool *pgxpool.Pool, role, sql string, args ...any) error {
	t.Helper()
	ctx := t.Context()
	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = tx.Rollback(context.WithoutCancel(ctx)) }()
	if _, err := tx.Exec(ctx, "SET LOCAL ROLE "+pgx.Identifier{role}.Sanitize()); err != nil {
		t.Fatalf("set role %s: %v", role, err)
	}
	_, err = tx.Exec(ctx, sql, args...)
	return err
}

func denied(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "42501" // insufficient_privilege
}

// Every table must be a decision in grants.sql: a table a migration adds and grants.sql doesn't
// name fails here, so it can be neither silently unreadable nor silently over-granted. And
// whatever grants.sql says: reader never writes, nobody but the owner touches the migration
// table, and nothing is granted to PUBLIC or to a role this test does not know.
func TestEveryTableIsInGrants(t *testing.T) {
	pool := testdb.Migrated(t, roles...)
	ctx := t.Context()
	grants, err := os.ReadFile("grants.sql")
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(roles, db.Roles) {
		t.Errorf("db.Roles is %v, this test expects %v: a new role gets its expectations here", db.Roles, roles)
	}
	rows, err := pool.Query(ctx, `SELECT c.relname::text FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
		WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm') ORDER BY 1`)
	if err != nil {
		t.Fatal(err)
	}
	found, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	if len(found) < len(tables) {
		t.Fatalf("found %d tables, fewer than the %d the test knows", len(found), len(tables))
	}
	has := func(role, table, privilege string) bool {
		t.Helper()
		// On the whole table, or (for the privileges that exist per column) on any column.
		sql := `SELECT has_table_privilege($1, 'public.' || quote_ident($2), $3)`
		if privilege != "DELETE" && privilege != "TRUNCATE" {
			sql += ` OR has_any_column_privilege($1, 'public.' || quote_ident($2), $3)`
		}
		var ok bool
		if err := pool.QueryRow(ctx, sql, role, table, privilege).Scan(&ok); err != nil {
			t.Fatal(err)
		}
		return ok
	}
	for _, table := range found {
		if table == "goose_db_version" { // the migration tool's own table: the owner's alone
			for _, role := range roles {
				for _, p := range []string{"SELECT", "INSERT", "UPDATE", "DELETE"} {
					if has(role, table, p) {
						t.Errorf("%s has %s on the migration table", role, p)
					}
				}
			}
			continue
		}
		if !regexp.MustCompile(`\b` + regexp.QuoteMeta(table) + `\b`).Match(grants) {
			t.Errorf("table %s is not named in grants.sql: decide which roles may use it", table)
		}
		if !slices.Contains(tables, table) {
			t.Errorf("table %s is not in this test's list of tables", table)
		}
		for _, p := range []string{"INSERT", "UPDATE", "DELETE", "TRUNCATE"} {
			for _, role := range []string{"reader", "backup"} {
				if has(role, table, p) {
					t.Errorf("%s has %s on %s: it is read-only", role, p, table)
				}
			}
		}
		for _, role := range roles {
			if has(role, table, "TRUNCATE") {
				t.Errorf("%s may truncate %s", role, table)
			}
		}
	}
	var strangers int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM (
			SELECT grantee FROM information_schema.role_table_grants WHERE table_schema = 'public'
			UNION ALL SELECT grantee FROM information_schema.role_column_grants WHERE table_schema = 'public') g
		WHERE grantee <> current_user AND grantee <> ALL($1)`, roles).Scan(&strangers); err != nil {
		t.Fatal(err)
	}
	if strangers != 0 {
		t.Errorf("%d privileges are held by PUBLIC or a role outside %v", strangers, roles)
	}
}

// Exactly what each role holds, table by table: more is a leak and less breaks the app. The
// audit log is append-only for every role, and the server's roles can neither mint nor revoke a
// token nor read a session as reader.
func TestRoleGrantsAreExact(t *testing.T) {
	pool := testdb.Migrated(t, roles...)
	ctx := t.Context()
	want := map[string]map[string]string{ // role -> table -> privileges held on the whole table
		"reader": {"notes": "SELECT", "audit_log": "", "auth_sessions": "", "api_tokens": ""},
		"writer": {"notes": "SELECT INSERT UPDATE DELETE", "audit_log": "INSERT", "auth_sessions": "SELECT INSERT UPDATE DELETE", "api_tokens": ""},
		"backup": {"notes": "SELECT", "audit_log": "SELECT", "auth_sessions": "", "api_tokens": "SELECT"},
	}
	for _, role := range roles {
		for _, table := range tables {
			var got []string
			for _, p := range []string{"SELECT", "INSERT", "UPDATE", "DELETE"} {
				var ok bool
				if err := pool.QueryRow(ctx, `SELECT has_table_privilege($1, 'public.' || quote_ident($2), $3)`, role, table, p).Scan(&ok); err != nil {
					t.Fatal(err)
				}
				if ok {
					got = append(got, p)
				}
			}
			expected, known := want[role][table]
			if !known {
				t.Errorf("no expectation for %s on %s: add one", role, table)
			} else if strings.Join(got, " ") != expected {
				t.Errorf("%s on %s holds %q, want %q", role, table, strings.Join(got, " "), expected)
			}
		}
	}
	// writer's column grants on api_tokens: it checks a token and records its use, no more.
	rows, err := pool.Query(ctx, `SELECT privilege_type || ' ' || column_name FROM information_schema.role_column_grants
		WHERE grantee = 'writer' AND table_schema = 'public' AND table_name = 'api_tokens' ORDER BY 1`)
	if err != nil {
		t.Fatal(err)
	}
	cols, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	if got, want := strings.Join(cols, ", "), "SELECT name, SELECT person, SELECT revoked_at, SELECT scope, SELECT token_hash, UPDATE last_used_at"; got != want {
		t.Errorf("writer's columns on api_tokens: %s; want %s", got, want)
	}

	// The same, as statements a role would run.
	for name, tc := range map[string]struct {
		role, sql string
		refused   bool
	}{
		"reader reads notes":                   {"reader", `SELECT * FROM notes`, false},
		"reader reads the audit log":           {"reader", `SELECT * FROM audit_log`, true},
		"reader writes a note":                 {"reader", `INSERT INTO notes (owner, title, body) VALUES ('x', 'x', '')`, true},
		"reader reads sessions":                {"reader", `SELECT * FROM auth_sessions`, true},
		"reader reads token hashes":            {"reader", `SELECT token_hash FROM api_tokens`, true},
		"writer writes a note":                 {"writer", `INSERT INTO notes (owner, title, body) VALUES ('x', 'x', '')`, false},
		"writer adds an audit row":             {"writer", `INSERT INTO audit_log (caller, auth_kind, action, target_id) VALUES ('x', 'cli', 'note.create', uuidv7())`, false},
		"writer rewrites the audit log":        {"writer", `UPDATE audit_log SET caller = 'someone-else'`, true},
		"writer deletes from the audit log":    {"writer", `DELETE FROM audit_log`, true},
		"writer reads the audit log":           {"writer", `SELECT * FROM audit_log`, true},
		"writer records a token's use":         {"writer", `UPDATE api_tokens SET last_used_at = now() WHERE token_hash = '\x00' AND revoked_at IS NULL`, false},
		"writer mints a token":                 {"writer", `INSERT INTO api_tokens (name, token_hash, scope) VALUES ('x', sha256('x'), 'write')`, true},
		"writer widens a token":                {"writer", `UPDATE api_tokens SET scope = 'write'`, true},
		"writer brings back a revoked token":   {"writer", `UPDATE api_tokens SET revoked_at = NULL`, true},
		"writer deletes a token":               {"writer", `DELETE FROM api_tokens`, true},
		"writer changes the schema":            {"writer", `ALTER TABLE notes ADD COLUMN x int`, true},
		"reader reads the migration table":     {"reader", `SELECT * FROM goose_db_version`, true},
		"writer writes to the migration table": {"writer", `DELETE FROM goose_db_version`, true},
	} {
		err := as(t, pool, tc.role, tc.sql)
		if tc.refused && !denied(err) {
			t.Errorf("%s: got %v, want permission denied", name, err)
		}
		if !tc.refused && err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

// Migrate refuses a server older than PostgreSQL 18 with a message that says why.
func TestMigrateNeedsPostgres18(t *testing.T) {
	if err := db.CheckServerVersion(170004); err == nil || !strings.Contains(err.Error(), "PostgreSQL 18") {
		t.Errorf("PostgreSQL 17.4: %v", err)
	}
	if err := db.CheckServerVersion(180000); err != nil {
		t.Errorf("PostgreSQL 18.0: %v", err)
	}
}

// Open's errors never carry the URL: it holds the password.
func TestOpenHidesTheURL(t *testing.T) {
	for _, url := range []string{"postgres://app:s3cret-pw@localhost:1/app?sslmode=disable&connect_timeout=1", "postgres://app:s3cret-pw@localhost:notaport/app"} {
		_, err := db.Open(t.Context(), url)
		if err == nil || strings.Contains(err.Error(), "s3cret-pw") || strings.Contains(err.Error(), "localhost") {
			t.Errorf("Open(%q): %v", strings.ReplaceAll(url, "s3cret-pw", "..."), err)
		}
	}
}
