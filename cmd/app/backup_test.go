package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"app/internal/config"
	"app/internal/testdb"
	"app/internal/testutil/privacy"
)

// `app backup` leaves only whole files named by time, keeps the newest BACKUP_KEEP of its own
// and deletes no file it did not write; `app restore` reads one back into an empty database. The
// commands log counts only.
func TestBackupAndRestoreCommands(t *testing.T) {
	g := privacy.NewGuard(t)
	owner := testdb.Migrated(t, "backup")
	title := privacy.Synthetic.Texts[0]
	if _, err := owner.Exec(t.Context(), `INSERT INTO notes (owner, title, body) VALUES ('email:' || $1, $2, $3)`,
		privacy.Synthetic.Emails[0], title, privacy.Synthetic.Texts[1]); err != nil {
		t.Fatal(err)
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	cfg := config.Config{BackupDir: dir, BackupKey: base64.StdEncoding.EncodeToString(raw), BackupKeep: 2}
	e := env{cfg: cfg, log: g.Logger(), pool: testdb.AsRole(t, owner, "backup")}

	// Files that are not this command's: never deleted, whatever their age.
	for _, other := range []string{"notes.txt", "backup-old.bak", "backup-20200101T000000Z.bak.partial"} {
		if err := os.WriteFile(filepath.Join(dir, other), []byte("keep"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	clock := time.Date(2026, 1, 1, 3, 0, 0, 0, time.UTC)
	now = func() time.Time { clock = clock.Add(24 * time.Hour); return clock }
	t.Cleanup(func() { now = time.Now })
	for range 3 {
		err := runBackup(t.Context(), e)
		g.Error(err)
		if err != nil {
			t.Fatalf("app backup: %v", err)
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	want := []string{"backup-20200101T000000Z.bak.partial", "backup-20260103T030000Z.bak", "backup-20260104T030000Z.bak", "backup-old.bak", "notes.txt"}
	if !slices.Equal(names, want) {
		t.Fatalf("after three backups keeping two: %v\nwant %v", names, want)
	}
	newest := filepath.Join(dir, "backup-20260104T030000Z.bak")
	if info, err := os.Stat(newest); err != nil || info.Mode().Perm() != 0o600 {
		t.Errorf("the backup file's mode is %v (%v), want 0600", info.Mode().Perm(), err)
	}
	if data, err := os.ReadFile(newest); err != nil || bytes.Contains(data, []byte(title)) { //nolint:gosec // a test's own file
		t.Errorf("the backup file holds a note's title in the clear (%v)", err)
	}

	// Restore, as the owner of a new database.
	fresh := env{cfg: cfg, log: g.Logger(), pool: testdb.New(t), args: []string{"--from", newest}}
	if err := runRestore(t.Context(), fresh); err != nil {
		t.Fatalf("app restore: %v", err)
	}
	var got string
	if err := fresh.pool.QueryRow(t.Context(), `SELECT title FROM notes`).Scan(&got); err != nil || got != title {
		t.Errorf("the restored note's title is right = %v (%v)", got == title, err)
	}
	// Usage and missing settings are refused before anything is read.
	for name, bad := range map[string]env{
		"no file":     {cfg: cfg, log: g.Logger(), pool: fresh.pool},
		"no key":      {cfg: config.Config{BackupDir: dir}, log: g.Logger(), pool: fresh.pool, args: []string{"--from", newest}},
		"extra words": {cfg: cfg, log: g.Logger(), pool: fresh.pool, args: []string{"--from", newest, "again"}},
		"not a file":  {cfg: cfg, log: g.Logger(), pool: fresh.pool, args: []string{"--from", filepath.Join(dir, "missing.bak")}},
	} {
		err := runRestore(t.Context(), bad)
		g.Error(err)
		if err == nil {
			t.Errorf("app restore with %s succeeded", name)
		}
	}
	if err := runBackup(t.Context(), env{cfg: config.Config{BackupKey: cfg.BackupKey}, log: g.Logger(), pool: e.pool}); err == nil || !strings.Contains(err.Error(), "BACKUP_DIR") {
		t.Errorf("app backup without BACKUP_DIR: %v", err)
	}
	if err := runBackup(t.Context(), env{cfg: config.Config{BackupKey: cfg.BackupKey, BackupDir: filepath.Join(dir, "nowhere")}, log: g.Logger(), pool: e.pool}); err == nil {
		t.Error("app backup into a directory that is not there succeeded")
	}
}
