package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"slices"
	"strings"
	"time"

	"app/internal/backup"
	"app/internal/invariant"
)

// Backup files are named so that sorting by name is sorting by time.
const (
	backupPrefix = "backup-"
	backupSuffix = ".bak"
	backupStamp  = "20060102T150405Z"
)

// now is the clock, so a test can make several backups "at" different times.
var now = time.Now

// runBackup is `app backup`: one encrypted file of the install's data in BACKUP_DIR, as database
// role backup (DATABASE_URL is that role's), then the files beyond BACKUP_KEEP deleted. One
// attempt: a failure exits non-zero and the next scheduled run makes the next backup.
func runBackup(ctx context.Context, e env) error {
	key, err := e.cfg.RequireBackup()
	if err != nil {
		return err
	}
	// A root: nothing here can name a file outside the directory.
	dir, err := os.OpenRoot(e.cfg.BackupDir)
	if err != nil {
		return errors.New("backup: BACKUP_DIR cannot be opened: is the volume mounted?")
	}
	defer func() { _ = dir.Close() }()

	name := backupPrefix + now().UTC().Format(backupStamp) + backupSuffix
	// Written under another name and renamed when whole, so a file that ends in .bak is complete.
	partial := name + ".partial"
	f, err := dir.OpenFile(partial, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return errors.New("backup: cannot create a file in BACKUP_DIR")
	}
	written, err := backup.Write(ctx, e.log, e.pool, key, f)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		// The invariant of a backup, checked before the file is kept: it reads back, with this
		// key, to its end, and holds the tables and rows that were copied.
		err = verifyBackup(dir, partial, key, written)
	}
	if err == nil {
		err = dir.Rename(partial, name)
	}
	if err != nil {
		_ = dir.Remove(partial)
		return err
	}
	return pruneBackups(ctx, e, dir)
}

// verifyBackup reads the file just written back and holds it to what was copied.
func verifyBackup(dir *os.Root, name string, key []byte, written backup.Stats) error {
	f, err := dir.Open(name)
	if err != nil {
		return errors.New("backup: cannot read back the file just written")
	}
	defer func() { _ = f.Close() }()
	read, err := backup.Verify(key, f)
	var inv invariant.Check
	inv.That(err == nil, "the backup reads back with its key, to its end")
	inv.That(read.Tables == written.Tables, "the backup holds the tables that were copied", "read", read.Tables, "copied", written.Tables)
	inv.That(read.Rows == written.Rows, "the backup holds the rows that were copied", "read", read.Rows, "copied", written.Rows)
	return inv.Err()
}

// pruneBackups deletes all but the BACKUP_KEEP newest backups. Only files it could have written:
// the prefix, a timestamp, the suffix.
func pruneBackups(ctx context.Context, e env, dir *os.Root) error {
	entries, err := os.ReadDir(e.cfg.BackupDir)
	if err != nil {
		return errors.New("backup: cannot list BACKUP_DIR to delete old backups")
	}
	var ours []string
	for _, entry := range entries {
		stamp, isBackup := strings.CutPrefix(strings.TrimSuffix(entry.Name(), backupSuffix), backupPrefix)
		if _, err := time.Parse(backupStamp, stamp); entry.Type().IsRegular() && isBackup && strings.HasSuffix(entry.Name(), backupSuffix) && err == nil {
			ours = append(ours, entry.Name())
		}
	}
	slices.Sort(ours)
	deleted := 0
	for _, old := range ours[:max(0, len(ours)-e.cfg.BackupKeep)] {
		if err := dir.Remove(old); err != nil {
			return errors.New("backup: cannot delete an old backup")
		}
		deleted++
	}
	e.log.InfoContext(ctx, "backups kept", "kept", len(ours)-deleted, "deleted", deleted)
	return nil
}

// runRestore is `app restore --from <file>`: read a backup into the database, as its owner. The
// database must be newly migrated (by the app version that made the backup) and empty.
func runRestore(ctx context.Context, e env) error {
	fs := flag.NewFlagSet("restore", flag.ContinueOnError)
	from := fs.String("from", "", "the backup file")
	if err := fs.Parse(e.args); err != nil {
		return err
	}
	if *from == "" || fs.NArg() > 0 {
		return errors.New("usage: app restore --from <backup file>   (with BACKUP_KEY, and DATABASE_URL for the owner of a newly migrated, empty database)")
	}
	key, err := e.cfg.BackupKeyBytes()
	if err != nil {
		return err
	}
	f, err := os.Open(*from) //nolint:gosec // G304: the operator names the file to restore
	if err != nil {
		return errors.New("restore: cannot open the backup file")
	}
	defer func() { _ = f.Close() }()
	stats, err := backup.Restore(ctx, e.log, e.pool, key, f)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(os.Stdout, "restored %d rows into %d tables\n", stats.Rows, stats.Tables)
	return err
}
