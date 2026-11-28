// Package writes is every change a person or an agent makes, through the API or the CLI. Each
// runs in one database transaction with its audit_log row, as database role writer: if the audit
// row cannot be written, neither is the change. The audit row says who did what to which row, in
// ids and short codes; never what a person wrote.
//
// It is the only package that changes the app's data. internal/server holds a Store and no
// writing database pool of its own, so a handler cannot change a row without leaving an audit
// row behind.
package writes

import (
	"context"
	"errors"
	"log/slog"
	"regexp"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/db/dbq"
)

// Caller is who made a write.
type Caller struct {
	// Name is the session's subject, the proxy's user, the token's name, or "cli".
	Name string
	// Kind is session, proxy, token or cli.
	Kind string
	// Owner is the name a row this caller writes is stored under: Name, or the person a token was
	// made for.
	Owner string
}

var (
	// ErrNotFound: no such row.
	ErrNotFound = errors.New("writes: not found")
	// ErrCaller: the caller is not one that may write (no name, or a kind that never writes).
	ErrCaller = errors.New("writes: not a caller who may write")
)

var callerName = regexp.MustCompile(`^[\x21-\x7e]{1,256}$`)

func (c Caller) valid() bool {
	switch c.Kind {
	case "session", "proxy", "token", "cli":
		return callerName.MatchString(c.Name) && callerName.MatchString(c.Owner)
	}
	return false
}

// Store makes the writes.
type Store struct {
	log  *slog.Logger
	pool *pgxpool.Pool
}

// New makes a Store on pool, which is database role writer's (or the owner's, on a developer's
// machine).
func New(log *slog.Logger, pool *pgxpool.Pool) *Store {
	return &Store{log: log, pool: pool}
}

// audit is what a change reports for its audit row.
type audit struct {
	action string
	target uuid.UUID
	// detail is a code or an id, when the action has one; never free text.
	detail string
}

// write runs change and records its audit row in one transaction: both or neither.
func (s *Store) write(ctx context.Context, who Caller, change func(q *dbq.Queries) (audit, error)) error {
	if !who.valid() {
		return ErrCaller
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return errors.New("writes: could not start the transaction")
	}
	defer func() { _ = tx.Rollback(context.WithoutCancel(ctx)) }()
	q := dbq.New(tx)
	a, err := change(q)
	if err != nil {
		return err
	}
	if err := q.InsertAudit(ctx, dbq.InsertAuditParams{
		Caller: who.Name, AuthKind: who.Kind, Action: a.action, TargetID: a.target,
		Detail: pgtype.Text{String: a.detail, Valid: a.detail != ""},
	}); err != nil {
		return errors.New("writes: could not record the audit row; nothing was changed")
	}
	if err := tx.Commit(ctx); err != nil {
		return errors.New("writes: could not commit; nothing was changed")
	}
	// Ids, the action and the kind of caller: never the caller's name or what was written.
	s.log.InfoContext(ctx, "write", "action", a.action, "target", a.target, "caller_kind", who.Kind)
	return nil
}

// CreateNote adds a note, owned by the caller.
func (s *Store) CreateNote(ctx context.Context, who Caller, title, body string) (dbq.Note, error) {
	var note dbq.Note
	err := s.write(ctx, who, func(q *dbq.Queries) (audit, error) {
		var err error
		note, err = q.CreateNote(ctx, dbq.CreateNoteParams{Owner: who.Owner, Title: title, Body: body})
		if err != nil {
			return audit{}, errors.New("writes: could not store the note")
		}
		return audit{action: "note.create", target: note.ID}, nil
	})
	return note, err
}

// UpdateNote replaces a note's title and body. Its owner stays who wrote it.
func (s *Store) UpdateNote(ctx context.Context, who Caller, id uuid.UUID, title, body string) (dbq.Note, error) {
	var note dbq.Note
	err := s.write(ctx, who, func(q *dbq.Queries) (audit, error) {
		var err error
		note, err = q.UpdateNote(ctx, dbq.UpdateNoteParams{ID: id, Title: title, Body: body})
		if errors.Is(err, pgx.ErrNoRows) {
			return audit{}, ErrNotFound
		}
		if err != nil {
			return audit{}, errors.New("writes: could not store the note")
		}
		return audit{action: "note.update", target: id}, nil
	})
	return note, err
}

// DeleteNote deletes a note.
func (s *Store) DeleteNote(ctx context.Context, who Caller, id uuid.UUID) error {
	return s.write(ctx, who, func(q *dbq.Queries) (audit, error) {
		n, err := q.DeleteNote(ctx, id)
		if err != nil {
			return audit{}, errors.New("writes: could not delete the note")
		}
		if n == 0 {
			return audit{}, ErrNotFound
		}
		return audit{action: "note.delete", target: id}, nil
	})
}

// PersonalTables is every table whose rows belong to a person (an owner column): each must be in
// a person's export (internal/server, exportMyData; `app person export`) and be emptied of their
// rows by DeletePersonData. TestEveryTableWithAnOwnerIsExportedAndDeleted fails for a table with
// an owner column that is not listed here.
var PersonalTables = []string{"notes"}

// DeletePersonData deletes everything person wrote and ends their browser sessions, at their own
// request (the API: who is that person, or their agent) or the operator's (the CLI). Each deleted
// row gets its audit row, which keeps that it was deleted and by whom, never what it held.
func (s *Store) DeletePersonData(ctx context.Context, who Caller, person string) (notes int, err error) {
	if !callerName.MatchString(person) {
		return 0, ErrCaller
	}
	if !who.valid() {
		return 0, ErrCaller
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return 0, errors.New("writes: could not start the transaction")
	}
	defer func() { _ = tx.Rollback(context.WithoutCancel(ctx)) }()
	q := dbq.New(tx)
	ids, err := q.DeleteNotesByOwner(ctx, person)
	if err != nil {
		return 0, errors.New("writes: could not delete the notes")
	}
	for _, id := range ids {
		if err := q.InsertAudit(ctx, dbq.InsertAuditParams{
			Caller: who.Name, AuthKind: who.Kind, Action: "note.delete", TargetID: id,
			Detail: pgtype.Text{String: "person_data", Valid: true},
		}); err != nil {
			return 0, errors.New("writes: could not record the audit rows; nothing was deleted")
		}
	}
	sessions, err := q.DeleteSessionsOf(ctx, person)
	if err != nil {
		return 0, errors.New("writes: could not end the sessions; nothing was deleted")
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, errors.New("writes: could not commit; nothing was deleted")
	}
	s.log.InfoContext(ctx, "person data deleted", "notes", len(ids), "sessions", sessions, "caller_kind", who.Kind)
	return len(ids), nil
}
