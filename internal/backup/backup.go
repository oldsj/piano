// Package backup writes the install's data to one encrypted file and reads it back: `app backup`
// and `app restore`. One install is one household's database, so a backup is one household's
// data, encrypted (AES-256-GCM) with that install's own key, which is in a Secret and never in
// the database or the file. Without the key the file says nothing, to its storage or to whoever
// operates it.
//
// Write runs as database role backup, which can read the tables below and change nothing. It
// copies every table in one snapshot. Restore runs as the owner, into a migrated database at the
// same schema version whose tables are empty, in one transaction: a file that cannot be read to
// its end (wrong key, damaged, cut short) restores nothing.
//
// It is a logical copy of the rows, for moving or recovering one install. It does not replace
// the database cluster's own continuous backups.
package backup

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/db"
	"app/internal/invariant"
)

// KeySize is the size of the backup key in bytes: AES-256.
const KeySize = 32

var (
	// ErrKey: the key is not KeySize bytes.
	ErrKey = errors.New("backup: the key must be 32 random bytes (base64 in the environment: openssl rand -base64 32)")
	// ErrUnreadable: the file is not a backup, was made with another key, is damaged or was cut
	// short. Deliberately one error, with no detail.
	ErrUnreadable = errors.New("backup: the file cannot be read: wrong key, damaged, or not a whole backup")
	// ErrSchema: the file was made at another schema version than the database is at.
	ErrSchema = errors.New("backup: the backup and the database are at different schema versions")
	// ErrNotEmpty: a table to restore into already holds rows.
	ErrNotEmpty = errors.New("backup: the database is not empty; restore into a newly migrated one")
)

// A table to back up. The statements are constants: no SQL is built from a name.
type table struct {
	name, copyOut, copyIn, any string
}

// tables is every table a backup holds, parents before the tables that refer to them. A new
// table goes here (and into role backup's grants) or into skipped:
// TestEveryTableIsBackedUpOrSkipped fails until it is in one.
var tables = []table{
	{"notes", `COPY notes TO STDOUT (FORMAT binary)`, `COPY notes FROM STDIN (FORMAT binary)`, `SELECT EXISTS (SELECT FROM notes)`},
	{"api_tokens", `COPY api_tokens TO STDOUT (FORMAT binary)`, `COPY api_tokens FROM STDIN (FORMAT binary)`, `SELECT EXISTS (SELECT FROM api_tokens)`},
	{"audit_log", `COPY audit_log TO STDOUT (FORMAT binary)`, `COPY audit_log FROM STDIN (FORMAT binary)`, `SELECT EXISTS (SELECT FROM audit_log)`},
}

// skipped is every table a backup leaves out, and why.
var skipped = map[string]string{
	"auth_sessions":    "browser sessions end with the install they were made on: people log in again",
	"goose_db_version": "the schema's version travels in the backup's header; migrations make the schema",
}

// Tables is the names of the tables a backup holds, and Skipped those it leaves out.
func Tables() (held []string, left map[string]string) {
	for _, t := range tables {
		held = append(held, t.name)
	}
	return held, skipped
}

// header is the first record of a backup.
type header struct {
	Format  int       `json:"format"`
	Schema  int64     `json:"schema"`
	Created time.Time `json:"created"`
	Tables  []string  `json:"tables"`
}

// Stats is what a backup or a restore did, in counts: what the job logs.
type Stats struct {
	Tables int
	Rows   int64
	// Bytes is the size of the encrypted file written (Write only).
	Bytes int64
}

// Records inside the encrypted stream: one byte of kind, four of length, the payload.
const (
	recHeader = 'H'
	recTable  = 'T'
	recData   = 'D'
	recEnd    = 'E'
	maxRecord = 1 << 20
)

func writeRecord(w io.Writer, kind byte, payload []byte) error {
	head := []byte{kind, 0, 0, 0, 0}
	binary.BigEndian.PutUint32(head[1:], uint32(len(payload))) //nolint:gosec // G115: callers stay under maxRecord
	if _, err := w.Write(head); err != nil {
		return err
	}
	_, err := w.Write(payload)
	return err
}

func readRecord(r io.Reader) (kind byte, payload []byte, err error) {
	head := make([]byte, 5)
	if _, err := io.ReadFull(r, head); err != nil {
		return 0, nil, ErrUnreadable
	}
	size := binary.BigEndian.Uint32(head[1:])
	if size > maxRecord {
		return 0, nil, ErrUnreadable
	}
	payload = make([]byte, size)
	if _, err := io.ReadFull(r, payload); err != nil {
		return 0, nil, ErrUnreadable
	}
	return head[0], payload, nil
}

// dataWriter turns what COPY sends into data records.
type dataWriter struct{ w io.Writer }

func (d dataWriter) Write(p []byte) (int, error) {
	for off := 0; off < len(p); off += maxRecord {
		if err := writeRecord(d.w, recData, p[off:min(off+maxRecord, len(p))]); err != nil {
			return off, err
		}
	}
	return len(p), nil
}

// Write copies every table, as one snapshot, encrypted with key, to w. pool is database role
// backup's. It logs counts only.
func Write(ctx context.Context, log *slog.Logger, pool *pgxpool.Pool, key []byte, w io.Writer) (Stats, error) {
	schema, err := db.LatestVersion()
	if err != nil {
		return Stats{}, err
	}
	sealed, err := newSealWriter(w, key)
	if err != nil {
		return Stats{}, err
	}
	// One snapshot for every table, so the copy is of one moment.
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return Stats{}, errors.New("backup: could not start the snapshot")
	}
	defer func() { _ = tx.Rollback(context.WithoutCancel(ctx)) }()

	names, _ := Tables()
	h, err := json.Marshal(header{Format: 1, Schema: schema, Created: time.Now().UTC().Truncate(time.Second), Tables: names})
	if err != nil {
		return Stats{}, err
	}
	if err := writeRecord(sealed, recHeader, h); err != nil {
		return Stats{}, errors.New("backup: could not write the file")
	}
	stats := Stats{}
	for _, t := range tables {
		if err := writeRecord(sealed, recTable, []byte(t.name)); err != nil {
			return Stats{}, errors.New("backup: could not write the file")
		}
		tag, err := tx.Conn().PgConn().CopyTo(ctx, dataWriter{sealed}, t.copyOut)
		if err != nil {
			// The driver's error can quote a row. The table's name is enough.
			return Stats{}, fmt.Errorf("backup: could not copy table %s (is it in role backup's grants?)", t.name)
		}
		rows := make([]byte, 8)
		binary.BigEndian.PutUint64(rows, uint64(tag.RowsAffected())) //nolint:gosec // G115: a row count is not negative
		if err := writeRecord(sealed, recEnd, rows); err != nil {
			return Stats{}, errors.New("backup: could not write the file")
		}
		stats.Tables++
		stats.Rows += tag.RowsAffected()
	}
	if err := sealed.Close(); err != nil {
		return Stats{}, errors.New("backup: could not write the file")
	}
	stats.Bytes = sealed.total
	// What must be true of any backup, whatever the data: stated, not assumed.
	var inv invariant.Check
	inv.That(stats.Tables == len(tables), "every table the backup holds was copied", "copied", stats.Tables, "want", len(tables))
	inv.That(stats.Rows >= 0, "the row count is not negative", "rows", stats.Rows)
	inv.That(stats.Bytes > int64(len(magic)), "the file holds more than its first line", "bytes", stats.Bytes)
	if err := inv.Err(); err != nil {
		return Stats{}, err
	}
	log.InfoContext(ctx, "backup written", "tables", stats.Tables, "rows", stats.Rows, "bytes", stats.Bytes, "schema", schema)
	return stats, nil
}

// Restore reads a backup made with key from r into the database, as its owner. The database must
// be migrated to the backup's schema version and the backup's tables must be empty. All of it or
// nothing: one transaction, committed only when the file has been read to its authenticated end.
func Restore(ctx context.Context, log *slog.Logger, pool *pgxpool.Pool, key []byte, r io.Reader) (Stats, error) {
	opened, err := newOpenReader(r, key)
	if err != nil {
		return Stats{}, err
	}
	kind, payload, err := readRecord(opened)
	if err != nil || kind != recHeader {
		return Stats{}, ErrUnreadable
	}
	var h header
	if err := json.Unmarshal(payload, &h); err != nil || h.Format != 1 {
		return Stats{}, ErrUnreadable
	}
	current, err := db.CurrentVersion(ctx, pool)
	if err != nil {
		return Stats{}, err
	}
	if current != h.Schema {
		return Stats{}, fmt.Errorf("%w: the backup is at %d, the database at %d; migrate the database with the app version that made the backup, restore, then upgrade", ErrSchema, h.Schema, current)
	}

	tx, err := pool.Begin(ctx)
	if err != nil {
		return Stats{}, errors.New("backup: could not start the restore")
	}
	defer func() { _ = tx.Rollback(context.WithoutCancel(ctx)) }()
	stats := Stats{}
	for _, t := range tables {
		kind, payload, err := readRecord(opened)
		if err != nil || kind != recTable || string(payload) != t.name {
			return Stats{}, ErrUnreadable // another table than this version of the app expects here
		}
		var any bool
		if err := tx.QueryRow(ctx, t.any).Scan(&any); err != nil {
			return Stats{}, fmt.Errorf("backup: could not look at table %s", t.name)
		}
		if any {
			return Stats{}, fmt.Errorf("%w (table %s holds rows)", ErrNotEmpty, t.name)
		}
		rows := &tableReader{r: opened}
		tag, err := tx.Conn().PgConn().CopyFrom(ctx, rows, t.copyIn)
		if rows.err != nil {
			return Stats{}, rows.err
		}
		if err != nil {
			return Stats{}, fmt.Errorf("backup: could not load table %s", t.name)
		}
		if !rows.ended || tag.RowsAffected() != rows.want {
			return Stats{}, ErrUnreadable
		}
		stats.Tables++
		stats.Rows += tag.RowsAffected()
	}
	// The authenticated end: nothing after the last table, and the last chunk present.
	if n, err := opened.Read(make([]byte, 1)); n != 0 || !errors.Is(err, io.EOF) {
		return Stats{}, ErrUnreadable
	}
	if err := tx.Commit(ctx); err != nil {
		return Stats{}, errors.New("backup: could not commit the restore; nothing was restored")
	}
	log.InfoContext(ctx, "backup restored", "tables", stats.Tables, "rows", stats.Rows, "schema", h.Schema)
	return stats, nil
}

// Verify reads a backup made with key to its authenticated end, without a database, and counts
// what it holds: every table this version of the app backs up, in order, each with as many rows
// as its end record says. `app backup` calls it on the file it has just written, before it keeps
// the file: a backup that does not read back is not stored.
func Verify(key []byte, r io.Reader) (Stats, error) {
	opened, err := newOpenReader(r, key)
	if err != nil {
		return Stats{}, err
	}
	kind, payload, err := readRecord(opened)
	if err != nil || kind != recHeader {
		return Stats{}, ErrUnreadable
	}
	var h header
	if err := json.Unmarshal(payload, &h); err != nil || h.Format != 1 {
		return Stats{}, ErrUnreadable
	}
	stats := Stats{}
	for _, t := range tables {
		kind, payload, err := readRecord(opened)
		if err != nil || kind != recTable || string(payload) != t.name {
			return Stats{}, ErrUnreadable
		}
		rows := &tableReader{r: opened}
		n, err := countTuples(rows)
		if err != nil || !rows.ended || n != rows.want {
			return Stats{}, ErrUnreadable
		}
		stats.Tables++
		stats.Rows += n
	}
	if n, err := opened.Read(make([]byte, 1)); n != 0 || !errors.Is(err, io.EOF) {
		return Stats{}, ErrUnreadable
	}
	return stats, nil
}

// copySignature starts every PostgreSQL binary COPY stream.
var copySignature = []byte("PGCOPY\n\xff\r\n\x00")

// maxField bounds one field of one row, so a damaged length cannot make the count read for ever.
const maxField = 1 << 30

// countTuples reads one table's binary COPY stream and counts its rows: the signature, flags and
// header extension, then for each row a field count and each field's length and bytes, until the
// trailer (a field count of -1), after which nothing may follow.
func countTuples(r io.Reader) (int64, error) {
	head := make([]byte, len(copySignature)+8)
	if _, err := io.ReadFull(r, head); err != nil || string(head[:len(copySignature)]) != string(copySignature) {
		return 0, ErrUnreadable
	}
	if ext := binary.BigEndian.Uint32(head[len(copySignature)+4:]); ext > maxRecord {
		return 0, ErrUnreadable
	} else if _, err := io.CopyN(io.Discard, r, int64(ext)); err != nil {
		return 0, ErrUnreadable
	}
	var rows int64
	short := make([]byte, 4)
	for {
		if _, err := io.ReadFull(r, short[:2]); err != nil {
			return 0, ErrUnreadable
		}
		fields := int16(binary.BigEndian.Uint16(short[:2])) //nolint:gosec // G115: the format's signed field count
		if fields == -1 {
			if n, err := r.Read(short[:1]); n != 0 || !errors.Is(err, io.EOF) {
				return 0, ErrUnreadable
			}
			return rows, nil
		}
		if fields < 0 {
			return 0, ErrUnreadable
		}
		for range fields {
			if _, err := io.ReadFull(r, short); err != nil {
				return 0, ErrUnreadable
			}
			size := int32(binary.BigEndian.Uint32(short)) //nolint:gosec // G115: the format's signed length; -1 is NULL
			if size < -1 || size > maxField {
				return 0, ErrUnreadable
			}
			if size > 0 {
				if _, err := io.CopyN(io.Discard, r, int64(size)); err != nil {
					return 0, ErrUnreadable
				}
			}
		}
		rows++
	}
}

// tableReader gives COPY one table's data records, and stops at its end record.
type tableReader struct {
	r     io.Reader
	buf   []byte
	ended bool
	want  int64
	err   error
}

func (t *tableReader) Read(p []byte) (int, error) {
	for len(t.buf) == 0 {
		if t.ended {
			return 0, io.EOF
		}
		kind, payload, err := readRecord(t.r)
		switch {
		case err != nil:
			t.err = err
			return 0, err
		case kind == recData:
			t.buf = payload
		case kind == recEnd && len(payload) == 8:
			t.ended = true
			t.want = int64(binary.BigEndian.Uint64(payload)) //nolint:gosec // G115: compared with the rows loaded
		default:
			t.err = ErrUnreadable
			return 0, t.err
		}
	}
	n := copy(p, t.buf)
	t.buf = t.buf[n:]
	return n, nil
}
