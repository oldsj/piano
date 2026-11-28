// Package config reads and validates the process environment. It is the only package that
// reads it (golangci-lint's forbidigo enforces this).
package config

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"net/url"
	"os"
	"reflect"
	"strings"
	"time"

	"github.com/caarlos0/env/v11"
	"github.com/jackc/pgx/v5/pgconn"
)

// Config is the configuration of every command. A secret field is tagged `secret:"true"`: it has
// no default, and Config never prints it (String, GoString, LogValue and MarshalJSON redact).
// Each command asks for the settings it needs (RequireDatabase, RequireServe), so none is given a
// credential it does not use.
type Config struct {
	// DatabaseURL is the owner's libpq URL or DSN: `app migrate` and `app token`. Never given to
	// `app serve`.
	DatabaseURL string `env:"DATABASE_URL" secret:"true"`
	// ReaderDatabaseURL is database role reader's: every read `app serve` answers.
	ReaderDatabaseURL string `env:"READER_DATABASE_URL" secret:"true"`
	// WriterDatabaseURL is database role writer's: the writes (internal/writes), sessions and
	// token checks of `app serve`.
	WriterDatabaseURL string `env:"WRITER_DATABASE_URL" secret:"true"`
	// ListenAddr is where the HTTP server listens.
	ListenAddr string `env:"LISTEN_ADDR" envDefault:":8080"`
	// LogLevel is debug, info, warn or error.
	LogLevel slog.Level `env:"LOG_LEVEL" envDefault:"info"`

	// AuthMode is oidc, proxy or none. No default: `app serve` refuses to start without one
	// (RequireServe), so nobody runs an open app without having chosen to.
	AuthMode string `env:"AUTH_MODE"`
	// AuthAllowedSubjects: OIDC subjects (sub) allowed to log in, or in proxy mode the user names
	// the proxy may name (empty there: anyone it names).
	AuthAllowedSubjects []string `env:"AUTH_ALLOWED_SUBJECTS" envSeparator:","`
	// AuthAllowedEmails: OIDC emails allowed to log in, comma-separated, counted only when the
	// provider says the address is verified. People's addresses: treated as a secret.
	AuthAllowedEmails string `env:"AUTH_ALLOWED_EMAILS" secret:"true"`
	// AuthProxyHeader names the user in proxy mode, e.g. X-Forwarded-User.
	AuthProxyHeader string `env:"AUTH_PROXY_HEADER"`
	// AuthProxyCIDRs are the proxy's addresses: the header is believed only from these peers.
	AuthProxyCIDRs []string `env:"AUTH_PROXY_CIDRS" envSeparator:","`
	// AuthSessionIdle and AuthSessionMax end a browser session after this long unused, or this
	// long after login.
	AuthSessionIdle time.Duration `env:"AUTH_SESSION_IDLE" envDefault:"2h"`
	AuthSessionMax  time.Duration `env:"AUTH_SESSION_MAX" envDefault:"12h"`
	// OIDCIssuerURL is the provider's issuer (https). It says where the install is: never printed.
	OIDCIssuerURL string `env:"OIDC_ISSUER_URL" secret:"true"`
	// OIDCClientID and OIDCClientSecret are the client registered at the provider.
	OIDCClientID     string `env:"OIDC_CLIENT_ID"`
	OIDCClientSecret string `env:"OIDC_CLIENT_SECRET" secret:"true"`
	// OIDCRedirectURL is the app's callback as the browser reaches it, ending in /auth/callback.
	OIDCRedirectURL string `env:"OIDC_REDIRECT_URL" secret:"true"`

	// BackupKey is this install's backup key: 32 random bytes, base64 (openssl rand -base64 32).
	// `app backup` encrypts with it and `app restore` needs the same one. Keep a copy somewhere
	// other than the cluster: without it a backup cannot be read by anyone.
	BackupKey string `env:"BACKUP_KEY" secret:"true"`
	// BackupDir is where `app backup` writes its files: a mounted volume.
	BackupDir string `env:"BACKUP_DIR"`
	// BackupKeep is how many backups `app backup` keeps in BackupDir; it deletes the older ones.
	BackupKeep int `env:"BACKUP_KEEP" envDefault:"14"`

	// DataKey encrypts single fields (internal/fieldcrypt): 32 random bytes, base64. Unset until
	// the app has a field to encrypt. DataKeysOld (comma-separated) are earlier keys, kept while
	// values sealed with them remain.
	DataKey     string `env:"DATA_KEY" secret:"true"`
	DataKeysOld string `env:"DATA_KEYS_OLD" secret:"true"`

	// MCPEnabled serves the MCP server for agents at /mcp (machine tokens only). Off by default.
	MCPEnabled bool `env:"MCP_ENABLED" envDefault:"false"`

	// HTTPAllowedHosts are the host names `app serve` answers to (the Host header, without its
	// port); any other is a 421. The default is loopback only: name the public host name too.
	HTTPAllowedHosts []string `env:"HTTP_ALLOWED_HOSTS" envSeparator:"," envDefault:"localhost,127.0.0.1,::1"`
	// TrustedProxies are the CIDRs of reverse proxies whose X-Forwarded-For is believed, for
	// the client address in rate limits. Empty means use the TCP peer address. It has nothing to
	// do with who the caller is: that is AuthProxyCIDRs.
	TrustedProxies []netip.Prefix `env:"TRUSTED_PROXIES" envSeparator:","`
}

// Redacted is what a secret prints as when it is set.
const Redacted = "[redacted]"

// redacted is Config as a map that is safe to print: secrets show only whether they are set.
func (c Config) redacted() map[string]any {
	out := map[string]any{}
	v, t := reflect.ValueOf(c), reflect.TypeOf(c)
	for i := range t.NumField() {
		f := t.Field(i)
		switch {
		case f.Tag.Get("secret") != "true":
			out[f.Name] = fmt.Sprint(v.Field(i).Interface())
		case v.Field(i).IsZero():
			out[f.Name] = ""
		default:
			out[f.Name] = Redacted
		}
	}
	return out
}

// String redacts secrets, for %v, %+v and %s.
func (c Config) String() string { return fmt.Sprintf("Config%v", c.redacted()) }

// GoString redacts secrets, for %#v.
func (c Config) GoString() string { return c.String() }

// LogValue redacts secrets when a Config is given to slog.
func (c Config) LogValue() slog.Value { return slog.AnyValue(c.redacted()) }

// MarshalJSON redacts secrets.
func (c Config) MarshalJSON() ([]byte, error) { return json.Marshal(c.redacted()) }

// Load reads the environment and validates it.
func Load() (Config, error) {
	cfg, err := env.ParseAs[Config]()
	if err != nil {
		return Config{}, fmt.Errorf("config: %w", err)
	}
	cfg.AuthAllowedSubjects = clean(cfg.AuthAllowedSubjects)
	cfg.AuthProxyCIDRs = clean(cfg.AuthProxyCIDRs)
	cfg.HTTPAllowedHosts = clean(cfg.HTTPAllowedHosts)
	return cfg, cfg.validate()
}

// clean trims each entry and drops the empty ones ("a, b," is a and b).
func clean(in []string) []string {
	out := in[:0]
	for _, s := range in {
		if s = strings.TrimSpace(s); s != "" {
			out = append(out, s)
		}
	}
	return out
}

func (c Config) validate() error {
	var errs []error
	for _, u := range []struct{ name, url string }{
		{"DATABASE_URL", c.DatabaseURL}, {"READER_DATABASE_URL", c.ReaderDatabaseURL}, {"WRITER_DATABASE_URL", c.WriterDatabaseURL},
	} {
		if err := checkDatabaseTLS(u.url); err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", u.name, err)) // never the URL: it holds the password
		}
	}
	if c.AuthSessionIdle <= 0 || c.AuthSessionMax < c.AuthSessionIdle || c.AuthSessionMax > 7*24*time.Hour {
		errs = append(errs, errors.New("AUTH_SESSION_IDLE and AUTH_SESSION_MAX: positive, idle at most max, max at most 7 days"))
	}
	if len(c.HTTPAllowedHosts) == 0 {
		errs = append(errs, errors.New("HTTP_ALLOWED_HOSTS: name at least one host"))
	}
	for _, h := range c.HTTPAllowedHosts {
		if strings.ContainsAny(h, "*/: ") && net.ParseIP(h) == nil {
			errs = append(errs, errors.New("HTTP_ALLOWED_HOSTS: each entry is a host name or IP, without port, scheme or wildcard"))
			break
		}
	}
	if c.BackupKey != "" {
		if _, err := parseKey("BACKUP_KEY", c.BackupKey); err != nil {
			errs = append(errs, err)
		}
	}
	if _, _, err := c.DataKeys(); err != nil && c.DataKey != "" {
		errs = append(errs, err)
	}
	if c.DataKey == "" && c.DataKeysOld != "" {
		errs = append(errs, errors.New("DATA_KEYS_OLD is set without DATA_KEY"))
	}
	if c.BackupKeep < 1 || c.BackupKeep > 10000 {
		errs = append(errs, errors.New("BACKUP_KEEP: must be 1 to 10000"))
	}
	if len(errs) > 0 {
		return fmt.Errorf("config: %w", errors.Join(errs...))
	}
	return nil
}

// parseKey decodes a 32-byte key from base64. The error names the variable, never the value.
func parseKey(name, value string) ([]byte, error) {
	k, err := base64.StdEncoding.DecodeString(strings.TrimSpace(value))
	if err != nil || len(k) != 32 {
		return nil, fmt.Errorf("%s: must be 32 random bytes, base64 (openssl rand -base64 32)", name)
	}
	return k, nil
}

// RequireBackup fails when `app backup` lacks its key or its directory, and returns the key.
func (c Config) RequireBackup() ([]byte, error) {
	if c.BackupDir == "" {
		return nil, errors.New("config: BACKUP_DIR is required: the directory (a mounted volume) backups are written to")
	}
	return c.BackupKeyBytes()
}

// BackupKeyBytes is BACKUP_KEY decoded, for `app backup` and `app restore`.
func (c Config) BackupKeyBytes() ([]byte, error) {
	if c.BackupKey == "" {
		return nil, errors.New("config: BACKUP_KEY is required: this install's backup key, from its Secret")
	}
	k, err := parseKey("BACKUP_KEY", c.BackupKey)
	if err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	return k, nil
}

// DataKeys is DATA_KEY and DATA_KEYS_OLD decoded, for fieldcrypt.New(current, old...).
func (c Config) DataKeys() (current []byte, old [][]byte, err error) {
	if c.DataKey == "" {
		return nil, nil, errors.New("config: DATA_KEY is required to encrypt or decrypt a field")
	}
	if current, err = parseKey("DATA_KEY", c.DataKey); err != nil {
		return nil, nil, fmt.Errorf("config: %w", err)
	}
	for _, s := range clean(strings.Split(c.DataKeysOld, ",")) {
		k, err := parseKey("DATA_KEYS_OLD", s)
		if err != nil {
			return nil, nil, fmt.Errorf("config: %w", err)
		}
		old = append(old, k)
	}
	return current, old, nil
}

// RequireDatabase fails when a command that works as the database owner (`app migrate`,
// `app token`) has no DATABASE_URL.
func (c Config) RequireDatabase() error {
	if c.DatabaseURL == "" {
		return errors.New("config: DATABASE_URL is required")
	}
	return nil
}

// AllowedEmails is AUTH_ALLOWED_EMAILS split on commas.
func (c Config) AllowedEmails() []string {
	return clean(strings.Split(c.AuthAllowedEmails, ","))
}

// RequireServe fails when `app serve` lacks its two database roles or an auth mode, or the mode
// lacks what it needs.
func (c Config) RequireServe() error {
	var errs []error
	if c.ReaderDatabaseURL == "" || c.WriterDatabaseURL == "" {
		errs = append(errs, errors.New("serve needs READER_DATABASE_URL (the reads) and WRITER_DATABASE_URL (the writes, sessions and token checks)"))
	}
	switch c.AuthMode {
	case "oidc":
		if c.OIDCClientID == "" || c.OIDCClientSecret == "" {
			errs = append(errs, errors.New("AUTH_MODE=oidc needs OIDC_CLIENT_ID and OIDC_CLIENT_SECRET"))
		}
		if !httpsOrLoopback(c.OIDCIssuerURL) {
			errs = append(errs, errors.New("OIDC_ISSUER_URL: an https URL"))
		}
		if u, err := url.Parse(c.OIDCRedirectURL); err != nil || !httpsOrLoopback(c.OIDCRedirectURL) || u.Path != "/auth/callback" {
			errs = append(errs, errors.New("OIDC_REDIRECT_URL: an https URL ending in /auth/callback"))
		}
		if len(c.AuthAllowedSubjects) == 0 && len(c.AllowedEmails()) == 0 {
			errs = append(errs, errors.New("AUTH_MODE=oidc needs AUTH_ALLOWED_SUBJECTS or AUTH_ALLOWED_EMAILS"))
		}
	case "proxy":
		if c.AuthProxyHeader == "" {
			errs = append(errs, errors.New("AUTH_MODE=proxy needs AUTH_PROXY_HEADER"))
		}
		if _, err := c.ProxyPrefixes(); err != nil || len(c.AuthProxyCIDRs) == 0 {
			errs = append(errs, errors.New("AUTH_MODE=proxy needs AUTH_PROXY_CIDRS: the proxy's addresses, as CIDRs, none wider than /16 (IPv4) or /48 (IPv6)"))
		}
	case "none":
	case "":
		errs = append(errs, errors.New("AUTH_MODE is required: oidc, proxy or none (none allows reads by anyone who can reach the server, and no writes)"))
	default:
		errs = append(errs, errors.New("AUTH_MODE: oidc, proxy or none"))
	}
	if len(errs) > 0 {
		return fmt.Errorf("config: %w", errors.Join(errs...))
	}
	return nil
}

// ProxyPrefixes parses AUTH_PROXY_CIDRS. A range wider than /16 (IPv4) or /48 (IPv6) is refused:
// the header must be believed from the proxy, not from a whole network.
func (c Config) ProxyPrefixes() ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, s := range c.AuthProxyCIDRs {
		p, err := netip.ParsePrefix(s)
		if err != nil {
			return nil, errors.New("AUTH_PROXY_CIDRS: not a CIDR")
		}
		if (p.Addr().Is4() && p.Bits() < 16) || (!p.Addr().Is4() && p.Bits() < 48) {
			return nil, errors.New("AUTH_PROXY_CIDRS: a range is too wide")
		}
		out = append(out, p.Masked())
	}
	return out, nil
}

// httpsOrLoopback: an https URL with a host and no credentials, or http to this machine (a
// provider run locally for development).
func httpsOrLoopback(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.User != nil {
		return false
	}
	if u.Scheme == "https" {
		return true
	}
	return u.Scheme == "http" && isLocalHost(u.Hostname())
}

// checkDatabaseTLS refuses a database connection that could be read or redirected on the way: to
// any host but this machine it must be TLS that verifies the server's certificate (sslmode
// verify-full or verify-ca). libpq's default (prefer) and require encrypt without checking who
// answers, so they are refused too.
func checkDatabaseTLS(dsn string) error {
	if dsn == "" {
		return nil
	}
	pc, err := pgconn.ParseConfig(dsn)
	if err != nil {
		return errors.New("not a valid PostgreSQL URL or DSN")
	}
	hosts := []*pgconn.FallbackConfig{{Host: pc.Host, Port: pc.Port, TLSConfig: pc.TLSConfig}}
	hosts = append(hosts, pc.Fallbacks...)
	for _, h := range hosts {
		if isLocalHost(h.Host) {
			continue
		}
		// pgx verifies the certificate itself for verify-ca (VerifyPeerCertificate), and leaves it
		// to crypto/tls for verify-full; require sets neither.
		if h.TLSConfig == nil || (h.TLSConfig.InsecureSkipVerify && h.TLSConfig.VerifyPeerCertificate == nil) {
			return errors.New("a host that is not local needs sslmode=verify-full (or verify-ca): TLS with the server's certificate checked")
		}
	}
	return nil
}

// isLocalHost reports whether host is exactly localhost, a loopback IP or a Unix socket directory.
func isLocalHost(host string) bool {
	if strings.HasPrefix(host, "/") || strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// TestDatabaseURL is the admin URL of a disposable PostgreSQL server for integration tests.
func TestDatabaseURL() string { return os.Getenv("TEST_DATABASE_URL") }

// InCI reports whether tests run in CI, where a missing test database is a failure, not a skip.
func InCI() bool { return os.Getenv("CI") == "true" }
