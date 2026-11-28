package server

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"app/internal/api"
	"app/internal/auth"
	"app/internal/testdb"
	"app/internal/writes"
)

// These are integration tests: the real handler stack against a real, migrated PostgreSQL.

const proxyHeader = "X-Test-User"

// proxyMode is how most tests name their caller: a header, believed from the test's own address.
var proxyMode = auth.Config{Mode: auth.ModeProxy, ProxyHeader: proxyHeader, ProxyCIDRs: []netip.Prefix{netip.MustParsePrefix("127.0.0.1/32")}}

type client struct {
	t    *testing.T
	base string
	http *http.Client
	// pool is the owner's: for setting a test up and looking at what it left.
	pool *pgxpool.Pool
	// set changes every request before it is sent: who is calling.
	set func(*http.Request)
}

func newTestServer(t *testing.T, cfg auth.Config) *client {
	t.Helper()
	return newTestServerWith(t, cfg, Options{})
}

func newTestServerWith(t *testing.T, cfg auth.Config, opt Options) *client {
	t.Helper()
	opt.AllowedHosts = []string{"127.0.0.1"}
	// As in production: reads as role reader, writes and auth as role writer. A missing grant
	// fails the test.
	pool := testdb.Migrated(t, "reader", "writer")
	reader, writer := testdb.AsRole(t, pool, "reader"), testdb.AsRole(t, pool, "writer")
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	a, err := auth.New(log, cfg, writer)
	if err != nil {
		t.Fatal(err)
	}
	h, err := New(log, reader, writes.New(log, writer), a, opt).Handler()
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewTLSServer(h)
	t.Cleanup(ts.Close)
	return &client{t: t, base: ts.URL, http: ts.Client(), pool: pool}
}

// as is the same server called by the proxy's user name.
func (c *client) as(name string) *client {
	out := *c
	out.set = func(r *http.Request) { r.Header.Set(proxyHeader, name) }
	return &out
}

// withToken is the same server called with a new machine token of that scope.
func (c *client) withToken(name, scope, person string) *client {
	c.t.Helper()
	tok, hash := auth.NewToken()
	var who any
	if person != "" {
		who = person
	}
	if _, err := c.pool.Exec(c.t.Context(), `INSERT INTO api_tokens (name, token_hash, scope, person) VALUES ($1, $2, $3, $4)`, name, hash, scope, who); err != nil {
		c.t.Fatal(err)
	}
	out := *c
	out.set = func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+tok) }
	return &out
}

func (c *client) do(method, path string, body any) (int, map[string]any, http.Header) {
	c.t.Helper()
	var r io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		r = bytes.NewReader(b)
	}
	req, _ := http.NewRequestWithContext(c.t.Context(), method, c.base+path, r)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	req.Header.Set("Sec-Fetch-Site", "same-origin")
	if c.set != nil {
		c.set(req)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		c.t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out, resp.Header
}

func errCode(body map[string]any) string {
	e, _ := body["error"].(map[string]any)
	s, _ := e["code"].(string)
	return s
}

// The notes are the install's: one caller's note is listed and changed by another, and each note
// says who wrote it.
func TestNotesFlow(t *testing.T) {
	c := newTestServer(t, proxyMode)
	if code, body, _ := c.do("GET", "/api/notes", nil); code != 401 || errCode(body) != "unauthorized" {
		t.Fatalf("notes without a caller: %d %v", code, body)
	}
	if code, me, _ := c.do("GET", "/api/me", nil); code != 200 || me["signedIn"] != false || me["loginPath"] != nil {
		t.Fatalf("me without a caller (proxy mode has no login page): %d %v", code, me)
	}
	ada, bo := c.as("ada"), c.as("bo")
	if code, me, _ := ada.do("GET", "/api/me", nil); code != 200 || me["signedIn"] != true || me["name"] != "ada" || me["kind"] != "proxy" || me["write"] != true {
		t.Fatalf("me: %d %v", code, me)
	}

	code, note, _ := ada.do("POST", "/api/notes", map[string]string{"title": "first", "body": "hello"})
	if code != 201 || note["owner"] != "ada" {
		t.Fatalf("create: %d %v", code, note)
	}
	id := note["id"].(string)

	code, list, _ := bo.do("GET", "/api/notes", nil)
	if code != 200 || len(list["items"].([]any)) != 1 {
		t.Fatalf("another caller's list: %d %v", code, list)
	}
	if code, upd, _ := bo.do("PUT", "/api/notes/"+id, map[string]string{"title": "renamed", "body": ""}); code != 200 || upd["title"] != "renamed" || upd["owner"] != "ada" {
		t.Fatalf("another caller's update keeps the owner: %d %v", code, upd)
	}
	const missing = "00000000-0000-7000-8000-000000000000"
	if code, body, _ := ada.do("PUT", "/api/notes/"+missing, map[string]string{"title": "x", "body": ""}); code != 404 || errCode(body) != "not_found" {
		t.Errorf("update of a note that is not there: %d %v", code, body)
	}
	if code, _, _ := ada.do("DELETE", "/api/notes/"+id, nil); code != 204 {
		t.Errorf("delete: %d", code)
	}
	if code, _, _ := ada.do("DELETE", "/api/notes/"+id, nil); code != 404 {
		t.Errorf("second delete: %d", code)
	}
	// Each change left its audit row: who, what, which note; never the title or the body.
	rows, err := c.pool.Query(t.Context(), `SELECT caller || ' ' || auth_kind || ' ' || action || ' ' || target_id FROM audit_log ORDER BY at, id`)
	if err != nil {
		t.Fatal(err)
	}
	audit, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"ada proxy note.create " + id, "bo proxy note.update " + id, "ada proxy note.delete " + id}; strings.Join(audit, "\n") != strings.Join(want, "\n") {
		t.Errorf("audit log: %q, want %q", audit, want)
	}
	// Signing out is harmless without a session, and clears the cookie.
	if code, _, hdr := ada.do("POST", "/api/auth/logout", nil); code != 204 || !strings.Contains(hdr.Get("Set-Cookie"), auth.SessionCookie+"=;") {
		t.Errorf("logout: %d, Set-Cookie %q", code, hdr.Get("Set-Cookie"))
	}
}

// Mode none: anyone who can reach the server reads, and nobody writes.
func TestNoneReadsAndNeverWrites(t *testing.T) {
	c := newTestServer(t, auth.Config{Mode: auth.ModeNone})
	if code, me, _ := c.do("GET", "/api/me", nil); code != 200 || me["signedIn"] != true || me["kind"] != "none" || me["write"] != false {
		t.Fatalf("me: %d %v", code, me)
	}
	if code, _, _ := c.do("GET", "/api/notes", nil); code != 200 {
		t.Errorf("read: %d", code)
	}
	if code, body, _ := c.do("POST", "/api/notes", map[string]string{"title": "x", "body": ""}); code != 403 || errCode(body) != "forbidden" {
		t.Errorf("write: %d %v", code, body)
	}
}

// A machine token works in every mode: a read token reads and cannot write, a write token's
// note is its own, and a token made for a person writes that person's notes.
func TestTokensOnTheAPI(t *testing.T) {
	c := newTestServer(t, auth.Config{Mode: auth.ModeNone})
	read, write := c.withToken("script", "read", ""), c.withToken("mcp", "write", "")
	agent := c.withToken("agent", "write", "email:ada@example.com")
	if code, _, _ := read.do("GET", "/api/notes", nil); code != 200 {
		t.Errorf("read token GET: %d", code)
	}
	if code, body, _ := read.do("POST", "/api/notes", map[string]string{"title": "x", "body": ""}); code != 403 || errCode(body) != "scope_required" {
		t.Errorf("read token POST: %d %v", code, body)
	}
	if code, note, _ := write.do("POST", "/api/notes", map[string]string{"title": "x", "body": ""}); code != 201 || note["owner"] != "mcp" {
		t.Errorf("write token POST: %d %v", code, note)
	}
	if code, note, _ := agent.do("POST", "/api/notes", map[string]string{"title": "x", "body": ""}); code != 201 || note["owner"] != "email:ada@example.com" {
		t.Errorf("a person's token POST: %d %v", code, note)
	}
	bad := *c
	bad.set = func(r *http.Request) { r.Header.Set("Authorization", "Bearer app_not-a-real-token") }
	if code, body, _ := bad.do("GET", "/api/notes", nil); code != 401 || errCode(body) != "unauthorized" {
		t.Errorf("unknown token (even where anyone may read): %d %v", code, body)
	}
}

// The contract decides what needs a caller, and the server what a write is: every operation in
// api/openapi.yaml that is not a GET is refused to a caller who may only read (403) and to no
// caller (401), before its handler runs. An operation that needs no caller must be listed here.
func TestEveryWriteNeedsACallerWhoMayWrite(t *testing.T) {
	// Lower case: the embedded spec's operation ids are in the generator's spelling.
	open := map[string]bool{
		"getme":  true, // says whether anyone is signed in
		"logout": true, // ends the caller's own session; harmless without one
	}
	spec, err := api.GetSpec()
	if err != nil {
		t.Fatal(err)
	}
	readOnly := newTestServer(t, auth.Config{Mode: auth.ModeNone})
	nobody := newTestServer(t, proxyMode)
	writes := 0
	for path, item := range spec.Paths.Map() {
		for method, op := range item.Operations() {
			public := op.Security != nil && len(*op.Security) == 0
			if public != open[strings.ToLower(op.OperationID)] {
				t.Errorf("%s %s (%s): security is %v, but the test's list of operations open to anyone says %v",
					method, path, op.OperationID, map[bool]string{true: "none", false: "required"}[public], open[strings.ToLower(op.OperationID)])
			}
			if public {
				continue
			}
			url := "/api" + strings.NewReplacer("{noteId}", "00000000-0000-7000-8000-000000000000").Replace(path)
			if strings.Contains(url, "{") {
				t.Fatalf("%s: give this test a value for the path parameter", path)
			}
			if code, body, _ := nobody.do(method, url, nil); code != 401 || errCode(body) != "unauthorized" {
				t.Errorf("%s %s without a caller: %d %v, want 401", method, url, code, body)
			}
			if method == http.MethodGet || method == http.MethodHead {
				continue
			}
			writes++
			if code, body, _ := readOnly.do(method, url, map[string]string{"title": "x", "body": ""}); code != 403 || errCode(body) != "forbidden" {
				t.Errorf("%s %s by a caller who may only read: %d %v, want 403", method, url, code, body)
			}
		}
	}
	if writes < 3 {
		t.Errorf("found %d write operations in the contract: the walk is broken", writes)
	}
	var n int
	if err := readOnly.pool.QueryRow(t.Context(), `SELECT count(*) FROM notes`).Scan(&n); err != nil || n != 0 {
		t.Errorf("%d notes were written by a caller who may only read (%v)", n, err)
	}
}

func TestValidation(t *testing.T) {
	c := newTestServer(t, proxyMode).as("ada")
	for name, body := range map[string]any{
		"no title":      map[string]string{"body": "x"},
		"empty title":   map[string]string{"title": "", "body": "x"},
		"long title":    map[string]string{"title": strings.Repeat("x", 201), "body": ""},
		"unknown field": map[string]any{"title": "x", "body": "", "owner": "someone-else"},
		"wrong type":    map[string]any{"title": 7, "body": ""},
	} {
		if code, out, _ := c.do("POST", "/api/notes", body); code != 400 || errCode(out) != "invalid_request" {
			t.Errorf("%s: %d %v", name, code, out)
		}
	}
	if code, body, _ := c.do("PUT", "/api/notes/not-a-uuid", map[string]string{"title": "x", "body": ""}); code != 400 {
		t.Errorf("a note id that is not a UUID: %d %v", code, body)
	}
	if code, body, _ := c.do("GET", "/api/nope", nil); code != 404 || errCode(body) != "not_found" {
		t.Errorf("unknown endpoint: %d %v", code, body)
	}
	// Without the oidc mode there is no login page: the paths answer in the error shape.
	if code, body, _ := c.do("GET", "/auth/login", nil); code != 404 || errCode(body) != "not_found" {
		t.Errorf("/auth/login in proxy mode: %d %v", code, body)
	}
}

func TestWritesAreRateLimited(t *testing.T) {
	c := newTestServer(t, proxyMode).as("ada")
	for i := range auth.WritesPerMinute {
		if code, body, _ := c.do("DELETE", "/api/notes/00000000-0000-7000-8000-000000000000", nil); code != 404 {
			t.Fatalf("write %d: %d %v", i, code, body)
		}
	}
	code, body, hdr := c.do("DELETE", "/api/notes/00000000-0000-7000-8000-000000000000", nil)
	if code != 429 || errCode(body) != "rate_limited" || hdr.Get("Retry-After") == "" {
		t.Fatalf("the write past the limit: %d %v, Retry-After %q", code, body, hdr.Get("Retry-After"))
	}
	if code, _, _ := c.do("GET", "/api/notes", nil); code != 200 {
		t.Errorf("a read while over the write limit: %d", code)
	}
}

func TestCrossOriginRefused(t *testing.T) {
	c := newTestServer(t, proxyMode)
	for _, path := range []string{"/api/notes", "/api/auth/logout"} {
		req, _ := http.NewRequestWithContext(t.Context(), "POST", c.base+path, strings.NewReader(`{"title":"x","body":""}`))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Sec-Fetch-Site", "cross-site")
		req.Header.Set(proxyHeader, "ada")
		resp, err := c.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != 403 {
			t.Errorf("cross-site POST %s: %d", path, resp.StatusCode)
		}
	}
}

// Only the host names the server was told about are answered; the probes, which the kubelet calls
// by pod address, always are.
func TestHostAllowlist(t *testing.T) {
	c := newTestServer(t, auth.Config{Mode: auth.ModeNone})
	get := func(path, host string) int {
		req, _ := http.NewRequestWithContext(t.Context(), "GET", c.base+path, nil)
		req.Host = host
		resp, err := c.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		return resp.StatusCode
	}
	if code := get("/api/notes", "evil.example"); code != http.StatusMisdirectedRequest {
		t.Errorf("another Host on the API: %d, want 421", code)
	}
	if code := get("/", "evil.example"); code != http.StatusMisdirectedRequest {
		t.Errorf("another Host on the app: %d, want 421", code)
	}
	if code := get("/api/notes", "127.0.0.1:1"); code != 200 {
		t.Errorf("the allowed Host: %d", code)
	}
	if code := get("/healthz", "10.42.0.7:8080"); code != 204 {
		t.Errorf("a probe by pod address: %d", code)
	}
}

func TestProbesAndHeaders(t *testing.T) {
	c := newTestServer(t, proxyMode)
	for _, p := range []string{"/healthz", "/readyz"} {
		resp, err := c.http.Get(c.base + p)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != 204 {
			t.Errorf("%s: %d", p, resp.StatusCode)
		}
	}
	_, _, hdr := c.do("GET", "/api/me", nil)
	if hdr.Get("Content-Security-Policy") == "" || hdr.Get("Cache-Control") != "no-store" {
		t.Errorf("API headers: CSP=%q Cache-Control=%q", hdr.Get("Content-Security-Policy"), hdr.Get("Cache-Control"))
	}
	if hdr.Get("Access-Control-Allow-Origin") != "" {
		t.Errorf("a CORS header is set: %q", hdr.Get("Access-Control-Allow-Origin"))
	}
}

func TestBodyLimit(t *testing.T) {
	c := newTestServer(t, proxyMode).as("ada")
	big := map[string]string{"title": "x", "body": strings.Repeat("x", MaxBodyBytes)}
	if code, _, _ := c.do("POST", "/api/notes", big); code != 413 {
		t.Fatalf("oversized body: %d", code)
	}
}

// The server type holds no database pool and no transaction: only reads as role reader (a
// *dbq.Queries) and the writes package. So a handler has no way to change a row except through
// internal/writes, which audits it.
func TestServerReadsAsReaderAndWritesOnlyThroughWrites(t *testing.T) {
	typ := reflect.TypeOf(Server{})
	var readers, stores int
	for i := range typ.NumField() {
		f := typ.Field(i)
		switch f.Type.String() {
		case "*dbq.Queries":
			readers++
			if f.Name != "read" {
				t.Errorf("field %s is a *dbq.Queries: the server has one, named read, on role reader's pool", f.Name)
			}
		case "*writes.Store":
			stores++
		default:
			if strings.Contains(f.Type.String(), "pgx") {
				t.Errorf("field %s is a %s: the server holds no pool, connection or transaction", f.Name, f.Type)
			}
		}
	}
	if readers != 1 || stores != 1 {
		t.Errorf("the server has %d *dbq.Queries and %d *writes.Store, want one of each", readers, stores)
	}

	// And role reader cannot write, whatever a handler tries: the same handlers on a server whose
	// writes go through reader's pool change nothing.
	pool := testdb.Migrated(t, "reader", "writer")
	reader := testdb.AsRole(t, pool, "reader")
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	a, err := auth.New(log, proxyMode, testdb.AsRole(t, pool, "writer"))
	if err != nil {
		t.Fatal(err)
	}
	h, err := New(log, reader, writes.New(log, reader), a, Options{AllowedHosts: []string{"127.0.0.1"}}).Handler()
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewTLSServer(h)
	t.Cleanup(ts.Close)
	c := (&client{t: t, base: ts.URL, http: ts.Client(), pool: pool}).as("ada")
	if code, body, _ := c.do("POST", "/api/notes", map[string]string{"title": "x", "body": ""}); code != 500 || errCode(body) != "internal" {
		t.Errorf("a write as role reader: %d %v, want a 500 with nothing of the cause", code, body)
	}
	var n int
	if err := pool.QueryRow(t.Context(), `SELECT (SELECT count(*) FROM notes) + (SELECT count(*) FROM audit_log)`).Scan(&n); err != nil || n != 0 {
		t.Errorf("%d rows were written as role reader (%v)", n, err)
	}
}

// The HTTP server sets every timeout and size limit: a zero would mean "wait for ever" or "take
// anything".
func TestServerLimitsAreSet(t *testing.T) {
	srv := newHTTPServer(t.Context(), slog.New(slog.NewTextHandler(io.Discard, nil)), ":0", http.NotFoundHandler())
	for name, d := range map[string]time.Duration{
		"ReadHeaderTimeout": srv.ReadHeaderTimeout, "ReadTimeout": srv.ReadTimeout,
		"WriteTimeout": srv.WriteTimeout, "IdleTimeout": srv.IdleTimeout,
	} {
		if d <= 0 || d > 2*time.Minute {
			t.Errorf("%s is %v", name, d)
		}
	}
	if srv.MaxHeaderBytes <= 0 || srv.MaxHeaderBytes > 1<<20 {
		t.Errorf("MaxHeaderBytes is %d", srv.MaxHeaderBytes)
	}
	if MaxBodyBytes <= 0 || MaxBodyBytes > 16<<20 {
		t.Errorf("MaxBodyBytes is %d", MaxBodyBytes)
	}
}

// Each person can take out and delete what they wrote, and only that: an export holds the
// caller's own notes (a token made for a person, that person's), and a delete removes them and
// nobody else's.
func TestExportAndDeleteMyData(t *testing.T) {
	c := newTestServer(t, proxyMode)
	ada, bo := c.as("ada"), c.as("bo")
	agent := c.withToken("assistant", "write", "ada")
	for _, who := range []*client{ada, agent, bo} {
		if code, body, _ := who.do("POST", "/api/notes", map[string]string{"title": "mine", "body": "text"}); code != 201 {
			t.Fatalf("create: %d %v", code, body)
		}
	}
	code, export, _ := ada.do("GET", "/api/me/export", nil)
	if code != 200 || export["person"] != "ada" || export["truncated"] != false || len(export["notes"].([]any)) != 2 {
		t.Fatalf("ada's export: %d %v", code, export)
	}
	for _, n := range export["notes"].([]any) {
		if n.(map[string]any)["owner"] != "ada" {
			t.Errorf("ada's export holds a note of %v", n.(map[string]any)["owner"])
		}
	}
	if code, export, _ := agent.do("GET", "/api/me/export", nil); code != 200 || export["person"] != "ada" || len(export["notes"].([]any)) != 2 {
		t.Errorf("her agent's export: %d %v", code, export)
	}
	if code, body, _ := c.do("GET", "/api/me/export", nil); code != 401 {
		t.Errorf("an export for nobody: %d %v", code, body)
	}
	if code, body, _ := c.withToken("reports", "read", "ada").do("DELETE", "/api/me/data", nil); code != 403 || errCode(body) != "scope_required" {
		t.Errorf("a read token deletes: %d %v", code, body)
	}
	if code, deleted, _ := ada.do("DELETE", "/api/me/data", nil); code != 200 || deleted["notes"] != float64(2) {
		t.Fatalf("ada's delete: %d %v", code, deleted)
	}
	if code, export, _ := ada.do("GET", "/api/me/export", nil); code != 200 || len(export["notes"].([]any)) != 0 {
		t.Errorf("ada's export after her delete: %d %v", code, export)
	}
	if code, list, _ := bo.do("GET", "/api/notes", nil); code != 200 || len(list["items"].([]any)) != 1 {
		t.Errorf("after ada's delete, the notes left: %d %v", code, list)
	}
}

// /mcp is served only when it is turned on, and turning it on in an app generated without the
// mcp option is refused at start instead of serving nothing.
func TestMCPIsOffUnlessTurnedOnAndBuiltIn(t *testing.T) {
	off := newTestServer(t, proxyMode).withToken("agent", "write", "")
	if code, _, _ := off.do("POST", "/mcp", map[string]any{"jsonrpc": "2.0", "id": 1, "method": "tools/list"}); code == 200 {
		t.Errorf("POST /mcp with MCP off: %d", code)
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	a, err := auth.New(log, auth.Config{Mode: auth.ModeNone}, nil)
	if err != nil {
		t.Fatal(err)
	}
	pool := testdb.New(t)
	_, err = New(log, pool, writes.New(log, pool), a, Options{MCP: true}).Handler()
	if (mountMCP == nil) != (err != nil) {
		t.Errorf("MCP on, the option built in = %v: Handler says %v", mountMCP != nil, err)
	}
}
