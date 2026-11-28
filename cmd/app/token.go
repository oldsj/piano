package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"app/internal/auth"
	"app/internal/db/dbq"
)

// runToken is `app token create|list|revoke`: machine tokens for scripts and agents. A token is
// printed once, on stdout, and stored only as a hash.
func runToken(ctx context.Context, e env) error {
	usage := errors.New("usage: app token create --name <name> [--scope read|write] [--person <name>] | list | revoke --name <name>")
	if len(e.args) == 0 {
		return usage
	}
	q := dbq.New(e.pool)
	fs := flag.NewFlagSet("token "+e.args[0], flag.ContinueOnError)
	name := fs.String("name", "", "the token's name: lowercase letters, digits, . _ -")
	scope := fs.String("scope", "read", "read or write")
	person := fs.String("person", "", "whose agent this is, as their name appears in /api/me's stored form (email:<address>, sub:<subject> or the proxy's user): what the token writes is theirs")
	if err := fs.Parse(e.args[1:]); err != nil {
		return err
	}
	if fs.NArg() > 0 {
		return usage
	}
	switch e.args[0] {
	case "create":
		if *scope != "read" && *scope != "write" {
			return errors.New("token create: --scope is read or write")
		}
		tok, hash := auth.NewToken()
		if _, err := q.CreateToken(ctx, dbq.CreateTokenParams{
			Name: *name, TokenHash: hash, Scope: *scope, Person: pgtype.Text{String: *person, Valid: *person != ""},
		}); err != nil {
			return errors.New("token create: could not store it (is the name taken, or not lowercase letters, digits, . _ -?)")
		}
		e.log.InfoContext(ctx, "token created", "scope", *scope)
		_, err := fmt.Fprintln(os.Stdout, tok)
		return err
	case "list":
		rows, err := q.ListTokens(ctx)
		if err != nil {
			return err
		}
		for _, r := range rows {
			used, revoked, who := "never", "-", "-"
			if r.LastUsedAt.Valid {
				used = r.LastUsedAt.Time.UTC().Format(time.RFC3339)
			}
			if r.RevokedAt.Valid {
				revoked = r.RevokedAt.Time.UTC().Format(time.RFC3339)
			}
			if r.Person.Valid {
				who = r.Person.String
			}
			if _, err := fmt.Fprintf(os.Stdout, "%s\t%s\tfor %s\tcreated %s\tlast used %s\trevoked %s\n",
				r.Name, r.Scope, who, r.CreatedAt.UTC().Format(time.RFC3339), used, revoked); err != nil {
				return err
			}
		}
		return nil
	case "revoke":
		n, err := q.RevokeToken(ctx, *name)
		if err != nil {
			return err
		}
		if n == 0 {
			return errors.New("token revoke: no live token by that name")
		}
		e.log.InfoContext(ctx, "token revoked")
		return nil
	}
	return usage
}
