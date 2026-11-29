# Security

This app is built to hold a household's or a team's private data. Two rules shape this file:

- **Secure by default.** Nothing is open until someone decides it is: no auth mode, no database
  credential and no image has a default, and the chart does not render without them.
- **Demonstrable.** Every claim below names the automated check that fails when the claim stops
  being true. `make audit` runs them all. A claim without a check does not belong in the tables;
  `TestEveryClaimNamesACheckThatExists` enforces that for this file. What nothing checks is
  listed separately, so nobody mistakes it for a claim.

## Reporting

Report vulnerabilities privately through GitHub's **Security → Report a vulnerability** on this
repository, not in a public issue.

## Audit it yourself

```bash
make audit
```

Needs Go, Docker, Helm, kubeconform and Node with pnpm. It runs every `make ci` target plus
`make secrets` with `CI=true` (so a test that cannot reach Postgres or helm fails instead of
skipping) and prints one PASS or FAIL line per target. CI runs the same targets as steps of two
jobs: the chart's policy tests (`internal/audit`, `TestChart*`) as `make chart-policy` in the
job that has helm, and every other Go test in the job that has Postgres. To run one check:
`go test ./internal/audit -run TestChartPolicyOnEveryValuesFile -v`.

## Claims and their checks

A check is a test (file, then test names), a make target, or a linter in `.golangci.yml`
(written `lint:name`; `make lint` runs them).

### Who gets in

| Claim | Check |
|---|---|
| There is no default auth mode: `app serve` refuses to start without `AUTH_MODE` (oidc, proxy or none), and each mode refuses to start without its settings. The app stores no passwords and no accounts | `internal/config/config_test.go` `TestLoadDefaults` `TestRequireServe` `internal/auth/auth_test.go` `TestNewRefusesIncompleteModes` |
| OIDC: authorization code flow with PKCE (S256), `state` checked against a `__Host-` login cookie, and the ID token's signature, issuer, audience, expiry and nonce verified; an email counts only when the provider verified it; a login on neither allowlist gets no session. Tested against a fake provider in the test process | `internal/oidc/oidc_test.go` `TestLoginMakesASession` `TestLoginFailures` `TestEmailAllowlistAndState` |
| A session is server-side: the browser holds a random id in a `__Host-` cookie (`Secure; HttpOnly; SameSite=Lax; Path=/`), only its SHA-256 is stored, it ends after `AUTH_SESSION_IDLE` unused or `AUTH_SESSION_MAX` after login, sign-out deletes it, and removing someone from the allowlist ends their sessions at the next request | `internal/oidc/oidc_test.go` `TestLoginMakesASession` `internal/auth/auth_test.go` `TestSessionExpiry` `internal/config/config_test.go` `TestLoadValidatesSessionTimes` |
| The identity provider's errors name the stage only: never its address, the client secret, a code or a token | `internal/oidc/oidc_test.go` `TestErrorsCarryNoDetail` |
| Proxy mode believes the identity header only from a TCP peer in `AUTH_PROXY_CIDRS` (never `X-Forwarded-For`), no range wider than /16 (IPv4) or /48 (IPv6), and only for a name on the allowlist when one is set | `internal/auth/auth_test.go` `TestProxyHeaderOnlyFromTheProxy` `internal/config/config_test.go` `TestRequireServe` |
| `none` reads and never writes | `internal/auth/auth_test.go` `TestNoneReadsOnly` `internal/server/server_test.go` `TestNoneReadsAndNeverWrites` |
| Machine tokens: 256 random bits, shown once, stored only as a SHA-256, scoped read or write, revocable, with `last_used_at`; made and revoked only with the database owner's credentials (`app token`), never by the server's roles | `internal/auth/auth_test.go` `TestTokens` `internal/server/server_test.go` `TestTokensOnTheAPI` `internal/db/schema_test.go` `TestRoleGrantsAreExact` |
| A check the database cannot answer is a 503, never a silent "not signed in" | `internal/auth/auth_test.go` `TestSessionCheckUnavailable` |
| 401, 403 and 429 use the JSON error shape (`unauthorized`, `forbidden`, `scope_required`, `rate_limited`), a 429 with `Retry-After` | `internal/auth/auth_test.go` `TestTokens` `TestWriteRateLimit` `internal/server/server_test.go` `TestWritesAreRateLimited` |

### Reads, writes and the audit log

| Claim | Check |
|---|---|
| The contract decides who may call: every operation in `api/openapi.yaml` needs a caller (401) unless it is on a short list, and every operation but a GET needs a caller who may write (403), before any handler runs | `internal/server/server_test.go` `TestEveryWriteNeedsACallerWhoMayWrite` |
| The permission rule holds for every kind of caller and request, not only the ones a test names: no caller is a 401, a read is never refused, a write needs a caller who may write, and the write limit answers 429 | `internal/auth/auth_test.go` `TestCheckProperties` |
| `app serve` reads as database role `reader`, which cannot write, and changes data only through `internal/writes`, as role `writer`: the server type holds no database pool of its own | `internal/server/server_test.go` `TestServerReadsAsReaderAndWritesOnlyThroughWrites` `TestNotesFlow` |
| Every write records an `audit_log` row in the same transaction: who, what, which row, in ids and short codes, never what a person wrote; if the audit row cannot be written, the change is not made | `internal/writes/writes_test.go` `TestWritesAreAudited` `TestNoWriteWithoutItsAuditRow` `internal/server/server_test.go` `TestNotesFlow` |
| The audit log is append-only: no role but the owner can change or delete a row | `internal/db/schema_test.go` `TestRoleGrantsAreExact` |
| Writes are limited to 60 a minute per caller | `internal/auth/auth_test.go` `TestWriteRateLimit` `internal/server/server_test.go` `TestWritesAreRateLimited` |
| Every request is validated against the contract (types, lengths, formats, no unknown fields) before a handler runs; a body over 1 MiB is refused | `internal/server/server_test.go` `TestValidation` `TestBodyLimit` `internal/httpx/httpx_test.go` `TestMaxBody` |

### Data and the database

| Claim | Check |
|---|---|
| Three roles with least privilege, exactly: `backup` reads what a backup holds and changes nothing; `reader` reads the app's data and nothing of sessions, tokens or the audit log; `writer` changes the app's data, adds audit rows, keeps sessions and records a token's use, and can neither mint, widen nor revoke a token, nor change the schema | `internal/db/schema_test.go` `TestRoleGrantsAreExact` |
| Every table is named in `grants.sql`; no role but the owner and those three holds a privilege; nothing is granted to PUBLIC; no role touches the migration table or truncates | `internal/db/schema_test.go` `TestEveryTableIsInGrants` |
| The server never holds the owner's credentials: in every tested setup the Deployment gets no `DATABASE_URL` and no reference to the owner's Secret, and only the migrate Job (a Helm hook, bounded in retries and time) does | `internal/audit/chart_test.go` `TestChartServerHasNoOwnerCredential` `TestChartPolicyOnEveryValuesFile` `internal/config/config_test.go` `TestSecretsAreRequiredPerCommand` |
| SQL is parameterized: queries are generated by sqlc, and SQL built by formatting or concatenation is rejected | `lint:gosec` `make gen-check` |
| Every migration can be rolled back and applied again | `internal/db/schema_test.go` `TestMigrationsGoDownAndUpAgain` |

### In transit

| Claim | Check |
|---|---|
| A database connection to any host but exactly `localhost`, a loopback address or a Unix socket must be TLS that verifies the server's certificate (`sslmode=verify-full` or `verify-ca`); `require`, and a missing sslmode (libpq's `prefer`), are refused | `internal/config/config_test.go` `TestLoadRejectsUnverifiedRemoteDatabase` |
| In the chart every database connection sets `PGSSLMODE=verify-full` against the cluster's CA | `internal/audit/chart_test.go` `TestChartPolicyOnEveryValuesFile` `TestChartPolicyCatchesBreaks` |
| The identity provider is reached over https only (plain http only to this machine, for development), and so is the callback | `internal/config/config_test.go` `TestRequireServe` |
| Outbound connections are made only from allowlisted packages (`internal/oidc`), each with its reason in `.golangci.yml`; nothing else may make a request or open a socket | `lint:depguard` `lint:forbidigo` |
| Browsers are told to use https only (HSTS) | `internal/httpx/httpx_test.go` `TestSecurityHeaders` |

### At rest, and backups

| Claim | Check |
|---|---|
| A field can be encrypted before it is stored (`internal/fieldcrypt`: AES-256-GCM, the key from a Secret, never in the database): the stored bytes show nothing of the value, equal values do not look equal, and a value opens only with its key and in its own row and column; any changed byte is refused | `internal/fieldcrypt/fieldcrypt_test.go` `TestSealAndOpen` |
| The field key can be changed without losing a value: old keys still open, new values use the new key, and the values still to re-encrypt are reported | `internal/fieldcrypt/fieldcrypt_test.go` `TestKeyRotation` |
| A backup is one install's data, encrypted with that install's own key (AES-256-GCM): the file shows nothing of the data, not even table names, and a backup restored into a new database gives back every row of every table it holds, exactly | `internal/backup/backup_test.go` `TestBackupRestoresEverything` `make restore-test` |
| A file that is not this install's whole backup restores nothing: another key, a changed byte anywhere, a file cut short, two backups spliced. A restore is all or nothing, only into an empty database at the backup's schema version | `internal/backup/backup_test.go` `TestRestoreRefusesWhatItCannotTrust` `TestRestoreOnlyIntoAnEmptyDatabaseAtTheSameVersion` |
| A backup is kept only if it reads back, with its key, to its end, and holds the tables and rows that were copied; the file's parser never panics on, or accepts, contents that are not a whole backup | `cmd/app/backup_test.go` `TestBackupAndRestoreCommands` `internal/backup/fuzz_test.go` `TestVerifyCountsRows` `FuzzVerify` |
| Every table is a decision for the backup: held, or left out with a reason (sessions are left out) | `internal/backup/backup_test.go` `TestEveryTableIsBackedUpOrSkipped` |
| The backup job reads as its own role, which can change nothing and cannot read sessions; it leaves only whole files (mode 0600), keeps the newest `BACKUP_KEEP` and deletes no file it did not write | `internal/db/schema_test.go` `TestRoleGrantsAreExact` `cmd/app/backup_test.go` `TestBackupAndRestoreCommands` |
| The backup and field keys are 32 random bytes from the environment, required only by what uses them, never printed, and an error never repeats one | `internal/config/config_test.go` `TestKeys` `TestConfigNeverPrintsSecrets` `internal/fieldcrypt/fieldcrypt_test.go` `TestKeysMustBe32Bytes` |
| In the chart the backup job is off by default; turned on, it does not render without its role, its key (a Secret reference) and its volume, makes one attempt per run, never overlaps itself, and reaches only DNS and the database | `internal/audit/chart_test.go` `TestChartBackupJob` `TestChartPolicyOnEveryValuesFile` |

### A person's own data

| Claim | Check |
|---|---|
| Each person can take out everything they wrote (`GET /api/me/export`) and delete it (`DELETE /api/me/data`), and only theirs; a token made for a person acts for that person. The operator can do both for someone who cannot sign in (`app person`) | `internal/server/server_test.go` `TestExportAndDeleteMyData` `internal/writes/writes_test.go` `TestDeletePersonData` |
| Every table whose rows belong to a person (an `owner` column) is in the export and is emptied by the delete: a new one that is not fails a test | `internal/writes/writes_test.go` `TestEveryTableWithAnOwnerIsExportedAndDeleted` |
| A delete ends the person's sessions and records, for each deleted row, that it was deleted and by whom, never what it held | `internal/writes/writes_test.go` `TestDeletePersonData` |

### Privacy of logs

| Claim | Check |
|---|---|
| Logs, errors and audit rows hold counts, ids, dates, actions and status codes: never what a person wrote, a name, an address, an identifier or a credential, on success and on the failure paths the tests drive, in the writes, the token checks and the backup job | `internal/writes/writes_test.go` `TestWritesAreAudited` `TestNoWriteWithoutItsAuditRow` `TestDeletePersonData` `internal/auth/auth_test.go` `TestTokens` `internal/backup/backup_test.go` `TestBackupRestoresEverything` `TestRestoreRefusesWhatItCannotTrust` `cmd/app/backup_test.go` `TestBackupAndRestoreCommands` |
| The guard those tests use catches each kind of leak, in logs and in error strings | `internal/testutil/privacy/privacy_test.go` `TestGuardCatchesEveryKindOfLeak` `TestGuardChecksWhenTheTestEnds` |
| The access log holds the method, the path, the status, the size, the duration and the client address: no query string, header, cookie or body | `internal/httpx/httpx_test.go` `TestAccessLogHoldsNoQueryHeadersOrBody` |
| Nothing prints around the logger: `fmt.Print*`, `print`, `println` and the `log` package are forbidden outside `cmd/` | `lint:forbidigo` |
| A panic becomes a 500 with no internals, and a database error never repeats the connection URL | `internal/httpx/httpx_test.go` `TestRecover` `internal/db/schema_test.go` `TestOpenHidesTheURL` |

### Secrets

| Claim | Check |
|---|---|
| Secrets come from the environment only, and one package reads it | `lint:forbidigo` |
| No secret has a default, and any setting whose name looks like a credential must be marked secret | `internal/config/config_test.go` `TestSecretsHaveNoDefaultsAndAreTagged` |
| A `Config` never prints a secret: `%v`, `%+v`, `%#v`, slog and JSON all redact | `internal/config/config_test.go` `TestConfigNeverPrintsSecrets` |
| A command needs only the secrets it uses | `internal/config/config_test.go` `TestSecretsAreRequiredPerCommand` |
| In the chart, secrets reach pods only as Secret references, never as values, and the chart makes no Secret | `internal/audit/chart_test.go` `TestChartPolicyOnEveryValuesFile` `TestChartPolicyCatchesBreaks` |
| No commit on any branch contains a credential (gitleaks, findings redacted); `.env` is ignored by Git and `.env.example` holds only local development values | `make secrets` `internal/audit/repo_test.go` `TestEnvFiles` |

### The chart

| Claim | Check |
|---|---|
| With no decision made nothing is installed: the chart does not render without an image digest, an auth mode and the Secrets of the two database roles | `internal/audit/chart_test.go` `TestChartRefusesToRenderWithoutDecisions` |
| The chart refuses a sign-in proxy setup that is missing a part or unsafe: no header, no addresses, or no NetworkPolicy that admits only named pods | `internal/audit/chart_test.go` `TestChartRefusesUnsafeAuth` |
| The chart refuses an identity provider setup without a client, a Secret, anyone allowed in, or egress peers and ports | `internal/audit/chart_oidc_test.go` `TestChartRefusesUnsafeOIDC` |
| Every workload (Deployment, Job, CronJob), in every tested setup: non-root, read-only root filesystem, no privilege escalation, all capabilities dropped, seccomp RuntimeDefault, no service account token, no host namespaces or hostPath, CPU and memory requests and a memory limit | `internal/audit/chart_test.go` `TestChartPolicyOnEveryValuesFile` `TestChartPolicyCatchesBreaks` |
| Images are pulled by digest, never by tag | `internal/audit/chart_test.go` `TestChartPolicyOnEveryValuesFile` `TestChartRefusesToRenderWithoutDecisions` |
| Every workload is covered by a NetworkPolicy that restricts ingress and egress to named peers: no rule without peers, and never a whole address range | `internal/audit/chart_test.go` `TestChartPolicyOnEveryValuesFile` `TestChartPolicyCatchesBreaks` |
| In oidc mode the server's egress opens to the provider's peers on its ports, and nothing else is added | `internal/audit/chart_oidc_test.go` `TestChartOIDCEgressIsOnlyTheProvider` |
| The database's NetworkPolicy admits the server's and every job's pods, and no peer wider than that | `internal/audit/chart_test.go` `TestChartDatabasePolicyAdmitsEveryJob` |
| The chart renders only kinds on an allowlist, so nothing (an Ingress, a ClusterRole, a Secret) arrives unreviewed; the Service is ClusterIP | `internal/audit/chart_test.go` `TestChartPolicyCatchesBreaks` |
| The chart is valid against the Kubernetes and CRD schemas | `make chart` |

### The server and the browser

| Claim | Check |
|---|---|
| Only Host names in `HTTP_ALLOWED_HOSTS` (default loopback; the chart adds its Service's names and the route's) are answered, anything else is a 421; wildcards are refused. A page that rebinds its name to the server gets nothing | `internal/httpx/httpx_test.go` `TestAllowHosts` `internal/server/server_test.go` `TestHostAllowlist` `internal/config/config_test.go` `TestLoadRejectsWildcardHosts` |
| A cross-site request that would change something is refused (Go's `http.CrossOriginProtection`), sign-out included | `internal/server/server_test.go` `TestCrossOriginRefused` `internal/oidc/oidc_test.go` `TestLoginMakesASession` |
| Every response has a strict CSP (`default-src 'self'`, no inline script or style, Trusted Types, `frame-ancestors 'none'`), `nosniff`, `X-Frame-Options: DENY` and HSTS; API responses are `no-store`; no CORS header | `internal/httpx/httpx_test.go` `TestSecurityHeaders` `internal/server/server_test.go` `TestProbesAndHeaders` |
| The HTTP server sets every timeout and size limit; none is left at "no limit" | `internal/server/server_test.go` `TestServerLimitsAreSet` |
| `X-Forwarded-For` is believed, for rate limits only, from `TRUSTED_PROXIES` alone | `internal/httpx/httpx_test.go` `TestClientIPTrustsOnlyConfiguredProxies` |
| The binary starts no subprocesses and uses no `unsafe` or plugins | `lint:depguard` |

### Supply chain

| Claim | Check |
|---|---|
| The image is distroless static, runs as uid 65532, and its final stage only copies a static binary | `internal/audit/repo_test.go` `TestDockerfile` |
| Every base image, the development database image and the database cluster's image are pinned by digest | `internal/audit/repo_test.go` `TestDockerfile` `TestOtherImagesArePinned` |
| GitHub Actions are pinned by commit SHA; workflow tokens are read-only unless a job asks for a named write scope (only `ios.yml`'s screenshot job may write `contents` and `pull-requests`); no `pull_request_target` | `internal/audit/repo_test.go` `TestWorkflows` |
| No known vulnerability in code the binary reaches, or in any dependency including the build tools and the web app's lockfile | `make security` |
| Generated code and `go.mod` match their sources | `make gen-check` |
| CI runs the audit: every `make audit` target is a step of `.github/workflows/ci.yml` that runs for every push to main, with no path filter and no condition, and a failing step fails the run; the image is built on main only | `internal/audit/ci_test.go` `TestCIRunsEveryAuditTarget` |
| This table is honest: every row names a check that exists | `internal/audit/claims_test.go` `TestEveryClaimNamesACheckThatExists` |

## Not checked by a machine

These are true as far as we know, or are rules for the people and agents who work here, but
nothing fails when they stop being true. They are listed so that nobody mistakes them for claims.

- **Tests, fixtures and examples use synthetic data only.** Never a real name, address, account
  or record number, or amount, in the repository, a commit, a pull request, an alert or a request
  to an outside service. The privacy guard checks the paths tests drive; this rule covers the
  rest, and review enforces it.
- **One database per household** (or per person, for data as personal as health records). The
  app has no tenant column and makes no query across households: the database, with its own
  credentials and namespace, is the boundary. Setting installs up that way is the deploying
  repository's job.
- **Disk and Secret encryption are the operator's.** The database's volumes, the volume the
  backup job writes to, the cluster's own database backups and its Secrets (etcd) must be
  encrypted by whoever runs the cluster. Nothing here can check that. What this app adds on top
  is its own: fields sealed with `internal/fieldcrypt`, and backup files under the install's key.
- **Which fields are encrypted** is a decision per app. The example's notes are not: nothing
  here seals a field until the app has one that needs it (an account number, a diagnosis, a
  credential for another service).
- **The keys are kept.** A backup is unreadable without its key and a sealed field without
  its key: both are in Secrets, and a copy of each belongs somewhere outside the cluster. Nothing
  here can check that one exists.
- **Backups leave the cluster.** The job writes to a volume; copying the files somewhere else,
  and the database cluster's own continuous backups, are set up where the app is deployed.
- **Whoever operates the cluster can read everything**: the database, its Secrets, the pods'
  memory. That includes any person or agent with cluster-admin. Limit it with RBAC that keeps a
  person's or an agent's access out of other households' namespaces, with the cluster's audit
  log, and by giving agents the app's own tokens instead of cluster access.
- **Nothing is sent to a model provider.** This app has no model client. One that is added must
  be off by default and switched on per install by the people whose data it is; it gets its own
  package on the outbound allowlist (`.golangci.yml`), sends the least that answers the question,
  and never produces a figure that is stored or reported: numbers are computed in code.
- **That CI ran and passed before a merge.** `TestCIRunsEveryAuditTarget` checks what the
  workflow is set to run; nothing in this repository makes a merge wait for the result (that is
  branch protection, a repository setting). Two differences from `make audit`: CI's secret scan
  reads the commits of the change under test and of main before it, where `make audit` reads
  every branch; and a pull request that changes only prose (`README.md`, `AGENTS.md`, `docs/`)
  starts no run until the push to main that merges it, which runs everything.
- **Renovate's update cooldown, pnpm's minimum release age, CodeQL, and the image's provenance
  and SBOM** run outside this repository's tests.

## Known limits

- Rate limits and the proxy and session checks are per replica, in memory where they keep state.
  Behind several replicas the effective write limit multiplies.
- With `AUTH_MODE=none` anyone the NetworkPolicy admits (or who can port-forward) reads
  everything; it is for a closed install and must be chosen explicitly.
- In proxy mode the proxy's own login is outside this repository, and the proxy must strip the
  identity header from what clients send.
- A browser session is not bound to a device: a stolen session cookie works until it expires or
  the person signs out.
- Everyone who gets in sees every note. `owner` records who wrote one; it restricts nothing.
- Deleting a person's data deletes their rows and sessions. The audit log keeps the callers'
  names on the rows that say what they did, the deletion included, and older backups still hold
  the data until they age out (`BACKUP_KEEP`). The tokens made for a person are revoked by the
  operator (`app person delete` does it; the API's delete cannot).
- An export holds at most 10000 notes and says when it was cut (`truncated`).
- A backup is a logical copy for moving or recovering one install. It is taken in one snapshot,
  holds no sessions, and restores only at the schema version it was made at.
- The audit log names callers (a subject, an address, a token's name). That is its purpose. No
  API operation returns it and neither server role can read it: reading it takes the database
  owner's credentials.
- The log-privacy guard proves the absence of known sentinels on the paths a test drives. A new
  code path needs a test that drives it; the guard cannot find paths nobody exercised.
- The chart's NetworkPolicy for the database leaves egress to the Kubernetes API open (the
  database's instance manager needs it, and its address is the cluster's).
