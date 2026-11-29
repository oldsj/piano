# piano

A piano learning app for iPad that listens to an acoustic keyboard through the microphone and
guides beginners through songs: no price, no ads, no in-app purchases. Audio is processed on the
device and never uploaded. Working name; the plan is in [docs/plan.md](docs/plan.md).

- `ios/`: the iPad app (SwiftUI) and `PitchKit`, the on-device pitch detection.
- The rest: the Go + React backend (profiles, progress, song library, parent song editor), from
  [template-webapp](https://github.com/oldsj/template-webapp).

Source-available under the [Business Source License 1.1](LICENSE), not OSI open source:
self-hosting is allowed, offering it to others as a hosted service is not. Each version becomes
Apache-2.0 four years after it is published.

## Backend

A Go + React app for the people and agents you let in: notes behind an OpenAPI contract, on
Postgres, shipped as one binary in one multi-arch image and a Helm chart. Who gets in is decided
outside the app (an OIDC provider, a sign-in proxy, or a machine token); the app holds no
passwords. The notes feature is the example to replace.

## Stack

| | |
|-|-|
| API | Go 1.27, `net/http` ServeMux, `log/slog`, OpenAPI 3.1 contract with [oapi-codegen](https://github.com/oapi-codegen/oapi-codegen) strict server and request validation |
| Data | PostgreSQL 18, pgx v5, [sqlc](https://sqlc.dev), [goose](https://github.com/pressly/goose) migrations (embedded; `app migrate` applies them as the owner). The server reads as role `reader` and writes as role `writer`, each change with its `audit_log` row |
| Web | React 19, TypeScript 6 (strict), Vite 8, TanStack Query and Router, Tailwind 4, [openapi-fetch](https://openapi-ts.dev) client generated from the same contract, pnpm |
| Tests | Go unit + integration tests against real Postgres (`-race`), Vitest, and one Playwright e2e of the whole flow against the production binary, off in CI until the app has users (`E2E=true`; see AGENTS.md, Test depth) |
| Ship | One static binary embedding the SPA; distroless image for amd64 and arm64 (`ghcr.io/oldsj/piano`); Helm chart on `oci://ghcr.io/<owner>/charts` |
| Updates | [Renovate](https://docs.renovatebot.com) with `renovate.json`; template changes with `copier update` |

```text
browser ──HTTPS──> Gateway API gateway ──> app pod (one Go binary, :8080)
                                              ├── /healthz /readyz
                                              ├── /api/*  security headers → host allowlist → CSRF check
                                              │           → body limit → who is calling → OpenAPI validation
                                              │           (and may they write?) → strict handlers
                                              │             reads:  sqlc as role reader ─┐
                                              │             writes: internal/writes as   ├─TLS─> CNPG Postgres
                                              │                     role writer + audit ─┘
                                              ├── /auth/* the login redirects (oidc mode)
                                              └── /*      embedded SPA (hashed assets immutable, index no-cache)
```

The look lives in its own package, [`web/design`](web/design/README.md): colour tokens (light and
dark) as CSS variables and a Tailwind 4 theme, base components (Button, Input, Textarea, Panel,
Notice) with a preview page each, and `make design`, which checks them (tokens only, axe in both
themes).

[SECURITY.md](SECURITY.md) lists every security claim with the test, make target or linter that
fails when it stops being true; `make audit` runs them all. How to work in the code, the rules
for the data it holds, and adding an endpoint end to end are in [AGENTS.md](AGENTS.md).
[docs/verification.md](docs/verification.md) says what is proved (nothing yet), property-tested,
fuzzed and checked at run time, and what is not covered.

## Develop

Needs Go, Node 26 with pnpm, Docker, and for `make chart` Helm and kubeconform.

```bash
make setup   # once
make dev     # Postgres in Docker, migrate, Go API with hot reload on :8080, Vite on http://localhost:5173
make ci      # everything CI runs
make audit   # every check behind SECURITY.md, one PASS/FAIL line each
```

`make dev` copies `.env.example` to `.env`: the local database, and development's stand-in for a
sign-in proxy, so you are signed in as `dev` at http://localhost:5173 with nothing else to run.

## Who gets in

`AUTH_MODE` has no default; the server does not start without it.

| Mode | Who is calling | May write |
|-|-|-|
| `oidc` | A person who logged in at your OIDC provider and is on `AUTH_ALLOWED_SUBJECTS` or `AUTH_ALLOWED_EMAILS` (a verified address). The app keeps a server-side session; the browser holds a random id in a `__Host-` cookie | yes |
| `proxy` | Whoever the sign-in proxy in front of the app names in `AUTH_PROXY_HEADER`, believed only from `AUTH_PROXY_CIDRS` | yes |
| `none` | Anyone who can reach the server | no |

In every mode a script or an agent sends a machine token, made by the database owner:

```bash
app token create --name reports --scope read                          # printed once; stored as a hash
app token create --name assistant --scope write --person email:ada@example.com
app token list
app token revoke --name reports
```

`--person` makes it that person's agent: what it writes is theirs.
 The notes are shared: everyone
who gets in sees every note (one install, one database, one household or team), and each note says
who wrote it. Anything that changes data needs a caller who may write.

## Options

The optional parts of the template, as chosen when this project was generated
(`.copier-answers.yml`). Turn one on or off with `uvx copier update --data <option>=true` (or
`false`), then review the diff like any other template update.

| Option | Here | What it adds |
|-|-|-|
| `mcp` | off | The MCP server for agents at `/mcp`: machine tokens only, each tool one call to the app's own API |
| `oidc` | on | `AUTH_MODE=oidc`: the app is an OpenID Connect relying party (authorization code flow with PKCE, the ID token verified) and keeps its own sessions |
| `stats` | off | `internal/stats`: figures computed in code over [gonum](https://www.gonum.org), seeded random streams, property and fuzz tests |
| `ios` | off | `ios/`: an iPhone app, a SwiftUI shell that opens the web app, with a simulator build in CI and a TestFlight release workflow |

`go.mod` is the same whichever options are on: `internal/optdeps` keeps the modules an option
uses in it, so changing an option never conflicts there.

## The data it holds

The app is built to hold a household's or a team's private data; [SECURITY.md](SECURITY.md) has
the claims and their checks, [AGENTS.md](AGENTS.md) the rules. In short:

- **One install, one database, one household.** Another household is another install.
- **People own what they wrote.** `GET /api/me/export` is everything the caller wrote, and
  `DELETE /api/me/data` deletes it. For someone who cannot sign in, the operator runs
  `app person export --name <owner>` or `app person delete --name <owner>`.
- **Backups are encrypted with the install's own key.** `app backup` (a CronJob in the chart,
  off until you give it a key, a database role and a volume) writes one encrypted file per run;
  `app restore --from <file>` reads one into a newly migrated, empty database. `make restore-test`
  proves the round trip. Keep a copy of the key outside the cluster.
- **A sensitive field can be encrypted before it is stored**, with `internal/fieldcrypt` and a
  key from a Secret (`DATA_KEY`). The example's notes are not.
- **The cluster's disks and Secrets must be encrypted by whoever runs it**, and that operator
  can read everything; see SECURITY.md, "Not checked by a machine".

## Template updates

This project was made with [Copier](https://copier.readthedocs.io) from a template;
`.copier-answers.yml` records the template version and the answers. To take in later template
changes:

```bash
uvx copier update      # or: pipx run copier update
```

Copier merges the template's changes into yours; resolve conflicts like a merge, review, commit.
Don't edit `.copier-answers.yml` by hand.

## CI

`.github/workflows/ci.yml` runs `make` targets, so `make ci` reproduces it, in few jobs: `checks`
(generated code, lint, web unit tests, the vulnerability and secret scans, the chart and its
policy) and `test` (`go test -race` on Postgres) side by side, `design`, and on main the image.
A pull request that changes only prose starts no run. Jobs run on GitHub-hosted runners unless
the repository variables `RUNNER`, `RUNNER_PODS` and `BUILD_RUNNER` name self-hosted runner scale
sets (see the workflow's header). Self-hosted runners are for private repositories only: a public
repository must stay on GitHub-hosted runners, so a fork's pull request never runs on your
machines.
## Release

After CI on `main` pushes the image `ghcr.io/<owner>/piano:<commit>` and the publish
workflow pushes the chart version in `charts/piano/Chart.yaml`, make both packages
public (Package settings → visibility) if the cluster pulls them without credentials. Bump the
chart version for every change under `charts/` (`make chart` checks).

## Deploy

The chart in `charts/piano` holds the Deployment, the migrate Job, the backup CronJob (off by default), Service,
NetworkPolicies, PodDisruptionBudget, a CloudNativePG Cluster, and optionally the route (a cert-manager
Certificate, a Gateway API ListenerSet on an existing Gateway, an HTTPRoute). The cluster needs
the [CloudNativePG](https://cloudnative-pg.io) operator, and for the route Gateway API (with
ListenerSet) and [cert-manager](https://cert-manager.io).

The app runs as two pods on different nodes (`replicaCount: 2`, a hostname topology spread and a
PodDisruptionBudget), so a node reboot doesn't take it down. Set `replicaCount: 1` for an app that
must run once. The database stays at one instance unless you raise `database.cnpg.instances`.

Install from the published chart with a values file of your own (`ci/example.yaml` is one):

```yaml
fullnameOverride: piano
image:
  digest: sha256:...          # the multi-arch image for Chart.appVersion
config:
  trustedProxies: 10.244.0.0/16   # your gateway pods' network
auth:
  mode: oidc
  oidc:
    clientID: piano
    existingSecret: piano-oidc   # oidc-issuer-url, oidc-redirect-url, oidc-client-secret, allowed-emails
    allowedEmailsKey: allowed-emails
    to: [{ ipBlock: { cidr: 203.0.113.10/32 } }]   # your provider
database:
  cnpg:
    storage: { size: 10Gi, storageClass: standard }
  roles:                      # kubernetes.io/basic-auth Secrets you make: username reader / writer
    reader: { roleSecret: piano-db-reader }
    writer: { roleSecret: piano-db-writer }
route:
  enabled: true
  hostname: piano.example.com
  gateway: { name: gateway, namespace: gateway }
```

```bash
helm install piano oci://ghcr.io/<owner>/charts/piano \
  --version <chart version> --namespace piano --create-namespace -f values.yaml
```

or point a GitOps tool (Argo CD, Flux) at the same chart and values. The chart never makes or
holds a secret value: you create the Secrets next to the values (by hand or with a secrets
operator). CNPG makes the database owner's credentials, which only the migrate Job gets; the
server works as two lesser roles, whose passwords you choose:

```bash
for role in reader writer; do
  kubectl -n piano create secret generic piano-db-$role --type kubernetes.io/basic-auth \
    --from-literal=username=$role --from-literal=password="$(openssl rand -hex 24)"
done
```

Other app secrets go in one Secret named by `secrets.existingSecret` and listed in `secrets.env`.
One install holds one household's or team's data: for another, install the chart again in its own
namespace, with its own database. The cluster's volumes and Secrets must be encrypted at rest by
whoever runs it. Point DNS for the hostname at
the gateway, and back up the database (CNPG backups or a scheduled `pg_dump`).

## Choices

Deliberate choices:

- **Go module at the repository root**, not `server/`, so `go:embed` can reach `web/dist` and
  the build is one binary. The SPA is embedded only with `-tags embedweb`; plain `go build` and
  `go test` work without a web build. The module path is `app`: the app is deployed, not
  imported, so its path never needs to match the repository.
- **Tools in `tools/go.mod`**, so sqlc's and golangci-lint's dependencies stay out of the app's
  module graph and govulncheck's view, and Renovate still updates them. `make` builds them once
  into `.tools/` (`cd tools && go install tool`) and again only when `tools/go.sum` changes; CI
  caches that directory, which is what keeps a run short. Run generators through `make gen`, so
  they are the pinned ones.
- **No CORS**: the SPA and API share an origin, and Go's `CrossOriginProtection` covers CSRF.
  The server answers only the host names it was given (`HTTP_ALLOWED_HOSTS`; the chart adds the
  Service's and the route's), which stops DNS rebinding where there is no login.
- **No accounts in the app.** A small private app should not store passwords: an identity
  provider or a sign-in proxy already knows who people are, and a machine token names an agent.
- **Docker Compose for Postgres locally**, service containers in CI: the same `make` targets,
  and CI needs no Docker daemon. Locally the database owner stands in for the server's two roles;
  the tests and the chart use the real ones.
- **The server never migrates and never holds the owner's credentials.** `app migrate` is its
  own step (a Job before each upgrade), so a bug in a handler cannot change the schema or mint a
  token.
- **Helm chart**, rather than kustomize: the cluster consumes a versioned artifact.
- **pnpm `minimumReleaseAge`** (7 days) so a hand-added dependency waits as long as Renovate's
  updates should.
- **TypeScript 6**, not 7: typescript-eslint and openapi-typescript don't support 7 yet.
- Postgres 18 for `uuidv7()` keys.

Not included, to stay lean: OpenTelemetry tracing and Prometheus metrics, email, i18n, a
component library, preview environments, a dependency dashboard.
