// Package db opens the PostgreSQL pool and applies migrations. Queries live in queries/*.sql and
// are generated into dbq by sqlc: SQL is always parameterized, never built from strings.
package db

import (
	"context"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"
	"github.com/pressly/goose/v3/lock"

	"app/internal/db/dbq"
)

//go:embed migrations/*.sql
var migrations embed.FS

// grants is what each database role may do: see the file.
//
//go:embed grants.sql
var grants string

// Open connects a pool of pgx's default size and checks the connection. A job runs once per
// process, so its pool stays within its role's connection limit.
func Open(ctx context.Context, url string) (*pgxpool.Pool, error) {
	return OpenMax(ctx, url, 0)
}

// OpenMax is Open with a pool of at most maxConns (0: pgx's default), unless the URL sets
// pool_max_conns. A long-running server uses it: pgx's default grows with the node's CPUs and can
// exceed the role's connection limit, and then Postgres refuses the extra connections instead of
// the pool queueing for a free one.
func OpenMax(ctx context.Context, url string, maxConns int32) (*pgxpool.Pool, error) {
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		return nil, errors.New("db: invalid database URL") // the error would echo the password
	}
	cfg.MaxConnLifetime = time.Hour
	if maxConns > 0 && !strings.Contains(url, "pool_max_conns") {
		cfg.MaxConns = maxConns
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, errors.New("db: could not set up the pool")
	}
	pingCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		// Not the driver's error: it names the host and the user.
		return nil, errors.New("db: could not connect (is the database reachable, and are the credentials right?)")
	}
	return pool, nil
}

// Migrate applies every pending migration, then grants.sql (every time: it is idempotent, and
// the roles it grants to can appear after the tables did). A Postgres advisory lock lets several
// runs start at once. It needs the owner's credentials.
func Migrate(ctx context.Context, pool *pgxpool.Pool, log *slog.Logger) error {
	provider, closeDB, err := newProvider(pool)
	if err != nil {
		return err
	}
	defer closeDB()
	v, err := dbq.New(pool).ServerVersionNum(ctx)
	if err != nil {
		return fmt.Errorf("db: read the server version: %w", err)
	}
	if err := checkServerVersion(v); err != nil {
		return err
	}
	results, err := provider.Up(ctx)
	if err != nil {
		return fmt.Errorf("db: migrate: %w", err)
	}
	for _, r := range results {
		log.InfoContext(ctx, "migration applied", "version", r.Source.Version, "path", r.Source.Path, "duration", r.Duration)
	}
	if _, err := pool.Exec(ctx, grants); err != nil {
		return fmt.Errorf("db: grants: %w", err)
	}
	return nil
}

// Roles is every database role grants.sql knows, besides the owner.
var Roles = []string{"reader", "writer", "backup"}

// Fingerprint names the schema this binary makes: a hash of its migrations and grants. Two
// binaries with the same fingerprint migrate a database to the same thing.
func Fingerprint() (string, error) {
	h := sha256.New()
	entries, err := fs.ReadDir(migrations, "migrations")
	if err != nil {
		return "", err
	}
	for _, e := range entries {
		b, err := fs.ReadFile(migrations, "migrations/"+e.Name())
		if err != nil {
			return "", err
		}
		_, _ = fmt.Fprintf(h, "%s %d\n", e.Name(), len(b))
		_, _ = h.Write(b)
	}
	_, _ = h.Write([]byte(grants))
	return hex.EncodeToString(h.Sum(nil)), nil
}

// LatestVersion is the newest migration this binary carries: the schema version a database it
// has migrated is at.
func LatestVersion() (int64, error) {
	entries, err := fs.ReadDir(migrations, "migrations")
	if err != nil {
		return 0, err
	}
	var latest int64
	for _, e := range entries {
		digits, _, _ := strings.Cut(e.Name(), "_")
		v, err := strconv.ParseInt(digits, 10, 64)
		if err != nil {
			return 0, fmt.Errorf("db: migration %s does not start with its number", e.Name())
		}
		latest = max(latest, v)
	}
	return latest, nil
}

// CurrentVersion is the newest migration applied to the database. It needs the owner's
// credentials: the migration table is the owner's alone.
func CurrentVersion(ctx context.Context, pool *pgxpool.Pool) (int64, error) {
	provider, closeDB, err := newProvider(pool)
	if err != nil {
		return 0, err
	}
	defer closeDB()
	v, err := provider.GetDBVersion(ctx)
	if err != nil {
		return 0, errors.New("db: could not read the schema version (it takes the owner's credentials)")
	}
	return v, nil
}

// minServerVersion is PostgreSQL 18.0: the schema's ids default to uuidv7(), new in 18.
const minServerVersion = 180000

// checkServerVersion fails clearly on a server older than PostgreSQL 18, before any migration.
func checkServerVersion(num int32) error {
	if num < minServerVersion {
		return fmt.Errorf("db: PostgreSQL %d.%d is too old: the schema needs PostgreSQL 18 or newer (for uuidv7)", num/10000, num%10000)
	}
	return nil
}

func newProvider(pool *pgxpool.Pool) (*goose.Provider, func(), error) {
	dir, err := fs.Sub(migrations, "migrations")
	if err != nil {
		return nil, nil, err
	}
	locker, err := lock.NewPostgresSessionLocker()
	if err != nil {
		return nil, nil, err
	}
	sqlDB := stdlib.OpenDBFromPool(pool)
	provider, err := goose.NewProvider(goose.DialectPostgres, sqlDB, dir, goose.WithSessionLocker(locker))
	if err != nil {
		_ = sqlDB.Close()
		return nil, nil, fmt.Errorf("db: migrations: %w", err)
	}
	return provider, func() { _ = sqlDB.Close() }, nil
}
