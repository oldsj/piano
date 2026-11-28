# Verification: what is checked, and how

How sure are we that the code does what it says? This page is the honest list: what is proved,
what is tested on generated inputs, what is checked while the app runs, and what nothing covers.
Keep it current: a row is added with its test, and `TestVerificationNamesChecksThatExist`
(`internal/audit`) fails for a row whose test does not exist.

The security claims have their own list, with a check for each: [SECURITY.md](../SECURITY.md).

## How much to test

A new app changes shape every week. Tests that exist only for coverage slow every change and prove
little, and a slow run stops being run. So:

- **A handful of tests to start**: the checks behind the security claims, one property test and
  one fuzz target as worked examples (below). Not a test per function.
- **Add a test where the logic is critical, or where a bug was found.** Critical logic (money,
  scheduling, permissions) gets a property. A parser of bytes that come from outside gets a fuzz
  target. A bug that reached a person gets a regression test.
- **CI has a budget**: a pull request's run in about five minutes, in two jobs. Property tests
  run rapid's default number of cases. Fuzz targets run on their saved inputs only; searching
  for new inputs is `make fuzz`, by hand or on a schedule, never in a pull request's run.
- **The browser tests come later**, when the app has users and a settled UI
  (`E2E=true`, see AGENTS.md).

## Proved

Nothing yet.

Planned: a `prove` option for the template, with [Gobra](https://github.com/viperproject/gobra),
a verifier for Go. The specification is written next to the code, in `//@` comments (what a
function requires, what it ensures, what a loop keeps true), and `make prove` checks, for every
input, that the code meets it. It will come with one worked example in a small package of pure
logic (`internal/core`), run from Gobra's container image, and a row here for each function that
is proved. It is being piloted in another project first and will be added from there once it
works; until then this section stays empty rather than promising more than is checked.

A proof covers the code it is written for and the properties it states, no others: what is proved
goes in this section, and everything else stays in the sections below.

## Property-tested

Statements that must hold for every input, checked on generated inputs
([rapid](https://pgregory.net/rapid); a failure is shrunk to the smallest input that still fails).

| What must hold | Test |
|---|---|
| The permission rule: nobody is refused a read they may make; anything but a GET or a HEAD needs a caller who may write; nobody is let in without being a caller; a writer is let through until the write limit and then told to wait | `internal/auth/auth_test.go` `TestCheckProperties` |
## Fuzzed

Parsers of bytes that come from outside, given arbitrary input: they must not panic, must refuse
what is malformed with a documented error, and must not accept what is not whole. `make test`
runs each target on its saved inputs (`testdata/fuzz/`); `make fuzz` searches for new ones.

| What is parsed | Target |
|---|---|
| A backup file's contents: its records and each table's rows in PostgreSQL's binary COPY format | `internal/backup/fuzz_test.go` `FuzzVerify` |
## Checked at run time

What a job states about its result just before it stores it (`internal/invariant`). When one does
not hold, nothing is stored, the job exits non-zero and the error names the invariant. This is
what catches the input nobody thought of, on the real data.

| What must hold | Where | Test |
|---|---|---|
| A backup is kept only if it reads back, with its key, to its authenticated end, and holds the tables and the number of rows that were copied | `cmd/app/backup.go` (`verifyBackup`), `internal/backup` (`Write`, `Verify`) | `cmd/app/backup_test.go` `TestBackupAndRestoreCommands` `internal/backup/fuzz_test.go` `TestVerifyCountsRows` |

A new job states its own before it stores anything: sums that must match, counts that must not
be negative, a total that must equal its parts (the package comment of `internal/invariant` shows
how).

## Not covered

Said plainly, so that nobody assumes otherwise:

- **Nothing is formally proved.** Every check above samples inputs; it shows no counterexample
  among those tried, not that there is none.
- **The handlers' logic beyond the security claims** has example tests for the notes feature
  only. A feature that replaces it brings its own.
- **The web app** has unit tests for what it shows to whom, and one Playwright flow that CI does
  not run until `E2E=true`.
- **Concurrency**: the Go tests run with the race detector, which finds races on the paths the
  tests take. Nothing checks orderings they do not take.
- **Restoring a backup at another schema version** is refused, not supported.
- **Behaviour under load, or with the database slow or gone mid-request**, beyond the timeouts
  and the one 503 the tests drive.
