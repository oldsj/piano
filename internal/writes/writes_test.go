package writes_test

import (
	"errors"
	"io"
	"log/slog"
	"slices"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/testdb"
	"app/internal/testutil/privacy"
	"app/internal/writes"
)

// pools is the owner's pool, for setting up and looking, and one that runs as role writer, so a
// write that needs more than writer's grants fails the test.
func pools(t *testing.T) (owner, writer *pgxpool.Pool) {
	t.Helper()
	owner = testdb.Migrated(t, "writer")
	return owner, testdb.AsRole(t, owner, "writer")
}

func audits(t *testing.T, owner *pgxpool.Pool) []string {
	t.Helper()
	rows, err := owner.Query(t.Context(), `SELECT caller || ' ' || auth_kind || ' ' || action || ' ' || target_id || coalesce(' ' || detail, '') FROM audit_log ORDER BY at, id`)
	if err != nil {
		t.Fatal(err)
	}
	out, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// Each write changes its row, as role writer, and records one audit row saying who did what to
// which row. Neither the audit log, nor the logs, nor an error carries what was written.
func TestWritesAreAudited(t *testing.T) {
	g := privacy.NewGuard(t)
	s := privacy.Synthetic
	owner, writer := pools(t)
	w := writes.New(g.Logger(), writer)
	ada := writes.Caller{Name: "email:" + s.Emails[0], Kind: "session", Owner: "email:" + s.Emails[0]}
	agent := writes.Caller{Name: "assistant", Kind: "token", Owner: "email:" + s.Emails[1]}

	note, err := w.CreateNote(t.Context(), ada, s.Texts[0], s.Texts[1])
	g.Error(err)
	if err != nil || note.Owner != ada.Owner || note.Title != s.Texts[0] {
		t.Fatalf("create: %+v, %v", note, err)
	}
	theirs, err := w.CreateNote(t.Context(), agent, s.Texts[2], "")
	g.Error(err)
	if err != nil || theirs.Owner != "email:"+s.Emails[1] {
		t.Fatalf("a person's agent creates: owner %q, %v", theirs.Owner, err)
	}
	updated, err := w.UpdateNote(t.Context(), agent, note.ID, s.Texts[2], s.Messages[0])
	g.Error(err)
	if err != nil || updated.Title != s.Texts[2] || updated.Owner != ada.Owner {
		t.Fatalf("update keeps the owner: %+v, %v", updated, err)
	}
	err = w.DeleteNote(t.Context(), writes.Caller{Name: "cli", Kind: "cli", Owner: "cli"}, note.ID)
	g.Error(err)
	if err != nil {
		t.Fatalf("delete: %v", err)
	}

	got := audits(t, owner)
	want := []string{
		ada.Name + " session note.create " + note.ID.String(),
		"assistant token note.create " + theirs.ID.String(),
		"assistant token note.update " + note.ID.String(),
		"cli cli note.delete " + note.ID.String(),
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("audit log:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	// The audit log names callers, which is its purpose, and nothing of what they wrote.
	var leaked int
	if err := owner.QueryRow(t.Context(), `SELECT count(*) FROM audit_log a WHERE a::text ILIKE ANY($1)`,
		[]string{"%" + s.Texts[0] + "%", "%" + s.Texts[1] + "%", "%" + s.Texts[2] + "%", "%" + s.Messages[0] + "%"}).Scan(&leaked); err != nil || leaked != 0 {
		t.Errorf("%d audit rows hold a note's text (%v)", leaked, err)
	}

	// What is not there, and who may not write: an error, and no audit row.
	missing := uuid.Must(uuid.NewV7())
	_, err = w.UpdateNote(t.Context(), ada, missing, "x", "")
	g.Error(err)
	if !errors.Is(err, writes.ErrNotFound) {
		t.Errorf("update of a note that is not there: %v", err)
	}
	if err := w.DeleteNote(t.Context(), ada, missing); !errors.Is(err, writes.ErrNotFound) {
		t.Errorf("delete of a note that is not there: %v", err)
	}
	for name, who := range map[string]writes.Caller{
		"anonymous":      {Name: "anonymous", Kind: "none", Owner: "anonymous"},
		"no name":        {Kind: "session"},
		"no owner":       {Name: "ada", Kind: "proxy"},
		"a name of text": {Name: "ada lovelace\n", Kind: "proxy", Owner: "ada"},
	} {
		if _, err := w.CreateNote(t.Context(), who, "x", ""); !errors.Is(err, writes.ErrCaller) {
			t.Errorf("%s: %v, want ErrCaller", name, err)
		}
	}
	if n := len(audits(t, owner)); n != len(want) {
		t.Errorf("%d audit rows after the refused writes, want %d", n, len(want))
	}
}

// If the audit row cannot be written, the change is not made either.
func TestNoWriteWithoutItsAuditRow(t *testing.T) {
	g := privacy.NewGuard(t)
	owner, writer := pools(t)
	w := writes.New(g.Logger(), writer)
	cli := writes.Caller{Name: "cli", Kind: "cli", Owner: "cli"}
	note, err := w.CreateNote(t.Context(), cli, privacy.Synthetic.Texts[0], "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := owner.Exec(t.Context(), `REVOKE INSERT ON audit_log FROM writer`); err != nil {
		t.Fatal(err)
	}

	_, err = w.CreateNote(t.Context(), cli, privacy.Synthetic.Texts[1], "")
	g.Error(err)
	if err == nil {
		t.Error("a note was created without its audit row")
	}
	_, err = w.UpdateNote(t.Context(), cli, note.ID, privacy.Synthetic.Texts[2], "")
	g.Error(err)
	if err == nil {
		t.Error("a note was updated without its audit row")
	}
	err = w.DeleteNote(t.Context(), cli, note.ID)
	g.Error(err)
	if err == nil {
		t.Error("a note was deleted without its audit row")
	}
	var n int
	var title string
	if err := owner.QueryRow(t.Context(), `SELECT count(*), min(title) FROM notes`).Scan(&n, &title); err != nil || n != 1 || title != privacy.Synthetic.Texts[0] {
		t.Errorf("after three writes that could not be audited: %d notes, the first titled as before = %v (%v)", n, title == privacy.Synthetic.Texts[0], err)
	}
}

// A person's data is deleted whole, at their request, and only theirs: their notes (each with an
// audit row that says it was deleted, by whom, and nothing of what it held) and their sessions.
func TestDeletePersonData(t *testing.T) {
	g := privacy.NewGuard(t)
	s := privacy.Synthetic
	owner, writer := pools(t)
	w := writes.New(g.Logger(), writer)
	ada := writes.Caller{Name: "email:" + s.Emails[0], Kind: "session", Owner: "email:" + s.Emails[0]}
	bo := writes.Caller{Name: "email:" + s.Emails[1], Kind: "session", Owner: "email:" + s.Emails[1]}
	agent := writes.Caller{Name: "assistant", Kind: "token", Owner: ada.Owner}
	var ids []string
	for _, c := range []writes.Caller{ada, agent, bo} {
		n, err := w.CreateNote(t.Context(), c, s.Texts[0], s.Texts[1])
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, n.ID.String())
	}
	for _, subject := range []string{ada.Owner, bo.Owner} {
		if _, err := owner.Exec(t.Context(), `INSERT INTO auth_sessions (id_hash, subject, expires_at) VALUES (sha256(convert_to($1, 'UTF8')), $1, now() + interval '1 hour')`, subject); err != nil {
			t.Fatal(err)
		}
	}
	before := len(audits(t, owner))

	n, err := w.DeletePersonData(t.Context(), ada, ada.Owner)
	g.Error(err)
	if err != nil || n != 2 {
		t.Fatalf("deleted %d notes, %v; want the 2 that are hers (one written by her agent)", n, err)
	}
	var notes, sessions int
	var left string
	if err := owner.QueryRow(t.Context(), `SELECT (SELECT count(*) FROM notes), (SELECT count(*) FROM auth_sessions), (SELECT min(owner) FROM notes)`).Scan(&notes, &sessions, &left); err != nil {
		t.Fatal(err)
	}
	if notes != 1 || sessions != 1 || left != bo.Owner {
		t.Errorf("after the delete: %d notes and %d sessions left, the note someone else's = %v", notes, sessions, left == bo.Owner)
	}
	got := audits(t, owner)[before:]
	slices.Sort(got)
	want := []string{ada.Name + " session note.delete " + ids[0] + " person_data", ada.Name + " session note.delete " + ids[1] + " person_data"}
	slices.Sort(want)
	if !slices.Equal(got, want) {
		t.Errorf("audit rows: %q, want %q", got, want)
	}
	// Again: nothing left to delete, and nothing recorded.
	if n, err := w.DeletePersonData(t.Context(), ada, ada.Owner); err != nil || n != 0 {
		t.Errorf("a second delete: %d, %v", n, err)
	}
	if _, err := w.DeletePersonData(t.Context(), writes.Caller{Name: "anonymous", Kind: "none", Owner: "anonymous"}, bo.Owner); !errors.Is(err, writes.ErrCaller) {
		t.Errorf("a caller who may not write deletes someone's data: %v", err)
	}
	if _, err := w.DeletePersonData(t.Context(), ada, ""); !errors.Is(err, writes.ErrCaller) {
		t.Errorf("a delete that names nobody: %v", err)
	}
}

// Every table whose rows belong to a person is one a person can export and delete: a table with
// an owner column that the writes package does not list fails here.
func TestEveryTableWithAnOwnerIsExportedAndDeleted(t *testing.T) {
	owner, _ := pools(t)
	rows, err := owner.Query(t.Context(), `SELECT table_name::text FROM information_schema.columns
		WHERE table_schema = 'public' AND column_name = 'owner' ORDER BY 1`)
	if err != nil {
		t.Fatal(err)
	}
	found, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	listed := slices.Clone(writes.PersonalTables)
	slices.Sort(listed)
	if !slices.Equal(found, listed) {
		t.Errorf("tables with an owner column: %v; writes.PersonalTables: %v. Add the table there, to the export (exportMyData, `app person export`) and to DeletePersonData", found, listed)
	}
	// And after a delete no listed table holds a row of the person's.
	w := writes.New(slog.New(slog.NewTextHandler(io.Discard, nil)), owner)
	cli := writes.Caller{Name: "cli", Kind: "cli", Owner: "someone"}
	if _, err := w.CreateNote(t.Context(), cli, "x", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := w.DeletePersonData(t.Context(), cli, "someone"); err != nil {
		t.Fatal(err)
	}
	for _, table := range writes.PersonalTables {
		var n int
		if err := owner.QueryRow(t.Context(), `SELECT count(*) FROM `+pgx.Identifier{table}.Sanitize()+` WHERE owner = 'someone'`).Scan(&n); err != nil || n != 0 {
			t.Errorf("table %s still holds %d rows of a person whose data was deleted (%v)", table, n, err)
		}
	}
}
