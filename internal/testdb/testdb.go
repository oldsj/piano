// Package testdb gives each integration test its own PostgreSQL database, migrated and with the
// app's database roles in place.
//
// Migrating is done once per run, not once per test: the first test builds a template database
// (the migrations and grants, with every role), and each test's database is a copy of it, which
// PostgreSQL makes in a few milliseconds. The template is named after the schema's fingerprint,
// so a changed migration gets a new one, and test processes that run at once share it.
//
// The server comes from TEST_DATABASE_URL (any database on a disposable server, with a role that
// may CREATE DATABASE and CREATE ROLE). Without it the test is skipped, except in CI (CI=true),
// where it fails: a silent skip would hide missing coverage. `make test` starts one in Docker
// Compose.
package testdb

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"io"
	"log/slog"
	"net/url"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/config"
	"app/internal/db"
)

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

// template is this process's answer to "which database do tests copy": built or found once.
var template struct {
	once sync.Once
	name string
	err  error
}

// templateLock is the advisory lock test processes take while one of them builds the template.
const templateLock = 0x74657374646231 // "testdb1"

// buildTemplate returns the name of the migrated template database for this schema, making it
// if no earlier test process has. It is built under another name and renamed when whole, so a
// build that died halfway is never copied.
func buildTemplate(ctx context.Context, admin string) (string, error) {
	fingerprint, err := db.Fingerprint()
	if err != nil {
		return "", err
	}
	name := "tmpl_" + fingerprint[:16]
	conn, err := pgx.Connect(ctx, admin)
	if err != nil {
		return "", err
	}
	defer func() { _ = conn.Close(context.WithoutCancel(ctx)) }()
	if _, err := conn.Exec(ctx, `SELECT pg_advisory_lock($1)`, int64(templateLock)); err != nil {
		return "", err
	}
	defer func() {
		_, _ = conn.Exec(context.WithoutCancel(ctx), `SELECT pg_advisory_unlock($1)`, int64(templateLock))
	}()
	var exists bool
	if err := conn.QueryRow(ctx, `SELECT EXISTS (SELECT FROM pg_database WHERE datname = $1)`, name).Scan(&exists); err != nil || exists {
		return name, err
	}
	// Roles belong to the server, not to a database: made once, before the grants are applied.
	for _, role := range db.Roles {
		if _, err := conn.Exec(ctx, `DO $$ BEGIN CREATE ROLE `+pgx.Identifier{role}.Sanitize()+` NOLOGIN; EXCEPTION WHEN duplicate_object OR unique_violation THEN NULL; END $$`); err != nil {
			return "", err
		}
	}
	building := pgx.Identifier{name + "_building"}.Sanitize()
	if _, err := conn.Exec(ctx, `DROP DATABASE IF EXISTS `+building+` WITH (FORCE)`); err != nil {
		return "", err
	}
	if _, err := conn.Exec(ctx, `CREATE DATABASE `+building); err != nil {
		return "", err
	}
	pool, err := db.Open(ctx, databaseURL(admin, name+"_building"))
	if err != nil {
		return "", err
	}
	err = db.Migrate(ctx, pool, quiet)
	pool.Close() // a database with a connection open cannot be renamed or copied
	if err != nil {
		return "", err
	}
	if _, err := conn.Exec(ctx, `ALTER DATABASE `+building+` RENAME TO `+pgx.Identifier{name}.Sanitize()); err != nil {
		return "", err
	}
	return name, nil
}

func databaseURL(admin, name string) string {
	u, err := url.Parse(admin)
	if err != nil {
		return ""
	}
	u.Path = "/" + name
	return u.String()
}

// New returns a pool, as the database owner, on a fresh migrated database with every role's
// grants applied. The database is dropped when t ends.
func New(t testing.TB) *pgxpool.Pool {
	t.Helper()
	admin := config.TestDatabaseURL()
	if admin == "" {
		if config.InCI() {
			t.Fatal("TEST_DATABASE_URL is not set")
		}
		t.Skip("TEST_DATABASE_URL is not set; run `make test` for integration tests")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	template.once.Do(func() { template.name, template.err = buildTemplate(ctx, admin) })
	if template.err != nil {
		t.Fatalf("testdb: the template database: %v", template.err)
	}

	b := make([]byte, 6)
	_, _ = rand.Read(b)
	name := "test_" + hex.EncodeToString(b)
	conn, err := pgx.Connect(ctx, admin)
	if err != nil {
		t.Fatalf("testdb: connect: %v", err)
	}
	defer func() { _ = conn.Close(ctx) }()
	if _, err := conn.Exec(ctx, "CREATE DATABASE "+pgx.Identifier{name}.Sanitize()+" TEMPLATE "+pgx.Identifier{template.name}.Sanitize()); err != nil {
		t.Fatalf("testdb: create: %v", err)
	}
	pool, err := db.Open(ctx, databaseURL(admin, name))
	if err != nil {
		t.Fatalf("testdb: %v", err)
	}
	t.Cleanup(func() {
		pool.Close()
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		c, err := pgx.Connect(ctx, admin)
		if err != nil {
			t.Errorf("testdb: cleanup connect: %v", err)
			return
		}
		defer func() { _ = c.Close(ctx) }()
		if _, err := c.Exec(ctx, "DROP DATABASE "+pgx.Identifier{name}.Sanitize()+" WITH (FORCE)"); err != nil {
			t.Errorf("testdb: drop: %v", err)
		}
	})
	return pool
}

// Migrated is New for a test that names the roles it works as. The template already has every
// role in db.Roles with its grants; naming another one is a mistake in the test.
func Migrated(t testing.TB, roles ...string) *pgxpool.Pool {
	t.Helper()
	for _, r := range roles {
		if !slices.Contains(db.Roles, r) {
			t.Fatalf("testdb: role %q is not in db.Roles", r)
		}
	}
	return New(t)
}

// AsRole is a pool on the same database that runs as role (SET ROLE on every connection), so a
// query that needs more than the role's grants fails the test.
func AsRole(t testing.TB, owner *pgxpool.Pool, role string) *pgxpool.Pool {
	t.Helper()
	cfg := owner.Config()
	cfg.AfterConnect = func(ctx context.Context, c *pgx.Conn) error {
		_, err := c.Exec(ctx, "SET ROLE "+pgx.Identifier{role}.Sanitize())
		return err
	}
	p, err := pgxpool.NewWithConfig(t.Context(), cfg)
	if err != nil {
		t.Fatalf("testdb: %v", err)
	}
	t.Cleanup(p.Close)
	return p
}
