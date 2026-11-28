package audit

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
	"testing"

	"go.yaml.in/yaml/v4"
)

// workflow is the part of a workflow file that ciGaps reads.
type workflow struct {
	On struct {
		Push *struct {
			Branches    []string `yaml:"branches"`
			Paths       []string `yaml:"paths"`
			PathsIgnore []string `yaml:"paths-ignore"`
		} `yaml:"push"`
	} `yaml:"on"`
	Jobs map[string]struct {
		If    string `yaml:"if"`
		Steps []struct {
			Uses string `yaml:"uses"`
			Run  string `yaml:"run"`
			If   string `yaml:"if"`
		} `yaml:"steps"`
	} `yaml:"jobs"`
}

// ciSteps is what CI runs for each `make audit` target, when it is not one step that is exactly
// `make <target>`: here, a target that is two others, run in two jobs.
var ciSteps = map[string][]string{
	"test": {"make test-go", "make test-web"},
}

// ciGaps lists what would keep CI from running the audit on every commit on main: a target of
// `make audit` with no step, a step that some runs skip or that runs something else, a path
// filter on main, or a failure that would not fail the run. The image is built by its own job,
// on main only: its build needs a builder that pull requests must not reach.
func ciGaps(makefile, ci string) []string {
	var gaps []string
	m := regexp.MustCompile(`(?m)^AUDIT_TARGETS := (.+)$`).FindStringSubmatch(makefile)
	if m == nil {
		return []string{"the Makefile has no AUDIT_TARGETS line"}
	}
	var wf workflow
	if err := yaml.Unmarshal([]byte(ci), &wf); err != nil {
		return []string{"ci.yml does not parse: " + err.Error()}
	}
	switch p := wf.On.Push; {
	case p == nil:
		gaps = append(gaps, "ci.yml does not run on push")
	case !slices.Equal(p.Branches, []string{"main"}):
		gaps = append(gaps, fmt.Sprintf("ci.yml runs on pushes to %v, want [main]", p.Branches))
	case len(p.Paths) > 0 || len(p.PathsIgnore) > 0:
		gaps = append(gaps, "ci.yml has a path filter on push, so some commits on main would get no run")
	}
	if strings.Contains(ci, "continue-on-error") {
		gaps = append(gaps, "ci.yml lets a step fail without failing the run (continue-on-error)")
	}

	for _, target := range strings.Fields(m[1]) {
		if target == "image" {
			built := false
			for _, job := range wf.Jobs {
				for _, step := range job.Steps {
					if strings.HasPrefix(step.Uses, "docker/build-push-action@") {
						built = true
						if !strings.Contains(job.If, "refs/heads/main") {
							gaps = append(gaps, "ci.yml builds the image for more than pushes to main")
						}
					}
				}
			}
			if !built {
				gaps = append(gaps, "ci.yml does not build the image")
			}
			continue
		}
		commands, ok := ciSteps[target]
		if !ok {
			commands = []string{"make " + target}
		}
		for _, command := range commands {
			// The whole command, plus make variables: `make lint || true`, or a second command on
			// the line, is not the check.
			line := regexp.MustCompile(`^` + regexp.QuoteMeta(command) + `( [A-Z0-9_]+=\S*)*$`)
			found := false
			for name, job := range wf.Jobs {
				for _, step := range job.Steps {
					if !line.MatchString(strings.TrimSpace(step.Run)) {
						continue
					}
					found = true
					// A step may say "run even when an earlier step failed", and nothing else.
					if job.If != "" || (step.If != "" && step.If != "${{ !cancelled() }}") {
						gaps = append(gaps, fmt.Sprintf("ci.yml: `%s` (job %s) runs only under a condition", command, name))
					}
				}
			}
			if !found {
				gaps = append(gaps, "ci.yml has no step that is exactly `"+command+"` (for make "+target+")")
			}
		}
	}
	return gaps
}

// CI runs the audit: every target of `make audit` is a step of ci.yml, on every push to main,
// with no condition, and a failing step fails the run. Add a target to AUDIT_TARGETS and this
// fails until CI runs it too.
func TestCIRunsEveryAuditTarget(t *testing.T) {
	makefile, ci := read(t, "Makefile"), read(t, ".github/workflows/ci.yml")
	for _, gap := range ciGaps(makefile, ci) {
		t.Error(gap)
	}

	// The check itself: each way of dropping a check is caught.
	for _, b := range []struct {
		name          string
		file          *string
		old, new      string
		wantMentioned string
	}{
		{"a target without a step", &ci, "run: make lint\n", "run: echo skipped\n", "make lint"},
		{"a failure swallowed in the shell", &ci, "run: make security\n", "run: make security || true\n", "make security"},
		{"a step only some events run", &ci, "- if: ${{ !cancelled() }}\n        run: make chart-policy\n", "- if: github.event_name == 'push'\n        run: make chart-policy\n", "make chart-policy"},
		{"a job only some events run", &ci, "  test:\n", "  test:\n    if: github.event_name == 'push'\n", "make test-go"},
		{"half of a target that is two steps", &ci, "run: make test-web\n", "run: true\n", "make test-web"},
		{"a path filter on main", &ci, "    branches: [main]\n", "    branches: [main]\n    paths-ignore: [docs/**]\n", "path filter"},
		{"continue-on-error", &ci, "run: make gen-check\n", "run: make gen-check\n        continue-on-error: true\n", "continue-on-error"},
		{"a new audit target", &makefile, "chart-policy image\n", "chart-policy image fuzz\n", "make fuzz"},
		{"no image build", &ci, "docker/build-push-action@", "docker/some-other-action@", "does not build the image"},
		{"the image built for pull requests too", &ci, "github.ref == 'refs/heads/main'", "true", "more than pushes to main"},
	} {
		t.Run(b.name, func(t *testing.T) {
			files := map[*string]string{&makefile: makefile, &ci: ci}
			if !strings.Contains(*b.file, b.old) {
				t.Fatalf("the file no longer contains %q: this case breaks nothing", b.old)
			}
			files[b.file] = strings.Replace(*b.file, b.old, b.new, 1)
			gaps := ciGaps(files[&makefile], files[&ci])
			if !slices.ContainsFunc(gaps, func(g string) bool { return strings.Contains(g, b.wantMentioned) }) {
				t.Errorf("not caught: got %q, want a gap that mentions %q", gaps, b.wantMentioned)
			}
		})
	}
}
