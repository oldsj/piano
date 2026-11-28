// Command app is the whole service in one binary: `app <command>`. `serve` is the default.
// A new command is one entry in the commands table below, or, when it belongs to a template
// option, one file here that adds itself to the table from init.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/auth"
	"app/internal/config"
	"app/internal/db"
	"app/internal/server"
	"app/internal/writes"
)

// env is what a command gets: validated config, a logger, its arguments, and a pool when the
// command asked for one.
type env struct {
	cfg  config.Config
	log  *slog.Logger
	args []string
	pool *pgxpool.Pool
}

type command struct {
	run func(ctx context.Context, e env) error
	// database: open a pool on DATABASE_URL first. Whose URL that is differs per command.
	database bool
}

var commands = map[string]command{
	"serve":   {run: serve},                      // roles reader and writer; never the owner, never migrates
	"migrate": {run: migrate, database: true},    // the owner
	"token":   {run: runToken, database: true},   // the owner: create, list and revoke machine tokens
	"person":  {run: runPerson, database: true},  // the owner: export or delete one person's data
	"backup":  {run: runBackup, database: true},  // role backup: one encrypted file of the install's data
	"restore": {run: runRestore, database: true}, // the owner: read a backup into a newly migrated database
}

// serve's pools stay within the reader and writer roles' connection limits, with room for a
// second pod during a rollout.
const (
	serveReaderConns = 4
	serveWriterConns = 2
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil {
		slog.Error("exit", "err", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	name := "serve"
	if len(args) > 0 {
		name, args = args[0], args[1:]
	}
	cmd, ok := commands[name]
	if !ok {
		names := make([]string, 0, len(commands))
		for n := range commands {
			names = append(names, n)
		}
		slices.Sort(names)
		return fmt.Errorf("unknown command %q (want one of: %s)", name, strings.Join(names, ", "))
	}
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	// Logs go to stderr: stdout is for a command's own output (a new token, a list).
	log := slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: cfg.LogLevel})).With("command", name)
	slog.SetDefault(log)

	e := env{cfg: cfg, log: log, args: args}
	if cmd.database {
		if err := cfg.RequireDatabase(); err != nil {
			return err
		}
		if e.pool, err = db.Open(ctx, cfg.DatabaseURL); err != nil {
			return err
		}
		defer e.pool.Close()
	}
	return cmd.run(ctx, e)
}

func migrate(ctx context.Context, e env) error {
	return db.Migrate(ctx, e.pool, e.log)
}

// serve answers reads as database role reader and makes its few writes, and keeps sessions, as
// role writer. It never holds the owner's credentials and never migrates: `app migrate` is its
// own step (a Job in the chart, `make dev` locally).
func serve(ctx context.Context, e env) error {
	if err := e.cfg.RequireServe(); err != nil {
		return err
	}
	reader, err := db.OpenMax(ctx, e.cfg.ReaderDatabaseURL, serveReaderConns)
	if err != nil {
		return err
	}
	defer reader.Close()
	writer, err := db.OpenMax(ctx, e.cfg.WriterDatabaseURL, serveWriterConns)
	if err != nil {
		return err
	}
	defer writer.Close()
	a, err := newAuth(ctx, e, writer)
	if err != nil {
		return err
	}
	srv := server.New(e.log, reader, writes.New(e.log, writer), a,
		server.Options{AllowedHosts: e.cfg.HTTPAllowedHosts, TrustedProxies: e.cfg.TrustedProxies, MCP: e.cfg.MCPEnabled})
	h, err := srv.Handler()
	if err != nil {
		return err
	}
	return server.Serve(ctx, e.log, e.cfg.ListenAddr, h, srv.Drain)
}

// newOIDCProvider is set by oidc.go, which exists only in an app generated with the template's
// oidc option. Without it AUTH_MODE=oidc is refused at start.
var newOIDCProvider func(ctx context.Context, cfg config.Config) (auth.Provider, error)

// newAuth builds serve's auth from config (RequireServe has checked it). Sessions and token
// checks go through the writer pool.
func newAuth(ctx context.Context, e env, writer *pgxpool.Pool) (*auth.Auth, error) {
	cidrs, err := e.cfg.ProxyPrefixes()
	if err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	cfg := auth.Config{
		Mode:            e.cfg.AuthMode,
		AllowedSubjects: e.cfg.AuthAllowedSubjects,
		AllowedEmails:   e.cfg.AllowedEmails(),
		ProxyHeader:     e.cfg.AuthProxyHeader,
		ProxyCIDRs:      cidrs,
		SessionIdle:     e.cfg.AuthSessionIdle,
		SessionMax:      e.cfg.AuthSessionMax,
	}
	if cfg.Mode == auth.ModeOIDC {
		if newOIDCProvider == nil {
			return nil, errors.New("AUTH_MODE=oidc: this app was generated without the oidc option (copier update --data oidc=true adds it); use proxy or none")
		}
		dctx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		if cfg.Provider, err = newOIDCProvider(dctx, e.cfg); err != nil {
			return nil, err
		}
	}
	return auth.New(e.log, cfg, writer)
}
