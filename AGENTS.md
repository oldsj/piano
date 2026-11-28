# AGENTS.md

One Go binary serves a JSON API under `/api` and the embedded React app, for one household or
team per install. It is built to hold private data. `CLAUDE.md` only imports this file; edit this
one.

Where to look for more: `README.md` (what the app is, running and deploying it), `SECURITY.md`
(every security claim and the check behind it), `web/design/README.md` (the UI kit), `docs/verification.md` (what is proved, property-tested,
fuzzed and checked at run time, and what is not).

## Layout

```text
api/openapi.yaml        The wire contract. Go server types and the TS client are generated from it.
cmd/app/                main: `app serve` (default), `app migrate`, `app token`, `app person`,
                        `app backup`, `app restore`
internal/config/        The only package that reads the environment (lint-enforced)
internal/db/            Pool, goose migrations (migrations/*.sql), sqlc queries (queries/*.sql),
                        grants.sql (what each database role may do)
internal/db/dbq/        sqlc output. Generated: never edit.
internal/api/           oapi-codegen output (strict server interface + models). Generated: never edit.
internal/server/        Handlers (implement api.StrictServerInterface) and routing. Reads only.
internal/writes/        Every change to the data, each with its audit_log row
internal/backup/        `app backup` and `app restore`: one install's data in one encrypted file
internal/fieldcrypt/    Encrypting single fields before they are stored (AES-256-GCM)
internal/auth/          Who is calling (AUTH_MODE oidc, proxy or none; machine tokens), may they write
internal/oidc/          The OIDC relying party: the only code that talks to the identity provider
internal/httpx/         Middleware: security headers, host allowlist, client IP, body limit, logs, recover
internal/invariant/     What a job states about a result before it stores it; violated, it stops
internal/audit/         Tests of the repository itself: the chart's policy, the Dockerfile, the
                        workflows, and that every claim in SECURITY.md names a real check
internal/testdb/        A fresh migrated Postgres database per integration test, and pools per role
internal/testutil/privacy/  The test guard: no person's data in a log line or an error
internal/optdeps/       Keeps go.mod the same whichever template options are on (its doc.go)
web/                    React + Vite app; web/src/api/schema.gen.ts is generated
web/design/             The design system (@app/design): tokens, base components, previews
web/*.go                Go package that embeds web/dist (build tag embedweb) and serves it
charts/<app>/           Helm chart, published to oci://ghcr.io/<owner>/charts
tools/go.mod            Pinned Go tools (oapi-codegen, sqlc, golangci-lint, govulncheck, gitleaks, air); `make`
                        builds them into .tools/
```

## Rules

- **Contract first.** Change `api/openapi.yaml`, then `make gen`. Never edit `*.gen.go`,
  `internal/db/dbq/` or `web/src/api/schema.gen.ts`. An operation needs a caller unless it says
  `security: []`, and anything but a GET needs a caller who may write; that is checked for every
  operation before a handler runs, so handlers never check again.
- **Reads and writes stay apart.** A handler reads through `s.read`, which is database role
  `reader` and cannot change anything. A change is a function in `internal/writes`, which runs
  as role `writer` and records its `audit_log` row in the same transaction. The server has no
  other way to the database; don't give it one.
- **SQL only in `internal/db/queries/*.sql`**, through sqlc. Never build SQL from strings. A
  schema change is a new goose migration with a working Down; never edit one that has been
  merged. A new table also goes into `internal/db/grants.sql` and the lists in
  `internal/db/schema_test.go`, or no role can use it and the tests fail.
- **Security claims are checked.** `SECURITY.md` lists each claim with the test, make target or
  linter that enforces it, and `make audit` runs them all. A change that adds or alters a claim
  adds or alters its check in the same pull request; a claim nothing can check goes under "Not
  checked by a machine" or is not made. A new `make audit` target gets a step in
  `.github/workflows/ci.yml`. Never relax a check, a lint rule, a limit or a timeout to get a
  change through.
- **Config is env only**, read in `internal/config`. A secret is a field tagged `secret:"true"`
  with no default, required only by the commands that use it. New variables also go into
  `.env.example` and the chart.
- **Errors** are `{"error": {"code", "message"}}`: `code` is stable snake_case, `message` is safe
  to show. Return typed responses from handlers; return a Go `error` only for unexpected failures
  (logged, and the client gets a generic 500).
- **The web app calls the API only through `web/src/api/client.ts`**, builds its screens from
  `@app/design` (never a hex colour, a Tailwind palette class or `dark:`; something new goes into
  `web/design` first, with a preview), and has no inline `<script>`, `<style>` or `style=`: the
  CSP forbids them.
## Data protection

The app may hold a household's finances, health or family records. These hold for every change.

- **Synthetic data only** in tests, fixtures, examples and screenshots: never a real name,
  address, account or record number, or amount. Build test data from `privacy.Synthetic`.
- **Nothing personal leaves through a side door.** Logs, errors, audit rows, commits, pull
  requests, alerts and requests to outside services carry counts, ids, dates, actions and status
  codes: never what a person wrote, a name, an address or an identifier. Anything new that
  handles people's data gets a test with the privacy guard (`privacy.NewGuard(t)`: its logger to
  the code, every returned error to `g.Error`), on the failure paths too.
- **Secrets are never printed or logged.** `Config` redacts them; errors that could carry a URL
  or a credential are replaced by ones that name the stage only.
- **TLS everywhere.** The database connection verifies the server's certificate (the app refuses
  anything less to a host that is not this machine). A new outbound client gets its own package
  and a line in the allowlist in `.golangci.yml`, with the reason and what it sends, and speaks
  https only.
- **One database per household** (or per person, for data as personal as health records). There
  is no tenant column and no query across households: the database is the boundary. Inside it
  everyone who gets in sees the same data; a row's `owner` says who wrote it and is never an
  access control.
- **The most sensitive fields are encrypted before they are stored**, with `internal/fieldcrypt`
  (its package comment shows how): a `bytea` column, sealed for its own table, column and row,
  with the key from a Secret. Use it for what must stay unreadable to someone holding the
  database or a copy of it: an account number, a diagnosis, a credential for another service.
  Disk and Secret encryption are the cluster operator's job and are assumed, not replaced.
- **Backups are encrypted with the install's own key**, and a restore is tested
  (`make restore-test`). A new table goes into `internal/backup` (held, or skipped with a reason)
  and into role `backup`'s grants.
- **People own what they wrote.** A table whose rows belong to a person has an `owner` column,
  is in their export (`GET /api/me/export`, `app person export`) and is emptied by their delete
  (`writes.DeletePersonData`). A test fails for a table with an owner column that is in neither.
- **No model provider by default.** There is no model client here. One that is added is off
  until the people whose data it is switch it on for their install, sends the least that answers
  the question, and never produces a number that is stored or reported: figures are computed in
  code.
- **Whoever runs the cluster can read everything** (the database, its Secrets), and so can any
  agent given cluster-admin. Work through the app's API with a machine token; don't ask for, or
  use, cluster access to look at an install's data.

## Add an endpoint, end to end

Example: let people pin a note.

1. **Contract.** In `api/openapi.yaml` add the path and operation (`operationId: pinNote`),
   request and response schemas with limits (`maxLength`, `minimum`, `additionalProperties:
   false`), and `$ref` the shared error responses. Leave `security` at the default unless the
   operation is open to anyone; then set `security: []` and add it to the list in
   `TestEveryWriteNeedsACallerWhoMayWrite`.
2. **Schema.** `internal/db/migrations/00004_pinned.sql`:
   `-- +goose Up` / `ALTER TABLE notes ADD COLUMN pinned boolean NOT NULL DEFAULT false;` /
   `-- +goose Down` / `ALTER TABLE notes DROP COLUMN pinned;`
3. **Query.** In `internal/db/queries/notes.sql`:
   `-- name: SetNotePinned :one` / `UPDATE notes SET pinned = $2 WHERE id = $1 RETURNING *;`
4. **Generate.** `make gen`. The build now fails until `*Server` implements `PinNote`, and the
   TS types know the new operation.
5. **Write.** Add `PinNote` to `internal/writes`: a call to `s.write` that runs the query and
   returns `audit{action: "note.pin", target: id}`, mapping `pgx.ErrNoRows` to `ErrNotFound`. A
   read needs no such function: the handler calls `s.read`.
6. **Handler.** Add `PinNote` in `internal/server/notes.go`: call `s.writes.PinNote(ctx,
   caller(ctx), ...)`, map `writes.ErrNotFound` to the typed 404, return the typed 200. Request
   validation (types, lengths, formats) already happened against the spec.
7. **Test.** `internal/writes/writes_test.go`: the change and its audit row, as role `writer`,
   with the privacy guard. `internal/server/server_test.go`: happy path and the 404. The 401 and
   403 are already covered for every operation.
8. **UI.** Call `$api.useMutation('post', '/notes/{noteId}/pin', { onSuccess: invalidate })`
   from `web/src/routes/notes.tsx`, with a `Button` from `@app/design`, shown only when the caller
   may write. Add a Vitest test for non-trivial UI logic.
9. **Check.** `make lint test`. Before a pull request, `make ci`.

## Add a job, end to end

A job is a command that runs on a schedule: `app <job>`, as its own database role, in its own
CronJob. `backup` is the worked example (`cmd/app/backup.go`, `internal/backup`,
`charts/<app>/templates/backup.yaml`).

1. **Package.** `internal/<job>/` with `func Run(ctx, log, pool, ...) (Stats, error)`. It takes
   what it needs as arguments: no globals, no environment reads. It logs counts, and its errors
   name the stage, never a row's content.
2. **Role.** A block for a role named after the job in `internal/db/grants.sql`, with exactly
   what the job reads and writes, and the role in `roles` and the expectations in
   `internal/db/schema_test.go`.
3. **Command.** One entry in `commands` in `cmd/app/main.go` (`database: true`: its
   `DATABASE_URL` is the job's role's) and a small function that builds the arguments from
   config. Settings go into `internal/config`, each required only by this command.
4. **Test.** With `testdb.Migrated(t, "<role>")` and `testdb.AsRole`, so a missing grant fails:
   the happy path, a rerun (a job must be safe to run twice), and each failure. Give it the
   privacy guard's logger, hand every returned error to `g.Error`, and build the data from
   `privacy.Synthetic`. Then add the test's name to the privacy row in `SECURITY.md`.
5. **Chart.** A template that includes `app.jobNetworkPolicy` and `app.jobPod` from
   `templates/_job.tpl`, off by default; the job's name in `app.jobs` there (the database's
   NetworkPolicy admits exactly those); its role under `database.roles`, in `pg_hba` and the
   managed roles in `templates/postgres.yaml`; values, schema, a `ci/` values file with it on;
   a `version` bump. The chart policy holds every CronJob to its rules without being told.
6. **Check.** `make lint test chart chart-policy`; before a pull request, `make ci`.

## Test depth

Few tests, where they count; `docs/verification.md` is the list of what is checked and how. A
slow or crowded test suite stops being run, so the suite and CI have a budget.

- **Add a test where the logic is critical or a bug was found, not for coverage.** A new app
  starts with a handful: the checks behind the security claims, one property test and one fuzz
  target as worked examples. Not a test per function.
- **Critical logic (money, scheduling, permissions) gets a property**, on generated inputs with
  rapid (`TestCheckProperties` in `internal/auth` is the example). **A parser of bytes from
  outside gets a fuzz target** (`FuzzVerify` in `internal/backup`). **A job checks its invariants
  before it stores** a result, with `internal/invariant`, and fails loudly when one does not hold
  (`verifyBackup` in `cmd/app/backup.go`). Each gets a row in `docs/verification.md`.
- **CI runs in about five minutes, in two jobs** (`checks` and `test`). Property tests run
  rapid's default number of cases; fuzz targets run on their saved inputs only (`make fuzz`
  searches for new ones, by hand, never in CI). Before adding a slow test or a CI step, look at
  what the run takes and keep it inside the budget.
- **Browser tests come when the app has users and a settled UI**: set the repository variable
  `E2E=true` so the browser job (the design system's checks and the Playwright e2e) runs and
  gates the image, and `make ci E2E=true` locally. Until then tests that pin the UI mostly break
  on intended changes.
- Integration tests run against real Postgres as the real database roles. Each gets its own
  database, copied from one migrated template (`internal/testdb`), so they stay fast as
  migrations grow.

Never cut the checks behind the security claims to save time; they are cheap and guard data.

## Commands

```bash
make setup     # pnpm install + Playwright browser
make dev       # Postgres, migrate, Go API with hot reload (:8080) + Vite (http://localhost:5173)
make gen       # regenerate from api/openapi.yaml and internal/db/
make fmt       # format Go, eslint --fix
make lint      # golangci-lint (incl. gosec), tsc, eslint, redocly
make design    # design system: build previews, check tokens, @dsCard markers, axe (light + dark)
make test      # go test -race against Postgres in Docker, vitest
make fuzz      # search every fuzz target for new failing inputs (FUZZTIME=30s each); by hand, not in CI
make e2e       # build the real binary and run Playwright against it (in CI only with E2E=true)
make security  # govulncheck, pnpm audit, osv-scanner
make secrets   # gitleaks over every commit
make chart     # helm lint, kubeconform -strict, chart version-bump check
make chart-policy  # render the chart and check its security policy
make restore-test  # back up a database, restore it into a new one, compare every row
make audit     # every check behind SECURITY.md, one PASS/FAIL line each
make ci        # all of the above but secrets (e2e only with E2E=true), plus the multi-arch image build
```

Integration tests need `TEST_DATABASE_URL`; `make test` sets it to the Compose Postgres. Without
it they skip locally and fail in CI. They run as the real database roles (`testdb.AsRole`), so a
missing grant fails a test.

## Deploying

The chart in `charts/<app>/` is the deploy artifact. Any change under it needs a `version` bump
in `Chart.yaml` (`make chart` checks), and a new kind of resource a line in `allowedKinds` in
`internal/audit/chart_test.go` with the rules it must meet. A release sets `appVersion` to the
image tag (the commit SHA) and `image.digest` in the values file of the repository that deploys
the app. Don't deploy from this repository, and keep one cluster's values (namespaces, addresses,
Secret names) out of it.

## Template

The project was generated with Copier; `.copier-answers.yml` records the template version and
the options chosen. Pull template changes with `copier update`, never by copying files from the
template by hand, and never edit `.copier-answers.yml`. An option is turned on or off the same
way (`copier update --data stats=true`); the README lists them.
