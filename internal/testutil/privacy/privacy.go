// Package privacy is the test guard behind the logging rule: logs and error strings carry counts,
// ids, dates and status codes, and nothing a person wrote or that describes them.
//
// A test of anything that handles people's data uses it the same way: build synthetic data from
// the sentinels in Synthetic (plus any of its own), run the code with the guard's logger, hand it
// every error that came back, and let the guard fail the test if a sentinel shows up:
//
//	g := privacy.NewGuard(t)
//	g.Forbid(token, recordID)                   // anything else that must stay out
//	_, err := job.Run(ctx, g.Logger(), ...)     // against data built from privacy.Synthetic
//	g.Error(err)                                // error strings are checked too
//	// g.Check runs when the test ends; call it earlier to see failures sooner.
//
// It proves the absence of these values on the paths a test drives: a new code path needs a test
// that drives it.
package privacy

import (
	"bytes"
	"log/slog"
	"strings"
	"sync"
)

// Data is a set of synthetic values that must never be seen in a log line or an error.
type Data struct {
	// People and Emails: who the data is about, or who is calling.
	People []string
	Emails []string
	// Organisations: a bank, a clinic, a school, an employer.
	Organisations []string
	// Identifiers: account, policy, record or membership numbers.
	Identifiers []string
	// Texts: what a person wrote or what describes them: a title, a body, a description.
	Texts []string
	// Amounts as a provider sends them. The guard also forbids their minor-unit digits.
	Amounts []string
	// Messages are free text an outside service might return in an error.
	Messages []string
}

// Synthetic is invented: no real person, organisation, number or amount. The values are unusual
// on purpose, so that a match in a log line is a leak and not a coincidence with a count or a date.
var Synthetic = Data{
	People:        []string{"Zephyrine Marrowgate", "Odalys Quillfeather"},
	Emails:        []string{"zephyrine@quillfeather.example", "odalys@marrowgate.example"},
	Organisations: []string{"Quillfeather Sentinel Bank", "Vellichor Lantern Clinic"},
	Identifiers:   []string{"48213377", "99170454", "QF-7719-0412"},
	Texts:         []string{"Obsidian lantern appointment", "Marrowgate grocer, the long list", "VELLICHOR PAYROLL DEP XQZ"},
	Amounts:       []string{"-8431.97", "7719.03", "-6602.41"},
	Messages:      []string{"Quillfeather needs you to sign in again", "record ending 3377 could not be refreshed"},
}

// Sentinels is every string of d that must not appear, including each amount without its sign
// and as minor-unit digits ("-8431.97" also forbids "8431.97" and "843197").
func (d Data) Sentinels() []string {
	var out []string
	for _, group := range [][]string{d.People, d.Emails, d.Organisations, d.Identifiers, d.Texts, d.Messages} {
		out = append(out, group...)
	}
	for _, a := range d.Amounts {
		bare := strings.TrimLeft(a, "+-")
		out = append(out, bare, strings.ReplaceAll(bare, ".", ""))
	}
	return out
}

// TB is the part of testing.TB the guard needs (and what its own test fakes).
type TB interface {
	Helper()
	Errorf(format string, args ...any)
	Cleanup(func())
}

// Guard collects what the code under test logs and the errors it returns, and checks them for sentinels.
type Guard struct {
	t         TB
	mu        sync.Mutex
	buf       bytes.Buffer
	errs      []string
	forbidden []string
	logger    *slog.Logger
}

// NewGuard forbids every sentinel of Synthetic and checks when the test ends.
func NewGuard(t TB) *Guard {
	g := &Guard{t: t, forbidden: Synthetic.Sentinels()}
	// Debug level: a leak in a line production would not print is still a leak waiting.
	g.logger = slog.New(slog.NewJSONHandler(&lockedWriter{g: g}, &slog.HandlerOptions{Level: slog.LevelDebug}))
	t.Cleanup(g.Check)
	return g
}

type lockedWriter struct{ g *Guard }

func (w *lockedWriter) Write(p []byte) (int, error) {
	w.g.mu.Lock()
	defer w.g.mu.Unlock()
	return w.g.buf.Write(p)
}

// Logger is the logger to give the code under test.
func (g *Guard) Logger() *slog.Logger { return g.logger }

// Forbid adds strings that must not appear: other synthetic values, ids from outside, credentials.
// Empty strings are ignored.
func (g *Guard) Forbid(s ...string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, v := range s {
		if v != "" {
			g.forbidden = append(g.forbidden, v)
		}
	}
}

// Error records an error the code returned (nil is ignored): its text is checked like a log line,
// because the caller logs it.
func (g *Guard) Error(err error) {
	if err == nil {
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	g.errs = append(g.errs, err.Error())
}

// Logs is what was logged so far.
func (g *Guard) Logs() string {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.buf.String()
}

// Check fails the test for every forbidden string found in the logs or the errors. It never
// prints the surrounding line: a failure message must not leak either.
func (g *Guard) Check() {
	g.t.Helper()
	g.mu.Lock()
	logs, errs, forbidden := g.buf.String(), strings.Join(g.errs, "\n"), append([]string(nil), g.forbidden...)
	g.mu.Unlock()
	for _, s := range forbidden {
		if strings.Contains(logs, s) {
			g.t.Errorf("privacy: the log output contains the sentinel %q", s)
		}
		if strings.Contains(errs, s) {
			g.t.Errorf("privacy: an error string contains the sentinel %q", s)
		}
	}
}
