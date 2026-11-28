package audit

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"

	"go.yaml.in/yaml/v4"

	"app/internal/config"
)

type manifest = map[string]any

// helmTemplate runs `helm template` on the chart with the given extra arguments (-f, --set).
func helmTemplate(t *testing.T, args ...string) ([]byte, error) {
	t.Helper()
	helm, err := exec.LookPath("helm")
	if err != nil {
		// Not a silent pass: in CI, and under `make audit`, the chart tests fail without helm.
		if config.InCI() {
			t.Fatal("helm is not installed: the chart's policy cannot be checked")
		}
		t.Skip("helm is not installed; `make chart-policy` needs it")
	}
	var stderr bytes.Buffer
	cmd := exec.CommandContext(t.Context(), helm, append([]string{"template", "app", chartDir(t), "--namespace", "app"}, args...)...)
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("%w: %s", err, stderr.String())
	}
	return out, nil
}

// render is helmTemplate for arguments that must render, parsed.
func render(t *testing.T, args ...string) []manifest {
	t.Helper()
	out, err := helmTemplate(t, args...)
	if err != nil {
		t.Fatalf("helm template %v: %v", args, err)
	}
	docs, err := parse(out)
	if err != nil {
		t.Fatalf("parse the rendered chart: %v", err)
	}
	return docs
}

func parse(out []byte) ([]manifest, error) {
	var docs []manifest
	dec := yaml.NewDecoder(bytes.NewReader(out))
	for {
		var m manifest
		if err := dec.Decode(&m); errors.Is(err, io.EOF) {
			return docs, nil
		} else if err != nil {
			return nil, err
		}
		if len(m) > 0 {
			docs = append(docs, m)
		}
	}
}

// at walks nested maps: at(m, "spec", "template") is m.spec.template, or nil.
func at(m any, path ...string) any {
	for _, k := range path {
		mm, ok := m.(manifest)
		if !ok {
			return nil
		}
		m = mm[k]
	}
	return m
}

func asList(x any) []any { l, _ := x.([]any); return l }

func name(m manifest) string {
	return fmt.Sprintf("%v/%v", m["kind"], at(m, "metadata", "name"))
}

// podTemplate is the pod template of a workload, or nil for anything else.
func podTemplate(m manifest) manifest {
	var p any
	switch m["kind"] {
	case "Deployment", "StatefulSet", "DaemonSet", "Job":
		p = at(m, "spec", "template")
	case "CronJob":
		p = at(m, "spec", "jobTemplate", "spec", "template")
	case "Pod":
		p = map[string]any(m)
	}
	pt, _ := p.(manifest)
	return pt
}

var (
	pinned = regexp.MustCompile(`^[a-z0-9][a-z0-9./_-]*@sha256:[a-f0-9]{64}$`)
	// secretName is what an environment variable that carries a credential is usually called.
	secretName = regexp.MustCompile(`(URL|URI|DSN|KEY|TOKEN|PASSWORD|SECRET|CREDENTIAL|EMAILS|PGUSER)`)
	// roleDSN is the one literal a credential-named variable may hold: a role's connection whose
	// user and password are references to variables read from a Secret.
	roleDSN = regexp.MustCompile(`^host=[a-z0-9.-]+ port=5432 dbname=app user=\$\([A-Z_]+\) password='\$\([A-Z_]+\)'$`)
)

// allowedKinds is everything the chart may render. A new kind is a decision: add it here with
// its rules below, so nothing (an Ingress, a ClusterRole, a Secret) arrives unreviewed.
var allowedKinds = []string{
	"Deployment", "Job", "CronJob", "Service", "NetworkPolicy", "PodDisruptionBudget",
	"Cluster",                                 // the CloudNativePG database
	"Certificate", "ListenerSet", "HTTPRoute", // the route, when route.enabled
}

// policy returns every violation in one rendered set.
func policy(docs []manifest) []string {
	var v []string
	bad := func(m manifest, format string, args ...any) {
		v = append(v, name(m)+": "+fmt.Sprintf(format, args...))
	}
	var netpols []manifest
	for _, m := range docs {
		if m["kind"] == "NetworkPolicy" {
			netpols = append(netpols, m)
		}
	}
	for _, m := range docs {
		kind, _ := m["kind"].(string)
		if !slices.Contains(allowedKinds, kind) {
			bad(m, "kind %s is not on the chart's allowlist", kind)
		}
		switch kind {
		case "Service":
			if typ, _ := at(m, "spec", "type").(string); typ != "" && typ != "ClusterIP" {
				bad(m, "Service type %s exposes the app outside the cluster", typ)
			}
			if at(m, "spec", "externalIPs") != nil {
				bad(m, "Service has externalIPs")
			}
		case "CronJob":
			if n, ok := at(m, "spec", "jobTemplate", "spec", "backoffLimit").(int); !ok || n != 0 {
				bad(m, "backoffLimit is not 0: a scheduled job makes one attempt per run")
			}
			if at(m, "spec", "concurrencyPolicy") != "Forbid" {
				bad(m, "concurrencyPolicy is not Forbid")
			}
		case "Job":
			// A bare Job is the migrate hook: it runs at install and upgrade, bounded in time and
			// retries, and cleans itself up. Nothing else runs as a one-off.
			if hook, _ := at(m, "metadata", "annotations", "helm.sh/hook").(string); !strings.Contains(hook, "pre-upgrade") {
				bad(m, "a Job that is not a pre-upgrade Helm hook")
			}
			if n, ok := at(m, "spec", "backoffLimit").(int); !ok || n > 20 {
				bad(m, "backoffLimit is unset or above 20")
			}
			if _, ok := at(m, "spec", "activeDeadlineSeconds").(int); !ok {
				bad(m, "activeDeadlineSeconds is not set")
			}
			if _, ok := at(m, "spec", "ttlSecondsAfterFinished").(int); !ok {
				bad(m, "ttlSecondsAfterFinished is not set")
			}
		case "NetworkPolicy":
			types := asList(at(m, "spec", "policyTypes"))
			isWorkloadPolicy := at(m, "spec", "podSelector", "matchLabels", "cnpg.io/cluster") == nil
			if isWorkloadPolicy && (!slices.Contains(types, any("Ingress")) || !slices.Contains(types, any("Egress"))) {
				bad(m, "does not restrict both Ingress and Egress")
			}
			for _, rule := range asList(at(m, "spec", "ingress")) {
				if len(asList(at(rule, "from"))) == 0 {
					bad(m, "an ingress rule has no `from`: it admits everyone")
				}
			}
			for _, rule := range asList(at(m, "spec", "egress")) {
				to := asList(at(rule, "to"))
				if len(to) == 0 {
					bad(m, "an egress rule has no `to`: it allows every destination")
				}
				if len(asList(at(rule, "ports"))) == 0 {
					bad(m, "an egress rule names no port")
				}
				for _, peer := range to {
					// Peers are named: the database, DNS, the identity provider. Never a whole
					// address family, which is "anywhere" under another name.
					if cidr, _ := at(peer, "ipBlock", "cidr").(string); strings.HasSuffix(cidr, "/0") {
						bad(m, "egress to %s: name the peers instead", cidr)
					}
				}
			}
		}
		pod := podTemplate(m)
		if pod == nil {
			if at(m, "spec", "template", "spec", "containers") != nil || at(m, "spec", "jobTemplate") != nil {
				bad(m, "carries a pod template but is not a kind this policy knows")
			}
			continue
		}
		v = append(v, podPolicy(m, pod, netpols)...)
	}
	return v
}

func podPolicy(m, pod manifest, netpols []manifest) []string {
	var v []string
	bad := func(format string, args ...any) { v = append(v, name(m)+": "+fmt.Sprintf(format, args...)) }
	spec, _ := at(pod, "spec").(manifest)

	if spec["automountServiceAccountToken"] != false {
		bad("automountServiceAccountToken is not false")
	}
	for _, k := range []string{"hostNetwork", "hostPID", "hostIPC"} {
		if spec[k] == true {
			bad("%s is set", k)
		}
	}
	if at(spec, "securityContext", "runAsNonRoot") != true {
		bad("pod runAsNonRoot is not true")
	}
	if uid, _ := at(spec, "securityContext", "runAsUser").(int); uid == 0 {
		bad("pod runAsUser is unset or root")
	}
	if at(spec, "securityContext", "seccompProfile", "type") != "RuntimeDefault" {
		bad("seccompProfile is not RuntimeDefault")
	}
	for _, vol := range asList(spec["volumes"]) {
		if at(vol, "hostPath") != nil {
			bad("mounts a hostPath volume")
		}
	}

	containers := append(asList(spec["containers"]), asList(spec["initContainers"])...)
	if len(containers) == 0 {
		bad("has no containers")
	}
	for _, c := range containers {
		cn := fmt.Sprintf("container %v", at(c, "name"))
		sc := at(c, "securityContext")
		if at(sc, "readOnlyRootFilesystem") != true {
			bad("%s: readOnlyRootFilesystem is not true", cn)
		}
		if at(sc, "allowPrivilegeEscalation") != false {
			bad("%s: allowPrivilegeEscalation is not false", cn)
		}
		if at(sc, "privileged") == true {
			bad("%s: privileged", cn)
		}
		if drop := asList(at(sc, "capabilities", "drop")); len(drop) != 1 || drop[0] != "ALL" {
			bad("%s: capabilities.drop is not [ALL]", cn)
		}
		if add := asList(at(sc, "capabilities", "add")); len(add) != 0 {
			bad("%s: adds capabilities", cn)
		}
		for _, r := range [][]string{{"requests", "cpu"}, {"requests", "memory"}, {"limits", "memory"}} {
			if at(c, append([]string{"resources"}, r...)...) == nil {
				bad("%s: resources.%s.%s is not set", cn, r[0], r[1])
			}
		}
		if image, _ := at(c, "image").(string); !pinned.MatchString(image) {
			bad("%s: the image is not pinned by digest", cn)
		}
		// Secrets reach the pod only as Secret references, never as literal values; and every
		// database connection verifies the server's certificate and name.
		env := map[string]any{}
		for _, e := range asList(at(c, "env")) {
			n, _ := at(e, "name").(string)
			env[n] = e
			val, literal := at(e, "value").(string)
			if !literal || !secretName.MatchString(n) || strings.HasPrefix(n, "PGSSL") {
				continue
			}
			if !strings.HasSuffix(n, "DATABASE_URL") || !roleDSN.MatchString(val) {
				bad("%s: %s is a literal value, not a Secret reference", cn, n)
			}
		}
		for n := range env {
			if strings.HasSuffix(n, "DATABASE_URL") && at(env["PGSSLMODE"], "value") != "verify-full" {
				bad("%s: connects to the database without PGSSLMODE=verify-full", cn)
				break
			}
		}
	}

	// Every workload is selected by a NetworkPolicy that restricts both directions.
	labels, _ := at(pod, "metadata", "labels").(manifest)
	covered := false
	for _, np := range netpols {
		sel, _ := at(np, "spec", "podSelector", "matchLabels").(manifest)
		types := asList(at(np, "spec", "policyTypes"))
		if len(sel) > 0 && subset(sel, labels) && slices.Contains(types, any("Ingress")) && slices.Contains(types, any("Egress")) {
			covered = true
		}
	}
	if !covered {
		bad("no NetworkPolicy selects this workload's pods")
	}
	return v
}

func subset(sel, labels manifest) bool {
	for k, want := range sel {
		if labels[k] != want {
			return false
		}
	}
	return true
}

// valuesFiles are the chart's tested setups (ci/*.yaml): each renders, and each is held to the
// policy.
func valuesFiles(t *testing.T) []string {
	t.Helper()
	files, err := filepath.Glob(filepath.Join(chartDir(t), "ci", "*.yaml"))
	if err != nil || len(files) < 3 {
		t.Fatalf("found %d ci values files (%v), want at least 3", len(files), err)
	}
	return files
}

// base is the least a render needs: a digest, an auth mode, the two roles' Secrets. set adds
// --set arguments ("key=value"); "key=" alone removes a base value.
func base(set ...string) []string {
	args := []string{
		"--set", "image.digest=sha256:" + strings.Repeat("0", 64),
		"--set", "auth.mode=none",
		"--set", "database.roles.reader.roleSecret=db-reader",
		"--set", "database.roles.writer.roleSecret=db-writer",
	}
	for _, s := range set {
		args = append(args, "--set", s)
	}
	return args
}

func find(docs []manifest, kind, nameSuffix string) manifest {
	for _, m := range docs {
		if n, _ := at(m, "metadata", "name").(string); m["kind"] == kind && strings.HasSuffix(n, nameSuffix) {
			return m
		}
	}
	return nil
}

// Every tested setup, and the least one that renders, meets the whole policy: restricted pods,
// images by digest, secrets only as Secret references, verified database TLS, a NetworkPolicy
// around every workload with named peers only, and no kind off the allowlist.
func TestChartPolicyOnEveryValuesFile(t *testing.T) {
	setups := map[string][]string{"the least that renders": base()}
	for _, f := range valuesFiles(t) {
		setups[filepath.Base(f)] = []string{"-f", f}
	}
	for label, args := range setups {
		docs := render(t, args...)
		if len(docs) < 5 {
			t.Errorf("%s: %d resources rendered: the test reads nothing", label, len(docs))
		}
		for _, violation := range policy(docs) {
			t.Errorf("%s: %s", label, violation)
		}
	}
}

// With no decision made, nothing is installed: the chart does not render without an image
// digest, an auth mode, or the Secrets of the two database roles. There is no default that
// would make an open or an owner-run app.
func TestChartRefusesToRenderWithoutDecisions(t *testing.T) {
	if _, err := helmTemplate(t); err == nil {
		t.Error("the chart rendered with no values at all")
	}
	for missing, want := range map[string]string{
		"image.digest=":                              "image.digest",
		"auth.mode=":                                 "auth.mode is required",
		"database.roles.reader.roleSecret=":          "database.roles.reader.roleSecret is required",
		"database.roles.writer.roleSecret=":          "database.roles.writer.roleSecret is required",
		"image.digest=latest":                        "image", // not a digest: the schema refuses it
		"database.cnpg.enabled=false":                "existingSecret is required",
		"auth.mode=password":                         "auth",
		"secrets.env[0].name=X,secrets.env[0].key=x": "existingSecret",
	} {
		_, err := helmTemplate(t, base(missing)...)
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("--set %s: got %v, want a refusal naming %q", missing, err, want)
		}
	}
}

// The chart refuses a sign-in proxy setup that is missing a part or is unsafe: no header, no
// addresses, or no NetworkPolicy that admits only named pods (any pod could then name a user).
func TestChartRefusesUnsafeAuth(t *testing.T) {
	proxy := []string{"auth.mode=proxy", "auth.proxy.header=X-Forwarded-User", "auth.proxy.cidrs={10.244.7.0/24}"}
	if docs := render(t, base(proxy...)...); len(policy(docs)) != 0 {
		t.Errorf("a complete proxy setup breaks the policy: %v", policy(docs))
	}
	for label, set := range map[string][]string{
		"proxy without a header":         without(proxy, "auth.proxy.header"),
		"proxy without its addresses":    without(proxy, "auth.proxy.cidrs"),
		"proxy with no NetworkPolicy":    append(slices.Clone(proxy), "networkPolicy.enabled=false"),
		"proxy admitting no pod by name": append(slices.Clone(proxy), "networkPolicy.ingressFrom=null"),
	} {
		if _, err := helmTemplate(t, base(set...)...); err == nil || !strings.Contains(err.Error(), "auth.mode") {
			t.Errorf("%s: got %v, want a refusal", label, err)
		}
	}
}

// without is all but the --set arguments that start with prefix.
func without(all []string, prefix string) []string {
	return slices.DeleteFunc(slices.Clone(all), func(s string) bool { return strings.HasPrefix(s, prefix) })
}

// The server never holds the owner's credentials: in every setup the Deployment gets no
// DATABASE_URL and no reference to the owner's Secret, only the reader's and the writer's; the
// migrate Job, a bounded Helm hook, is the one workload that gets the owner's.
func TestChartServerHasNoOwnerCredential(t *testing.T) {
	setups := [][]string{base()}
	for _, f := range valuesFiles(t) {
		setups = append(setups, []string{"-f", f})
	}
	for _, args := range setups {
		docs := render(t, args...)
		// The owner's Secret is the one the migrate Job reads DATABASE_URL from.
		migrate := find(docs, "Job", "-migrate")
		if migrate == nil {
			t.Fatalf("%v: no migrate Job", args)
		}
		var ownerSecret string
		for _, c := range asList(at(podTemplate(migrate), "spec", "containers")) {
			for _, e := range asList(at(c, "env")) {
				if at(e, "name") == "DATABASE_URL" {
					ownerSecret, _ = at(e, "valueFrom", "secretKeyRef", "name").(string)
				}
			}
		}
		if ownerSecret == "" {
			t.Fatalf("%v: the migrate Job does not read DATABASE_URL from a Secret", args)
		}
		// No other workload names that Secret, in an env or a volume: a job's own DATABASE_URL is
		// its own role's.
		for _, m := range docs {
			if podTemplate(m) == nil || name(m) == name(migrate) {
				continue
			}
			text, err := yaml.Marshal(m)
			if err != nil {
				t.Fatal(err)
			}
			for _, ref := range regexp.MustCompile(`(?m)^\s*(?:name|secretName): "?([^"\n]+)"?$`).FindAllStringSubmatch(string(text), -1) {
				if ref[1] == ownerSecret {
					t.Errorf("%v: %s refers to the owner's Secret %s: only the migrate Job may", args, name(m), ownerSecret)
				}
			}
		}
		deploy := find(docs, "Deployment", "")
		text, err := yaml.Marshal(deploy)
		if err != nil {
			t.Fatal(err)
		}
		for _, role := range []string{"READER_DATABASE_URL", "WRITER_DATABASE_URL"} {
			if !strings.Contains(string(text), "name: "+role) {
				t.Errorf("%v: the Deployment has no %s", args, role)
			}
		}
	}
}

// The database's NetworkPolicy admits the server and every job's pods, and nothing else of the
// release: a job that is added without being let in, or a peer that selects more, fails here.
func TestChartDatabasePolicyAdmitsEveryJob(t *testing.T) {
	docs := render(t, "-f", filepath.Join(chartDir(t), "ci", "backup.yaml"))
	var dbPolicy manifest
	for _, m := range docs {
		if m["kind"] == "NetworkPolicy" && at(m, "spec", "podSelector", "matchLabels", "cnpg.io/cluster") != nil {
			dbPolicy = m
		}
	}
	if dbPolicy == nil {
		t.Fatal("the database has no NetworkPolicy")
	}
	var peers []manifest
	for _, rule := range asList(at(dbPolicy, "spec", "ingress")) {
		for _, from := range asList(at(rule, "from")) {
			// The cluster's own instances (replication) are the database, not a client of it.
			if sel, ok := at(from, "podSelector", "matchLabels").(manifest); ok && at(from, "namespaceSelector") == nil && sel["cnpg.io/cluster"] == nil {
				peers = append(peers, sel)
			}
		}
	}
	workloads := 0
	for _, m := range docs {
		pod := podTemplate(m)
		if pod == nil {
			continue
		}
		workloads++
		labels, _ := at(pod, "metadata", "labels").(manifest)
		if !slices.ContainsFunc(peers, func(sel manifest) bool { return len(sel) > 0 && subset(sel, labels) }) {
			t.Errorf("%s: the database's NetworkPolicy does not admit its pods", name(m))
		}
	}
	if workloads < 3 {
		t.Errorf("found %d workloads, want the server, the migrate Job and the backup CronJob", workloads)
	}
	for _, sel := range peers {
		if len(sel) < 2 {
			t.Errorf("a database peer selects by %v alone: too wide", sel)
		}
	}
}

// Jobs are off until someone turns them on, and a job that is on has everything it needs and no
// more: with backup.enabled the chart refuses to render without the job's role, its key and its
// volume; its pod gets its own role's connection and the key as a Secret reference, runs once
// per schedule without overlapping, and reaches only DNS and the database.
func TestChartBackupJob(t *testing.T) {
	if find(render(t, base()...), "CronJob", "") != nil {
		t.Error("a CronJob is rendered without backup.enabled")
	}
	on := []string{"backup.enabled=true", "database.roles.backup.roleSecret=db-backup", "backup.keySecret.name=backup-key", "backup.existingClaim=backups"}
	docs := render(t, base(on...)...)
	if v := policy(docs); len(v) != 0 {
		t.Errorf("the backup job breaks the policy: %v", v)
	}
	job := find(docs, "CronJob", "-backup")
	if job == nil {
		t.Fatal("no backup CronJob with backup.enabled")
	}
	text, err := yaml.Marshal(job)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"name: BACKUP_KEY", "name: backup-key", "claimName: backups", "name: db-backup", "user=$(BACKUP_DB_USER)"} {
		if !strings.Contains(string(text), want) {
			t.Errorf("the backup CronJob lacks %q", want)
		}
	}
	np := find(docs, "NetworkPolicy", "-backup")
	if np == nil || len(asList(at(np, "spec", "ingress"))) != 0 || len(asList(at(np, "spec", "egress"))) != 2 {
		t.Errorf("the backup job's NetworkPolicy must admit nothing and reach DNS and the database only: %v", at(np, "spec"))
	}
	for label, set := range map[string][]string{
		"without its role":      without(on, "database.roles.backup"),
		"without its key":       without(on, "backup.keySecret"),
		"without its volume":    without(on, "backup.existingClaim"),
		"without NetworkPolicy": append(slices.Clone(on), "networkPolicy.enabled=false"),
	} {
		if _, err := helmTemplate(t, base(set...)...); err == nil {
			t.Errorf("backup %s rendered", label)
		}
	}
}

// The policy bites: each break, made in a copy of a good render, is reported. Without this a
// rule that quietly stopped matching would pass everything.
func TestChartPolicyCatchesBreaks(t *testing.T) {
	good := func() []manifest { return render(t, base()...) }
	if v := policy(good()); len(v) != 0 {
		t.Fatalf("the good render has violations: %v", v)
	}
	container := func(docs []manifest, kind string) manifest {
		c, _ := asList(at(podTemplate(find(docs, kind, "")), "spec", "containers"))[0].(manifest)
		return c
	}
	podSpec := func(docs []manifest, kind string) manifest {
		s, _ := at(podTemplate(find(docs, kind, "")), "spec").(manifest)
		return s
	}
	for label, tc := range map[string]struct {
		breakIt func(docs []manifest) []manifest
		want    string
	}{
		"a privileged container": {func(d []manifest) []manifest {
			container(d, "Deployment")["securityContext"].(manifest)["privileged"] = true
			return d
		}, "privileged"},
		"a writable root filesystem": {func(d []manifest) []manifest {
			container(d, "Job")["securityContext"].(manifest)["readOnlyRootFilesystem"] = false
			return d
		}, "readOnlyRootFilesystem"},
		"an added capability": {func(d []manifest) []manifest {
			container(d, "Deployment")["securityContext"].(manifest)["capabilities"] = manifest{"drop": []any{"ALL"}, "add": []any{"NET_ADMIN"}}
			return d
		}, "adds capabilities"},
		"root": {func(d []manifest) []manifest {
			podSpec(d, "Deployment")["securityContext"] = manifest{"runAsNonRoot": false, "seccompProfile": manifest{"type": "RuntimeDefault"}}
			return d
		}, "runAsNonRoot"},
		"a service account token": {func(d []manifest) []manifest {
			delete(podSpec(d, "Job"), "automountServiceAccountToken")
			return d
		}, "automountServiceAccountToken"},
		"the host's network": {func(d []manifest) []manifest {
			podSpec(d, "Deployment")["hostNetwork"] = true
			return d
		}, "hostNetwork"},
		"a hostPath volume": {func(d []manifest) []manifest {
			podSpec(d, "Deployment")["volumes"] = []any{manifest{"name": "host", "hostPath": manifest{"path": "/"}}}
			return d
		}, "hostPath"},
		"an image by tag": {func(d []manifest) []manifest {
			container(d, "Deployment")["image"] = "ghcr.io/acme/app:latest"
			return d
		}, "not pinned by digest"},
		"no memory limit": {func(d []manifest) []manifest {
			delete(container(d, "Deployment")["resources"].(manifest), "limits")
			return d
		}, "resources.limits.memory"},
		"a password in the manifest": {func(d []manifest) []manifest {
			c := container(d, "Deployment")
			c["env"] = append(asList(c["env"]), manifest{"name": "API_TOKEN", "value": "hunter2"})
			return d
		}, "API_TOKEN is a literal value"},
		"a database URL with its password": {func(d []manifest) []manifest {
			c := container(d, "Deployment")
			c["env"] = append(asList(c["env"]), manifest{"name": "OTHER_DATABASE_URL", "value": "postgres://app:hunter2@db/app"})
			return d
		}, "OTHER_DATABASE_URL is a literal value"},
		"a database connection that does not verify": {func(d []manifest) []manifest {
			c := container(d, "Job")
			c["env"] = slices.DeleteFunc(asList(c["env"]), func(e any) bool { return at(e, "name") == "PGSSLMODE" })
			return d
		}, "without PGSSLMODE=verify-full"},
		"a workload outside every NetworkPolicy": {func(d []manifest) []manifest {
			at(podTemplate(find(d, "Deployment", "")), "metadata").(manifest)["labels"] = manifest{"app": "other"}
			return d
		}, "no NetworkPolicy selects"},
		"egress to anywhere": {func(d []manifest) []manifest {
			np := find(d, "NetworkPolicy", "app")
			spec := np["spec"].(manifest)
			spec["egress"] = append(asList(spec["egress"]), manifest{"to": []any{manifest{"ipBlock": manifest{"cidr": "0.0.0.0/0"}}}, "ports": []any{manifest{"port": 443}}})
			return d
		}, "egress to 0.0.0.0/0"},
		"an egress rule with no peers": {func(d []manifest) []manifest {
			spec := find(d, "NetworkPolicy", "app")["spec"].(manifest)
			spec["egress"] = append(asList(spec["egress"]), manifest{"ports": []any{manifest{"port": 443}}})
			return d
		}, "no `to`"},
		"an ingress rule that admits everyone": {func(d []manifest) []manifest {
			find(d, "NetworkPolicy", "app")["spec"].(manifest)["ingress"] = []any{manifest{"ports": []any{manifest{"port": 8080}}}}
			return d
		}, "admits everyone"},
		"a policy on ingress only": {func(d []manifest) []manifest {
			find(d, "NetworkPolicy", "app")["spec"].(manifest)["policyTypes"] = []any{"Ingress"}
			return d
		}, "does not restrict both"},
		"a LoadBalancer": {func(d []manifest) []manifest {
			find(d, "Service", "")["spec"].(manifest)["type"] = "LoadBalancer"
			return d
		}, "exposes the app"},
		"a Secret made by the chart": {func(d []manifest) []manifest {
			return append(d, manifest{"kind": "Secret", "metadata": manifest{"name": "made-here"}})
		}, "kind Secret is not on the chart's allowlist"},
		"a ClusterRole": {func(d []manifest) []manifest {
			return append(d, manifest{"kind": "ClusterRole", "metadata": manifest{"name": "wide"}})
		}, "kind ClusterRole is not on the chart's allowlist"},
		"a workload of an unknown kind": {func(d []manifest) []manifest {
			return append(d, manifest{"kind": "Rollout", "metadata": manifest{"name": "x"},
				"spec": manifest{"template": manifest{"spec": manifest{"containers": []any{manifest{"name": "x"}}}}}})
		}, "not a kind this policy knows"},
		"a one-off Job that is not the hook": {func(d []manifest) []manifest {
			delete(at(find(d, "Job", ""), "metadata").(manifest), "annotations")
			return d
		}, "not a pre-upgrade Helm hook"},
		"a Job without a deadline": {func(d []manifest) []manifest {
			delete(find(d, "Job", "")["spec"].(manifest), "activeDeadlineSeconds")
			return d
		}, "activeDeadlineSeconds"},
	} {
		violations := strings.Join(policy(tc.breakIt(good())), "\n")
		if !strings.Contains(violations, tc.want) {
			t.Errorf("%s: not caught (want %q among: %s)", label, tc.want, violations)
		}
	}
}
