package config

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log/slog"
	"reflect"
	"regexp"
	"strings"
	"testing"
)

const localDB = "postgres://u:p@localhost:5432/app"

// A command needs only the credentials it uses: the owner's URL for migrate and token, the two
// roles' for serve, which is never given the owner's.
func TestSecretsAreRequiredPerCommand(t *testing.T) {
	for _, k := range []string{"DATABASE_URL", "READER_DATABASE_URL", "WRITER_DATABASE_URL"} {
		t.Setenv(k, "")
	}
	t.Setenv("AUTH_MODE", "none")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load with no database URL at all: %v", err)
	}
	if cfg.RequireDatabase() == nil {
		t.Error("RequireDatabase passed without DATABASE_URL")
	}
	if cfg.RequireServe() == nil {
		t.Error("RequireServe passed without the reader's and writer's URLs")
	}
	t.Setenv("DATABASE_URL", localDB)
	if cfg, _ = Load(); cfg.RequireDatabase() != nil {
		t.Error("RequireDatabase failed with DATABASE_URL")
	}
	if cfg.RequireServe() == nil {
		t.Error("RequireServe took the owner's URL for the roles': serve never works as the owner")
	}
	t.Setenv("DATABASE_URL", "")
	t.Setenv("READER_DATABASE_URL", localDB)
	if cfg, _ = Load(); cfg.RequireServe() == nil {
		t.Error("RequireServe passed with the reader's URL alone")
	}
	t.Setenv("WRITER_DATABASE_URL", localDB)
	if cfg, _ = Load(); cfg.RequireServe() != nil {
		t.Errorf("RequireServe with both roles and no owner: %v", cfg.RequireServe())
	}
}

// secretName is what a credential's variable is usually called.
var secretName = regexp.MustCompile(`(?i)(URL|SECRET|PASSWORD|TOKEN|KEY|CREDENTIAL)`)

func TestSecretsHaveNoDefaultsAndAreTagged(t *testing.T) {
	typ := reflect.TypeOf(Config{})
	secrets := 0
	for i := range typ.NumField() {
		f := typ.Field(i)
		name, _, _ := strings.Cut(f.Tag.Get("env"), ",")
		if name == "" {
			t.Errorf("%s has no env tag: every field is set from the environment", f.Name)
		}
		isSecret := f.Tag.Get("secret") == "true"
		if secretName.MatchString(name) && !isSecret {
			t.Errorf(`%s (%s) looks like a credential but is not tagged secret:"true"`, f.Name, name)
		}
		if !isSecret {
			continue
		}
		secrets++
		if _, ok := f.Tag.Lookup("envDefault"); ok {
			t.Errorf("%s is a secret with a default", f.Name)
		}
		if f.Type.Kind() != reflect.String {
			t.Errorf("%s is a secret but not a string: redaction covers strings", f.Name)
		}
	}
	if secrets < 3 {
		t.Errorf("found %d secret fields, want at least the three database URLs", secrets)
	}
}

func TestConfigNeverPrintsSecrets(t *testing.T) {
	// Fill every secret field with a marker, whatever fields exist.
	cfg := Config{ListenAddr: ":8080"}
	v := reflect.ValueOf(&cfg).Elem()
	var markers []string
	for i := range v.NumField() {
		if v.Type().Field(i).Tag.Get("secret") == "true" {
			m := fmt.Sprintf("postgres://user:SENTINEL-%d@db.example/app", i)
			v.Field(i).SetString(m)
			markers = append(markers, m, fmt.Sprintf("SENTINEL-%d", i))
		}
	}

	var logged bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&logged, nil))
	log.Info("config", "cfg", cfg, "ptr", &cfg)
	slog.New(slog.NewTextHandler(&logged, nil)).Info("config", "cfg", cfg)
	asJSON, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	outputs := map[string]string{
		"%v": fmt.Sprintf("%v", cfg), "%+v": fmt.Sprintf("%+v", cfg), "%#v": fmt.Sprintf("%#v", cfg),
		"String": cfg.String(), "pointer %+v": fmt.Sprintf("%+v", &cfg), "wrapped": fmt.Sprint(struct{ C Config }{cfg}),
		"slog": logged.String(), "json": string(asJSON),
	}
	for how, out := range outputs {
		for _, m := range markers {
			if strings.Contains(out, m) {
				t.Errorf("%s prints a secret: %s", how, out)
			}
		}
		if !strings.Contains(out, Redacted) {
			t.Errorf("%s does not show that the secrets are set: %s", how, out)
		}
		if !strings.Contains(out, ":8080") {
			t.Errorf("%s hides a setting that is not a secret: %s", how, out)
		}
	}
}

func TestLoadDefaults(t *testing.T) {
	t.Setenv("DATABASE_URL", "postgres://u:p@db.example:5432/app?sslmode=verify-full")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.AuthMode != "" {
		t.Errorf("AuthMode defaults to %q: there must be no default", cfg.AuthMode)
	}
	if cfg.ListenAddr != ":8080" {
		t.Errorf("ListenAddr = %q", cfg.ListenAddr)
	}
	if got := strings.Join(cfg.HTTPAllowedHosts, ","); got != "localhost,127.0.0.1,::1" {
		t.Errorf("HTTPAllowedHosts = %q, want loopback only", got)
	}
}

// To any host but this machine the database connection must be TLS that checks the server's
// certificate. Encryption that does not check it (require, and libpq's default, prefer) is
// refused, for each of the three URLs; the error never repeats the URL.
func TestLoadRejectsUnverifiedRemoteDatabase(t *testing.T) {
	for _, name := range []string{"DATABASE_URL", "READER_DATABASE_URL", "WRITER_DATABASE_URL"} {
		for url, ok := range map[string]bool{
			"postgres://u:s3cret-pw@db.example:5432/app?sslmode=disable":        false,
			"postgres://u:s3cret-pw@db.example:5432/app":                        false, // libpq's default: prefer
			"postgres://u:s3cret-pw@db.example:5432/app?sslmode=allow":          false,
			"postgres://u:s3cret-pw@db.example:5432/app?sslmode=require":        false,
			"postgres://u:s3cret-pw@db.example:5432/app?sslmode=verify-ca":      true,
			"postgres://u:s3cret-pw@db.example:5432/app?sslmode=verify-full":    true,
			"postgres://u:s3cret-pw@localhost.evil.example/app?sslmode=disable": false,
			"postgres://u:s3cret-pw@localhost:5432/app?sslmode=disable":         true,
			"postgres://u:s3cret-pw@127.0.0.1/app":                              true,
			"postgres://u:s3cret-pw@[::1]/app?sslmode=disable":                  true,
			"host=/var/run/postgresql user=u dbname=app":                        true,
			"postgres://u:s3cret-pw@localhost,db.example/app?sslmode=disable":   false, // a second host
			"not a url at all ://": false,
		} {
			for _, k := range []string{"DATABASE_URL", "READER_DATABASE_URL", "WRITER_DATABASE_URL"} {
				t.Setenv(k, "")
			}
			t.Setenv(name, url)
			_, err := Load()
			if (err == nil) != ok {
				t.Errorf("%s=%s: %v, want ok=%v", name, strings.ReplaceAll(url, "s3cret-pw", "..."), err, ok)
			}
			if err != nil && (strings.Contains(err.Error(), "s3cret-pw") || strings.Contains(err.Error(), "db.example")) {
				t.Errorf("%s: the error repeats the URL: %v", name, err)
			}
		}
	}
}

func TestLoadRejectsWildcardHosts(t *testing.T) {
	t.Setenv("DATABASE_URL", localDB)
	for _, hosts := range []string{"*", "*.example.com", "https://app.example.com", "app.example.com:8080", "app.example.com/x", " , "} {
		t.Setenv("HTTP_ALLOWED_HOSTS", hosts)
		if _, err := Load(); err == nil {
			t.Errorf("HTTP_ALLOWED_HOSTS=%q accepted", hosts)
		}
	}
	t.Setenv("HTTP_ALLOWED_HOSTS", "app.example.com, ::1 ,10.0.0.5")
	cfg, err := Load()
	if err != nil || len(cfg.HTTPAllowedHosts) != 3 || cfg.HTTPAllowedHosts[1] != "::1" {
		t.Errorf("a host name, an IPv6 and an IPv4 address: %v, %v", cfg.HTTPAllowedHosts, err)
	}
}

func TestLoadValidatesSessionTimes(t *testing.T) {
	t.Setenv("DATABASE_URL", localDB)
	for idle, max := range map[string]string{"0s": "12h", "13h": "12h", "1h": "200h"} {
		t.Setenv("AUTH_SESSION_IDLE", idle)
		t.Setenv("AUTH_SESSION_MAX", max)
		if _, err := Load(); err == nil {
			t.Errorf("AUTH_SESSION_IDLE=%s AUTH_SESSION_MAX=%s accepted", idle, max)
		}
	}
}

// There is no default auth mode, and each mode refuses to start without what it needs.
func TestRequireServe(t *testing.T) {
	oidc := map[string]string{
		"AUTH_MODE": "oidc", "OIDC_ISSUER_URL": "https://id.example.com", "OIDC_CLIENT_ID": "app",
		"OIDC_CLIENT_SECRET": "s3cret", "OIDC_REDIRECT_URL": "https://app.example.com/auth/callback",
		"AUTH_ALLOWED_EMAILS": "ada@example.com",
	}
	proxy := map[string]string{"AUTH_MODE": "proxy", "AUTH_PROXY_HEADER": "X-Forwarded-User", "AUTH_PROXY_CIDRS": "10.42.0.0/16"}
	with := func(base map[string]string, k, v string) map[string]string {
		out := map[string]string{k: v}
		for bk, bv := range base {
			if bk != k {
				out[bk] = bv
			}
		}
		return out
	}
	for name, tc := range map[string]struct {
		env map[string]string
		ok  bool
	}{
		"no mode":                  {map[string]string{}, false},
		"unknown mode":             {map[string]string{"AUTH_MODE": "open"}, false},
		"none":                     {map[string]string{"AUTH_MODE": "none"}, true},
		"oidc":                     {oidc, true},
		"oidc by subject":          {with(with(oidc, "AUTH_ALLOWED_EMAILS", ""), "AUTH_ALLOWED_SUBJECTS", "user-1"), true},
		"oidc local provider":      {with(oidc, "OIDC_ISSUER_URL", "http://localhost:9000"), true},
		"oidc nobody allowed":      {with(oidc, "AUTH_ALLOWED_EMAILS", " "), false},
		"oidc no secret":           {with(oidc, "OIDC_CLIENT_SECRET", ""), false},
		"oidc plain-http issuer":   {with(oidc, "OIDC_ISSUER_URL", "http://id.example.com"), false},
		"oidc issuer with a login": {with(oidc, "OIDC_ISSUER_URL", "https://u:p@id.example.com"), false},
		"oidc wrong callback path": {with(oidc, "OIDC_REDIRECT_URL", "https://app.example.com/callback"), false},
		"oidc plain-http callback": {with(oidc, "OIDC_REDIRECT_URL", "http://app.example.com/auth/callback"), false},
		"proxy":                    {proxy, true},
		"proxy no header":          {with(proxy, "AUTH_PROXY_HEADER", ""), false},
		"proxy no addresses":       {with(proxy, "AUTH_PROXY_CIDRS", ""), false},
		"proxy not a CIDR":         {with(proxy, "AUTH_PROXY_CIDRS", "10.42.0.1"), false},
		"proxy a whole network":    {with(proxy, "AUTH_PROXY_CIDRS", "10.0.0.0/8"), false},
		"proxy everything":         {with(proxy, "AUTH_PROXY_CIDRS", "0.0.0.0/0"), false},
		"proxy wide IPv6":          {with(proxy, "AUTH_PROXY_CIDRS", "fd00::/8"), false},
		"proxy IPv6":               {with(proxy, "AUTH_PROXY_CIDRS", "fd00:10:42::/48, 10.42.0.0/16"), true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Setenv("READER_DATABASE_URL", localDB)
			t.Setenv("WRITER_DATABASE_URL", localDB)
			for _, k := range []string{"AUTH_MODE", "OIDC_ISSUER_URL", "OIDC_CLIENT_ID", "OIDC_CLIENT_SECRET", "OIDC_REDIRECT_URL",
				"AUTH_ALLOWED_EMAILS", "AUTH_ALLOWED_SUBJECTS", "AUTH_PROXY_HEADER", "AUTH_PROXY_CIDRS"} {
				t.Setenv(k, tc.env[k])
			}
			cfg, err := Load()
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			if err := cfg.RequireServe(); (err == nil) != tc.ok {
				t.Errorf("RequireServe = %v, want ok=%v", err, tc.ok)
			}
		})
	}
}

// The backup and field keys: 32 bytes, base64, required only by what uses them, and an error
// never repeats one.
func TestKeys(t *testing.T) {
	good := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{7}, 32))
	older := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{8}, 32))
	short := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{9}, 16))
	for _, k := range []string{"DATABASE_URL", "BACKUP_KEY", "BACKUP_DIR", "DATA_KEY", "DATA_KEYS_OLD"} {
		t.Setenv(k, "")
	}
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load with no keys: %v", err)
	}
	if _, err := cfg.RequireBackup(); err == nil {
		t.Error("RequireBackup passed without a directory and a key")
	}
	if _, _, err := cfg.DataKeys(); err == nil {
		t.Error("DataKeys passed without DATA_KEY")
	}
	t.Setenv("BACKUP_DIR", "/backups")
	if cfg, _ = Load(); cfg.BackupKeep != 14 {
		t.Errorf("BackupKeep defaults to %d", cfg.BackupKeep)
	}
	if _, err := cfg.RequireBackup(); err == nil {
		t.Error("RequireBackup passed without a key")
	}
	t.Setenv("BACKUP_KEY", good)
	t.Setenv("DATA_KEY", good+"\n")
	t.Setenv("DATA_KEYS_OLD", older+" , "+older)
	cfg, err = Load()
	if err != nil {
		t.Fatalf("Load with keys: %v", err)
	}
	if k, err := cfg.RequireBackup(); err != nil || len(k) != 32 {
		t.Errorf("RequireBackup: %d bytes, %v", len(k), err)
	}
	if cur, old, err := cfg.DataKeys(); err != nil || len(cur) != 32 || len(old) != 2 {
		t.Errorf("DataKeys: %d bytes and %d old keys, %v", len(cur), len(old), err)
	}
	for name, bad := range map[string]string{"BACKUP_KEY": short, "DATA_KEY": "not base64!", "DATA_KEYS_OLD": good + "," + short} {
		t.Setenv("BACKUP_KEY", good)
		t.Setenv("DATA_KEY", good)
		t.Setenv("DATA_KEYS_OLD", "")
		t.Setenv(name, bad)
		_, err := Load()
		if err == nil || !strings.Contains(err.Error(), name) {
			t.Errorf("%s set badly: %v", name, err)
		}
		if err != nil && strings.Contains(err.Error(), bad) {
			t.Errorf("%s: the error repeats the value", name)
		}
	}
	t.Setenv("BACKUP_KEY", good)
	t.Setenv("DATA_KEY", "")
	t.Setenv("DATA_KEYS_OLD", older)
	if _, err := Load(); err == nil {
		t.Error("old field keys without a current one were accepted")
	}
}
