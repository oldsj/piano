// Package audit holds the checks behind SECURITY.md that are about the repository rather than
// one Go package: the Helm chart's rendered policy, the Dockerfile and workflows, and SECURITY.md
// itself (every claim must name a check that exists).
//
// It has no code of its own: run it with `go test ./internal/audit` or, for everything,
// `make audit`.
package audit
