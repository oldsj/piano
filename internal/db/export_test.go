package db

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"
)

// MigrateDownTo rolls back to version, for the test that every migration has a working Down.
func MigrateDownTo(ctx context.Context, pool *pgxpool.Pool, version int64) error {
	provider, closeDB, err := newProvider(pool)
	if err != nil {
		return err
	}
	defer closeDB()
	_, err = provider.DownTo(ctx, version)
	return err
}

// CheckServerVersion is checkServerVersion, for its test.
var CheckServerVersion = checkServerVersion
