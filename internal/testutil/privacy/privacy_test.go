package privacy

import (
	"errors"
	"fmt"
	"strings"
	"testing"
)

// fakeT records failures instead of failing, so the guard's own failures can be asserted.
type fakeT struct {
	failures []string
	cleanups []func()
}

func (f *fakeT) Helper()                   {}
func (f *fakeT) Errorf(s string, a ...any) { f.failures = append(f.failures, fmt.Sprintf(s, a...)) }
func (f *fakeT) Cleanup(fn func())         { f.cleanups = append(f.cleanups, fn) }

func TestGuardPassesCleanOutput(t *testing.T) {
	f := &fakeT{}
	g := NewGuard(f)
	g.Logger().Info("stored", "notes", 2, "rows", 14, "http_status", 200)
	g.Error(errors.New("import: row 3 of file 0: an amount is not a decimal"))
	g.Error(nil)
	g.Check()
	if len(f.failures) != 0 {
		t.Fatalf("clean output failed the guard: %v", f.failures)
	}
}

// The guard must bite: each kind of leak, in a log line or in an error, fails the test.
func TestGuardCatchesEveryKindOfLeak(t *testing.T) {
	leaks := map[string]string{
		"person":           Synthetic.People[0],
		"email":            Synthetic.Emails[1],
		"text":             Synthetic.Texts[1],
		"identifier":       Synthetic.Identifiers[1],
		"organisation":     Synthetic.Organisations[0],
		"amount as sent":   "8431.97",
		"amount in minor":  "843197",
		"provider message": Synthetic.Messages[0],
		"custom sentinel":  "demo-secret",
	}
	for name, value := range leaks {
		t.Run(name+" in a log line", func(t *testing.T) {
			f := &fakeT{}
			g := NewGuard(f)
			g.Forbid("demo-secret", "")
			g.Logger().Debug("stored", "detail", "x "+value+" y")
			g.Check()
			if len(f.failures) == 0 || !strings.Contains(f.failures[0], "log output") {
				t.Fatalf("failures = %v", f.failures)
			}
		})
		t.Run(name+" in an error", func(t *testing.T) {
			f := &fakeT{}
			g := NewGuard(f)
			g.Forbid("demo-secret")
			g.Error(fmt.Errorf("job: %w", errors.New("could not store "+value)))
			g.Check()
			if len(f.failures) == 0 || !strings.Contains(f.failures[0], "error string") {
				t.Fatalf("failures = %v", f.failures)
			}
		})
	}
}

func TestGuardChecksWhenTheTestEnds(t *testing.T) {
	f := &fakeT{}
	g := NewGuard(f)
	g.Logger().Info(Synthetic.Texts[1])
	if len(f.cleanups) != 1 {
		t.Fatalf("%d cleanups registered, want 1", len(f.cleanups))
	}
	f.cleanups[0]()
	if len(f.failures) != 1 {
		t.Fatalf("the cleanup did not check: %v", f.failures)
	}
}

func TestSentinelsAreDistinctive(t *testing.T) {
	// Short or numeric-looking sentinels would match counts, dates and uuids by accident.
	for _, s := range Synthetic.Sentinels() {
		if len(s) < 6 {
			t.Errorf("sentinel %q is too short to be a reliable signal", s)
		}
	}
}
