package invariant_test

import (
	"errors"
	"strings"
	"testing"

	"app/internal/invariant"
)

func TestCheck(t *testing.T) {
	var inv invariant.Check
	if inv.Err() != nil || inv.Checked() != 0 {
		t.Fatal("a check with nothing stated is violated")
	}
	inv.That(true, "the parts sum to the whole", "parts", 3)
	if inv.Err() != nil || inv.Checked() != 1 {
		t.Fatalf("an invariant that holds: %v", inv.Err())
	}
	inv.That(false, "no balance is negative", "accounts", 2, "first", "0198c0de")
	inv.That(false, "every row has an owner")
	err := inv.Err()
	if !errors.Is(err, invariant.ErrViolated) {
		t.Fatalf("Err = %v", err)
	}
	for _, want := range []string{"no balance is negative accounts=2 first=0198c0de", "every row has an owner"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("the error %q lacks %q", err, want)
		}
	}
	if strings.Contains(err.Error(), "the parts sum") {
		t.Errorf("the error names an invariant that held: %v", err)
	}
}
