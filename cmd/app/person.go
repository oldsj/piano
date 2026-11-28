package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"app/internal/db/dbq"
	"app/internal/writes"
)

// runPerson is `app person export|delete --name <owner>`: the operator's way to give a person
// their data or delete it, for someone who cannot sign in to do it themselves. The name is as
// rows store their owner (email:<address>, sub:<subject>, or the proxy's user). As the database
// owner: delete also revokes the tokens made for the person, which only the owner may.
func runPerson(ctx context.Context, e env) error {
	usage := errors.New("usage: app person export --name <owner> | delete --name <owner>")
	if len(e.args) == 0 {
		return usage
	}
	fs := flag.NewFlagSet("person "+e.args[0], flag.ContinueOnError)
	name := fs.String("name", "", "whose data: the owner as rows store it")
	if err := fs.Parse(e.args[1:]); err != nil {
		return err
	}
	if *name == "" || fs.NArg() > 0 {
		return usage
	}
	q := dbq.New(e.pool)
	switch e.args[0] {
	case "export":
		notes, err := q.ListNotesByOwner(ctx, *name)
		if err != nil {
			return errors.New("person export: could not read the notes")
		}
		// The person's data goes to stdout, for the operator to hand over; the log gets a count.
		e.log.InfoContext(ctx, "person exported", "notes", len(notes))
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		return enc.Encode(struct {
			Person     string     `json:"person"`
			ExportedAt time.Time  `json:"exportedAt"`
			Notes      []dbq.Note `json:"notes"`
		}{*name, time.Now().UTC(), notes})
	case "delete":
		n, err := writes.New(e.log, e.pool).DeletePersonData(ctx, writes.Caller{Name: "cli", Kind: "cli", Owner: "cli"}, *name)
		if err != nil {
			return err
		}
		revoked, err := q.RevokeTokensOf(ctx, pgtype.Text{String: *name, Valid: true})
		if err != nil {
			return errors.New("person delete: the notes are deleted, but the tokens made for the person could not be revoked (this takes the database owner): revoke them with `app token revoke`")
		}
		e.log.InfoContext(ctx, "person deleted", "notes", n, "tokens_revoked", revoked)
		return nil
	}
	return usage
}
