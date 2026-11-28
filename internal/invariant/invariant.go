// Package invariant is the run-time half of verification: a job states what must be true of a
// result just before it stores it, and stops, loudly, when it is not. Tests show the code right
// on the inputs someone thought of; an invariant catches the input nobody did, on the real data,
// before a wrong result is kept.
//
//	var inv invariant.Check
//	inv.That(sum == total, "the parts sum to the whole", "parts", len(parts))
//	inv.That(balance >= 0, "no balance is negative", "accounts", n)
//	if err := inv.Err(); err != nil {
//		return err // nothing was stored; the job exits non-zero and the error says which
//	}
//
// An invariant is named by a sentence that must hold. Its details are counts and ids, never the
// data: the error is logged.
package invariant

import (
	"errors"
	"fmt"
	"strings"
)

// ErrViolated is what every error from Check.Err wraps.
var ErrViolated = errors.New("invariant violated")

// Check collects the invariants that did not hold. The zero value is ready to use.
type Check struct {
	checked    int
	violations []string
}

// That records the invariant named by statement. ok is whether it holds. details are key and
// value pairs (counts, ids) that say where it failed; they are in the error, so never data.
func (c *Check) That(ok bool, statement string, details ...any) {
	c.checked++
	if ok {
		return
	}
	var b strings.Builder
	b.WriteString(statement)
	for i := 0; i+1 < len(details); i += 2 {
		fmt.Fprintf(&b, " %v=%v", details[i], details[i+1])
	}
	c.violations = append(c.violations, b.String())
}

// Checked is how many invariants were stated: a job can log it, and a test can tell that the
// checks ran.
func (c *Check) Checked() int { return c.checked }

// Err is nil when every invariant held, and otherwise one error that names each that did not.
func (c *Check) Err() error {
	if len(c.violations) == 0 {
		return nil
	}
	return fmt.Errorf("%w: %s", ErrViolated, strings.Join(c.violations, "; "))
}
