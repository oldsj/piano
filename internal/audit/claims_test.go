package audit

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

var (
	// A check is written `path/file_test.go` `TestName` (one or more names), or `make target`,
	// or a linter setting `.golangci.yml` `name`.
	codeSpan  = regexp.MustCompile("`([^`]+)`")
	testName  = regexp.MustCompile(`^(Test|Fuzz)\w+$`)
	makeCheck = regexp.MustCompile(`^make ([a-z-]+)$`)
)

// SECURITY.md is the list of claims. Each row of its claims tables must name a check, and the
// check must exist: a test function in the named file, a make target, or a linter that is on.
// Rename or delete a test and this fails until the claim is fixed or removed.
func TestEveryClaimNamesACheckThatExists(t *testing.T) {
	doc := read(t, "SECURITY.md")
	start := strings.Index(doc, "## Claims and their checks")
	end := strings.Index(doc, "## Not checked by a machine")
	if start < 0 || end < start {
		t.Fatal("SECURITY.md has lost its claims section or its not-checked section")
	}
	if rows := checkRows(t, doc[start:end]); rows < 20 {
		t.Errorf("found %d claims in SECURITY.md: the table format changed and this test reads nothing", rows)
	}
}

// docs/verification.md says what is property-tested, fuzzed and checked at run time. Each row of
// its tables must name its test, and the test must exist, like a claim's.
func TestVerificationNamesChecksThatExist(t *testing.T) {
	doc := read(t, "docs/verification.md")
	start := strings.Index(doc, "## Property-tested")
	end := strings.Index(doc, "## Not covered")
	if start < 0 || end < start {
		t.Fatal("docs/verification.md has lost its sections")
	}
	if rows := checkRows(t, doc[start:end]); rows < 3 {
		t.Errorf("found %d rows in docs/verification.md: a property, a fuzz target and a run-time check at least", rows)
	}
}

// checkRows holds every table row in text to naming a check that exists, in its last column,
// and returns how many rows it read. A row is a line of cells that is neither a table's header
// (the line before the |---| line) nor that line.
func checkRows(t *testing.T, text string) int {
	t.Helper()
	makefile, lint := read(t, "Makefile"), read(t, ".golangci.yml")
	lines := strings.Split(text, "\n")
	rows := 0
	for i, line := range lines {
		cells := strings.Split(line, "|")
		if len(cells) < 4 || strings.Contains(cells[1], "---") {
			continue
		}
		if i+1 < len(lines) && strings.HasPrefix(strings.TrimSpace(lines[i+1]), "|--") {
			continue // a header
		}
		rows++
		claim, checks := strings.TrimSpace(cells[1]), cells[len(cells)-2]
		verified, file := 0, ""
		for _, span := range codeSpan.FindAllStringSubmatch(checks, -1) {
			s := span[1]
			switch {
			case makeCheck.MatchString(s):
				target := makeCheck.FindStringSubmatch(s)[1]
				if !regexp.MustCompile(`(?m)^` + regexp.QuoteMeta(target) + `:`).MatchString(makefile) {
					t.Errorf("%q: no make target %q", claim, target)
				}
				verified++
			case strings.HasSuffix(s, "_test.go"):
				if _, err := os.Stat(filepath.Join(root, s)); err != nil {
					t.Errorf("%q: test file %s does not exist", claim, s)
				}
				file = s
			case testName.MatchString(s):
				if file == "" {
					t.Errorf("%q: %s is named before any test file", claim, s)
					continue
				}
				if !regexp.MustCompile(`(?m)^func ` + s + `\((t \*testing\.T|f \*testing\.F)\)`).MatchString(read(t, file)) {
					t.Errorf("%q: %s has no func %s", claim, file, s)
				}
				verified++
			case strings.HasPrefix(s, "lint:"):
				linter := strings.TrimPrefix(s, "lint:")
				if !regexp.MustCompile(`(?m)^\s+- ` + regexp.QuoteMeta(linter) + `$`).MatchString(lint) {
					t.Errorf("%q: linter %s is not enabled in .golangci.yml", claim, linter)
				}
				verified++
			}
		}
		if verified == 0 {
			t.Errorf("%q names no check (a test, a make target or a linter)", claim)
		}
	}
	return rows
}
