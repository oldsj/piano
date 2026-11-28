package backup_test

import (
	"bytes"
	"crypto/rand"
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/backup"
	"app/internal/db"
	"app/internal/testdb"
	"app/internal/testutil/privacy"
)

func newKey(t *testing.T) []byte {
	t.Helper()
	k := make([]byte, backup.KeySize)
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	return k
}

// seeded is a database with synthetic rows in every table a backup holds, and one in a table it
// leaves out.
func seeded(t *testing.T) *pgxpool.Pool {
	t.Helper()
	s := privacy.Synthetic
	owner := testdb.Migrated(t, "backup")
	for i := range 300 { // enough rows for more than one encrypted chunk
		if _, err := owner.Exec(t.Context(), `INSERT INTO notes (owner, title, body) VALUES ($1, $2, $3)`,
			"email:"+s.Emails[i%2], s.Texts[i%3], strings.Repeat(s.Texts[(i+1)%3]+" "+s.Identifiers[i%3]+"\n", 20)); err != nil {
			t.Fatal(err)
		}
	}
	for _, stmt := range []string{
		`INSERT INTO api_tokens (name, token_hash, scope, person) VALUES ('assistant', sha256('one'), 'write', 'email:` + s.Emails[0] + `'), ('reports', sha256('two'), 'read', NULL)`,
		`UPDATE api_tokens SET revoked_at = now() WHERE name = 'reports'`,
		`INSERT INTO audit_log (caller, auth_kind, action, target_id, detail) SELECT owner, 'session', 'note.create', id, NULL FROM notes`,
		`INSERT INTO auth_sessions (id_hash, subject, expires_at) VALUES (sha256('s'), 'email:` + s.Emails[0] + `', now() + interval '1 hour')`,
	} {
		if _, err := owner.Exec(t.Context(), stmt); err != nil {
			t.Fatal(err)
		}
	}
	return owner
}

// dump is every row of a table as text, in a fixed order: what must be the same after a restore.
func dump(t *testing.T, pool *pgxpool.Pool, table string) []string {
	t.Helper()
	// The table names come from the backup package's own list, not from input.
	rows, err := pool.Query(t.Context(), `SELECT t::text FROM `+pgx.Identifier{table}.Sanitize()+` t ORDER BY 1`)
	if err != nil {
		t.Fatal(err)
	}
	out, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// The restore test (`make restore-test`): a backup made as role backup, restored into a new
// database, gives back every row of every table it holds, exactly; the file shows nothing of
// the data without the key; and the job's logs and errors carry counts only.
func TestBackupRestoresEverything(t *testing.T) {
	g := privacy.NewGuard(t)
	owner := seeded(t)
	key := newKey(t)

	var file bytes.Buffer
	stats, err := backup.Write(t.Context(), g.Logger(), testdb.AsRole(t, owner, "backup"), key, &file)
	g.Error(err)
	if err != nil {
		t.Fatalf("backup as role backup: %v", err)
	}
	held, left := backup.Tables()
	if stats.Tables != len(held) || stats.Rows != 300+2+300 || stats.Bytes != int64(file.Len()) {
		t.Errorf("stats = %+v for a file of %d bytes", stats, file.Len())
	}
	// What `app backup` checks before it keeps a file: it reads back, and holds what was copied.
	if read, err := backup.Verify(key, bytes.NewReader(file.Bytes())); err != nil || read.Tables != stats.Tables || read.Rows != stats.Rows {
		t.Errorf("Verify reads back %+v (%v), the backup wrote %+v", read, err, stats)
	}
	for _, sentinel := range privacy.Synthetic.Sentinels() {
		if bytes.Contains(file.Bytes(), []byte(sentinel)) {
			t.Fatalf("the backup file holds %q in the clear", sentinel)
		}
	}
	for _, name := range append(slices.Clone(held), "auth_sessions") {
		if bytes.Contains(file.Bytes(), []byte(name)) {
			t.Errorf("the backup file names table %s in the clear", name)
		}
	}

	fresh := testdb.New(t)
	restored, err := backup.Restore(t.Context(), g.Logger(), fresh, key, bytes.NewReader(file.Bytes()))
	g.Error(err)
	if err != nil {
		t.Fatalf("restore: %v", err)
	}
	if restored.Tables != stats.Tables || restored.Rows != stats.Rows {
		t.Errorf("restored %+v, backed up %+v", restored, stats)
	}
	for _, table := range held {
		before, after := dump(t, owner, table), dump(t, fresh, table)
		if len(before) == 0 || !slices.Equal(before, after) {
			t.Errorf("table %s: %d rows before, %d after, equal = %v", table, len(before), len(after), slices.Equal(before, after))
		}
	}
	for table := range left {
		if table != "goose_db_version" && len(dump(t, fresh, table)) != 0 {
			t.Errorf("table %s was restored, though a backup leaves it out", table)
		}
	}
	if strings.Contains(g.Logs(), "email:") {
		t.Error("the job's logs name a person")
	}
}

// A file that is not this install's whole backup restores nothing: another key, a changed byte,
// a file cut short anywhere, two backups spliced, or no backup at all.
func TestRestoreRefusesWhatItCannotTrust(t *testing.T) {
	g := privacy.NewGuard(t)
	owner := seeded(t)
	key := newKey(t)
	var file, other bytes.Buffer
	if _, err := backup.Write(t.Context(), g.Logger(), owner, key, &file); err != nil {
		t.Fatal(err)
	}
	if _, err := backup.Write(t.Context(), g.Logger(), owner, key, &other); err != nil {
		t.Fatal(err)
	}
	good := file.Bytes()
	flipped := func(at int) []byte { b := bytes.Clone(good); b[at] ^= 0x01; return b }
	fresh := testdb.New(t)
	for name, tc := range map[string]struct {
		key  []byte
		data []byte
	}{
		"another key":            {newKey(t), good},
		"a changed first byte":   {key, flipped(0)},
		"a changed nonce prefix": {key, flipped(14)},
		"a changed middle byte":  {key, flipped(len(good) / 2)},
		"a changed last byte":    {key, flipped(len(good) - 1)},
		"cut short by one byte":  {key, good[:len(good)-1]},
		"cut at half":            {key, good[:len(good)/2]},
		"only the first bytes":   {key, good[:40]},
		"two backups spliced":    {key, append(bytes.Clone(good[:len(good)/2]), other.Bytes()[other.Len()/2:]...)},
		"not a backup":           {key, []byte(strings.Repeat("just some text\n", 100))},
		"nothing":                {key, nil},
	} {
		_, err := backup.Restore(t.Context(), g.Logger(), fresh, tc.key, bytes.NewReader(tc.data))
		g.Error(err)
		if !errors.Is(err, backup.ErrUnreadable) {
			t.Errorf("%s: %v, want ErrUnreadable", name, err)
		}
		if n := len(dump(t, fresh, "notes")) + len(dump(t, fresh, "audit_log")) + len(dump(t, fresh, "api_tokens")); n != 0 {
			t.Fatalf("%s: %d rows were restored from a file that was refused", name, n)
		}
	}
	for _, short := range [][]byte{nil, make([]byte, 16), make([]byte, 33)} {
		if _, err := backup.Write(t.Context(), g.Logger(), owner, short, &bytes.Buffer{}); !errors.Is(err, backup.ErrKey) {
			t.Errorf("a %d-byte key writes: %v", len(short), err)
		}
		if _, err := backup.Restore(t.Context(), g.Logger(), fresh, short, bytes.NewReader(good)); !errors.Is(err, backup.ErrKey) {
			t.Errorf("a %d-byte key restores: %v", len(short), err)
		}
	}
}

// Restore fills an empty database at the backup's schema version, and no other: not one that
// already holds rows, and not one at another version.
func TestRestoreOnlyIntoAnEmptyDatabaseAtTheSameVersion(t *testing.T) {
	g := privacy.NewGuard(t)
	owner := seeded(t)
	key := newKey(t)
	var file bytes.Buffer
	if _, err := backup.Write(t.Context(), g.Logger(), owner, key, &file); err != nil {
		t.Fatal(err)
	}
	_, err := backup.Restore(t.Context(), g.Logger(), owner, key, bytes.NewReader(file.Bytes()))
	g.Error(err)
	if !errors.Is(err, backup.ErrNotEmpty) {
		t.Errorf("restore over the database it came from: %v, want ErrNotEmpty", err)
	}
	if n := len(dump(t, owner, "notes")); n != 300 {
		t.Errorf("the refused restore left %d notes, want the 300 that were there", n)
	}

	// A database at another schema version: here, one that a newer app version has migrated.
	newer := testdb.New(t)
	latest, err := db.LatestVersion()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := newer.Exec(t.Context(), `INSERT INTO goose_db_version (version_id, is_applied) VALUES ($1, true)`, latest+1); err != nil {
		t.Fatal(err)
	}
	_, err = backup.Restore(t.Context(), g.Logger(), newer, key, bytes.NewReader(file.Bytes()))
	g.Error(err)
	if !errors.Is(err, backup.ErrSchema) {
		t.Errorf("restore into a database one migration ahead: %v, want ErrSchema", err)
	}
	if n := len(dump(t, newer, "notes")); n != 0 {
		t.Errorf("%d notes were restored into a database at another schema version", n)
	}
}

// Every table is a decision: held in the backup, or left out with a reason. A table a migration
// adds and the backup does not know fails here.
func TestEveryTableIsBackedUpOrSkipped(t *testing.T) {
	pool := testdb.New(t)
	rows, err := pool.Query(t.Context(), `SELECT tablename::text FROM pg_tables WHERE schemaname = 'public' ORDER BY 1`)
	if err != nil {
		t.Fatal(err)
	}
	all, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	held, left := backup.Tables()
	for _, table := range all {
		_, isLeft := left[table]
		if slices.Contains(held, table) == isLeft {
			t.Errorf("table %s must be in exactly one of the backup's tables and its skipped list (held=%v, skipped=%v)",
				table, slices.Contains(held, table), isLeft)
		}
	}
	for _, table := range held {
		if !slices.Contains(all, table) {
			t.Errorf("the backup holds table %s, which does not exist", table)
		}
	}
	for table, why := range left {
		if why == "" {
			t.Errorf("table %s is skipped without a reason", table)
		}
	}
}
