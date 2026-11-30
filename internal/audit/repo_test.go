package audit

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

const root = "../.."

// chartDir is the one chart under charts/. Its name is the project's, which this code cannot
// know: it is found.
func chartDir(t *testing.T) string {
	t.Helper()
	charts, err := filepath.Glob(filepath.Join(root, "charts", "*", "Chart.yaml"))
	if err != nil || len(charts) != 1 {
		t.Fatalf("found %d charts under charts/ (%v), want exactly one", len(charts), err)
	}
	return filepath.Dir(charts[0])
}

func read(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(root, rel))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

var fromLine = regexp.MustCompile(`(?m)^FROM\s+(?:--platform=\S+\s+)?(\S+)`)

// The image: every base pinned by digest, a distroless static final stage, a non-root user.
func TestDockerfile(t *testing.T) {
	df := read(t, "Dockerfile")
	froms := fromLine.FindAllStringSubmatch(df, -1)
	if len(froms) < 2 {
		t.Fatalf("found %d FROM lines, want a build stage and a final stage", len(froms))
	}
	for _, f := range froms {
		if !regexp.MustCompile(`@sha256:[a-f0-9]{64}$`).MatchString(f[1]) {
			t.Errorf("base image %s is not pinned by digest", f[1])
		}
	}
	final := froms[len(froms)-1][1]
	if !strings.HasPrefix(final, "gcr.io/distroless/static") || !strings.Contains(final, ":nonroot@") {
		t.Errorf("the final stage is %s, want distroless static, nonroot", final)
	}
	tail := df[strings.LastIndex(df, "FROM "):]
	if !regexp.MustCompile(`(?m)^USER 65532:65532$`).MatchString(tail) {
		t.Error("the final stage does not set USER 65532:65532")
	}
	if regexp.MustCompile(`(?m)^(ADD|RUN)\b`).MatchString(tail) {
		t.Error("the final stage runs or adds something: it should only copy the binary")
	}
	if !strings.Contains(df, "CGO_ENABLED=0") {
		t.Error("the binary is not built static (CGO_ENABLED=0)")
	}
}

var (
	usesLine  = regexp.MustCompile(`(?m)^\s*-?\s*uses:\s*(\S+)`)
	pinnedSHA = regexp.MustCompile(`@[a-f0-9]{40}$`)
)

// writeScopes are the scopes a job may ask `write` for in any workflow. extraWriteScopes are
// the ones a single workflow may ask for on top: ios-screenshots.yml pushes the images to
// the ci-screenshots branch (contents) and posts them in a pull request comment (pull-requests).
// Every workflow's default token stays `contents: read`.
var (
	writeScopes      = []string{"packages", "security-events", "id-token", "attestations"}
	extraWriteScopes = map[string][]string{"ios-screenshots.yml": {"contents", "pull-requests"}}
)

// Workflows: third-party actions pinned by commit, and a read-only token unless a job says more.
func TestWorkflows(t *testing.T) {
	files, err := filepath.Glob(filepath.Join(root, ".github/workflows/*.yml"))
	if err != nil || len(files) == 0 {
		t.Fatalf("no workflows found: %v", err)
	}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		wf, base := string(b), filepath.Base(f)
		for _, u := range usesLine.FindAllStringSubmatch(wf, -1) {
			if !strings.HasPrefix(u[1], "./") && !pinnedSHA.MatchString(u[1]) {
				t.Errorf("%s: action %s is not pinned by commit SHA", base, u[1])
			}
		}
		if !regexp.MustCompile(`(?m)^permissions:\n  contents: read\n(\S|\n)`).MatchString(wf) {
			t.Errorf("%s: the workflow's default token is not `permissions: contents: read` alone", base)
		}
		if strings.Contains(wf, "pull_request_target") {
			t.Errorf("%s: pull_request_target runs untrusted code with secrets", base)
		}
		if regexp.MustCompile(`persist-credentials:\s*true`).MatchString(wf) {
			t.Errorf("%s: a checkout keeps its credentials", base)
		}
		for _, w := range regexp.MustCompile(`(?m)^\s+([a-z-]+): write$`).FindAllStringSubmatch(wf, -1) {
			if !slices.Contains(writeScopes, w[1]) && !slices.Contains(extraWriteScopes[base], w[1]) {
				t.Errorf("%s: a job asks for %s: write", base, w[1])
			}
		}
	}
}

// Images named outside the Dockerfile are pinned too.
func TestOtherImagesArePinned(t *testing.T) {
	values, err := filepath.Rel(root, filepath.Join(chartDir(t), "values.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	for file, pattern := range map[string]string{
		"compose.yaml": `(?m)^\s*image:\s*(\S+)`,
		values:         `(?m)^\s*imageName:\s*(\S+)`,
	} {
		matches := regexp.MustCompile(pattern).FindAllStringSubmatch(read(t, file), -1)
		if len(matches) == 0 {
			t.Errorf("%s: no image found; the check no longer looks at anything", file)
		}
		for _, m := range matches {
			if !regexp.MustCompile(`@sha256:[a-f0-9]{64}$`).MatchString(m[1]) {
				t.Errorf("%s: image %s is not pinned by digest", file, m[1])
			}
		}
	}
}

// .env is ignored, and the example holds only local values. gitleaks covers committed history.
func TestEnvFiles(t *testing.T) {
	if !regexp.MustCompile(`(?m)^\.env$`).MatchString(read(t, ".gitignore")) {
		t.Error(".gitignore does not ignore .env")
	}
	for _, line := range strings.Split(read(t, ".env.example"), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, value, _ := strings.Cut(line, "=")
		if secretName.MatchString(key) && !strings.Contains(value, "@localhost") {
			t.Errorf(".env.example sets %s to something other than the local development database", key)
		}
	}
}
