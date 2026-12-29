// Package config loads and validates the static M0/M1 gateway configuration.
package config

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"gopkg.in/yaml.v3"
)

const MaxConfigBytes = 128 * 1024

type Server struct {
	Listen           string   `yaml:"listen"`
	TLSCert          string   `yaml:"tls_cert"`
	TLSKey           string   `yaml:"tls_key"`
	TrustedProxies   []string `yaml:"trusted_proxies"`
	PairTTL          int      `yaml:"pair_code_ttl_sec"`
	TokenTTL         int      `yaml:"token_ttl_sec"`
	IdempotencyTTL   int      `yaml:"idempotency_ttl_sec"`
	StaleAfter       int      `yaml:"stale_after_sec"`
	DashboardTimeout int      `yaml:"dashboard_timeout_ms"`
	ItemTimeout      int      `yaml:"item_timeout_ms"`
}
type HA struct {
	BaseURL   string `yaml:"base_url"`
	TokenFile string `yaml:"token_file"`
}
type Mail163 struct {
	Enabled         bool   `yaml:"enabled,omitempty"`
	Username        string `yaml:"username,omitempty"`
	PasswordFile    string `yaml:"password_file,omitempty"`
	IMAPAddr        string `yaml:"imap_addr,omitempty"`
	PollIntervalSec int    `yaml:"poll_interval_sec,omitempty"`
}
type Item struct {
	ID        string `yaml:"id"`
	Type      string `yaml:"type"`
	Title     string `yaml:"title"`
	Icon      string `yaml:"icon"`
	Risk      string `yaml:"risk"`
	EntityID  string `yaml:"entity_id"`
	Provider  string `yaml:"provider"`
	MountPath string `yaml:"mount_path"`
	MAC       string `yaml:"mac"`
	Broadcast string `yaml:"broadcast"`
	ProbeAddr string `yaml:"probe_addr"`
}
type Group struct {
	ID    string `yaml:"id"`
	Title string `yaml:"title"`
	Items []Item `yaml:"items"`
}
type Config struct {
	SchemaVersion int     `yaml:"schema_version"`
	Server        Server  `yaml:"server"`
	HA            HA      `yaml:"ha"`
	Mail163       Mail163 `yaml:"mail163,omitempty"`
	Groups        []Group `yaml:"groups"`
}

var idRE = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,47}$`)
var mountRE = regexp.MustCompile("^/vol[1-9][0-9]*$")
var entityRE = regexp.MustCompile(`^[a-z_]+\.[a-z0-9_]+$`)
var emailRE = regexp.MustCompile(`^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$`)
var icons = map[string]bool{"": true, "light": true, "switch": true, "scene": true, "temp": true, "humidity": true, "sensor": true, "cpu": true, "mem": true, "disk": true, "server": true, "power": true}

func Load(path string) (Config, error) {
	var c Config
	f, err := os.Open(path)
	if err != nil {
		return c, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, MaxConfigBytes+1))
	if err != nil {
		return c, err
	}
	if len(b) > MaxConfigBytes || !utf8.Valid(b) {
		return c, errors.New("invalid config size or encoding")
	}
	return Parse(b)
}
func Parse(b []byte) (Config, error) {
	var c Config
	if len(b) > MaxConfigBytes || !utf8.Valid(b) {
		return c, errors.New("invalid config size or encoding")
	}
	d := yaml.NewDecoder(bytes.NewReader(b))
	d.KnownFields(true)
	if err := d.Decode(&c); err != nil {
		return c, fmt.Errorf("invalid config: %w", err)
	}
	var extra any
	if err := d.Decode(&extra); err != io.EOF {
		return c, errors.New("exactly one YAML document required")
	}
	return c, c.Validate()
}
func in(v, min, max int) bool { return v >= min && v <= max }
func titleOK(v string) bool {
	return strings.TrimSpace(v) != "" && utf8.RuneCountInString(v) <= 24 && !strings.ContainsAny(v, "\r\n\t")
}
func validPort(port string) bool { n, e := strconv.Atoi(port); return e == nil && in(n, 1, 65535) }
func validListenPort(port string) (int, bool) {
	n, e := strconv.Atoi(port)
	return n, e == nil && in(n, 1024, 65535)
}

// Port extracts and validates the unprivileged forwarding port configured in Listen.
func (s Server) Port() (int, error) {
	_, port, err := net.SplitHostPort(s.Listen)
	if err != nil {
		return 0, errors.New("listen must include a valid port")
	}
	n, ok := validListenPort(port)
	if !ok {
		return 0, errors.New("listen port must be between 1024 and 65535")
	}
	return n, nil
}

// ValidateHAOrigin permits verified HTTPS or plain HTTP to a literal
// RFC1918/ULA (or loopback) address only, never a DNS name or public HTTP.
// A fixed address avoids DNS rebinding on the unencrypted HA hop.
func ValidateHAOrigin(origin string) error {
	u, e := url.Parse(origin)
	if e != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.RawPath != "" || (u.Path != "" && u.Path != "/") || (u.Port() != "" && !validPort(u.Port())) || strings.HasSuffix(u.Host, ":") {
		return errors.New("HA URL must be HTTP(S) origin without path or credentials")
	}
	if u.Scheme == "http" {
		ip, e := netip.ParseAddr(u.Hostname())
		if e != nil || ip.Zone() != "" || !(ip.Unmap().IsPrivate() || ip.Unmap().IsLoopback()) {
			return errors.New("HA HTTP requires a literal private IP (or loopback); public addresses require HTTPS")
		}
	}
	return nil
}
func (c Config) Validate() error {
	s := c.Server
	if c.SchemaVersion != 1 {
		return errors.New("unsupported schema_version")
	}
	host, port, err := net.SplitHostPort(s.Listen)
	if err != nil {
		return errors.New("listen must be a port or private/loopback IP and port")
	}
	if _, ok := validListenPort(port); !ok {
		return errors.New("listen port must be between 1024 and 65535")
	}
	if host != "" {
		addr, e := netip.ParseAddr(host)
		if e != nil || addr.Zone() != "" || !(addr.IsUnspecified() || addr.IsLoopback() || addr.IsPrivate()) {
			return errors.New("listen must be a port or private/loopback IP and port")
		}
	}
	if (s.TLSCert == "") != (s.TLSKey == "") {
		return errors.New("both TLS paths required")
	}
	for _, v := range s.TrustedProxies {
		prefix, e := netip.ParsePrefix(v)
		if e != nil || prefix.Bits() != prefix.Addr().BitLen() || !(prefix.Addr().IsPrivate() || prefix.Addr().IsLoopback()) {
			return errors.New("proxy must be one explicit private or loopback IP CIDR")
		}
	}
	if !in(s.PairTTL, 30, 300) || !in(s.TokenTTL, 3600, 31536000) || !in(s.IdempotencyTTL, 86400, 604800) || !in(s.StaleAfter, 10, 300) || !in(s.ItemTimeout, 100, 5000) || !in(s.DashboardTimeout, s.ItemTimeout, 10000) {
		return errors.New("server limits out of range")
	}
	if c.HA.BaseURL != "" {
		if e := ValidateHAOrigin(c.HA.BaseURL); e != nil {
			return e
		}
		if c.HA.TokenFile == "" || filepath.Base(c.HA.TokenFile) != c.HA.TokenFile || c.HA.TokenFile == "." || c.HA.TokenFile == ".." {
			return errors.New("HA token_file must be a local filename")
		}
	} else if c.HA.TokenFile != "" {
		return errors.New("HA token_file requires base_url")
	}
	if err := validateMail163(c.Mail163); err != nil {
		return err
	}
	if len(c.Groups) == 0 || len(c.Groups) > 16 {
		return errors.New("group count out of range")
	}
	seen := map[string]bool{}
	total := 0
	for _, g := range c.Groups {
		if !idRE.MatchString(g.ID) || seen[g.ID] || !titleOK(g.Title) || len(g.Items) == 0 {
			return errors.New("invalid group")
		}
		seen[g.ID] = true
		for _, it := range g.Items {
			total++
			if !idRE.MatchString(it.ID) || seen[it.ID] || !titleOK(it.Title) || !icons[it.Icon] {
				return fmt.Errorf("invalid item %q", it.ID)
			}
			seen[it.ID] = true
			if err := validateItem(it); err != nil {
				return fmt.Errorf("item %q: %w", it.ID, err)
			}
		}
	}
	if total > 64 {
		return errors.New("too many items")
	}
	return nil
}
func validateMail163(m Mail163) error {
	if m.PollIntervalSec != 0 && !in(m.PollIntervalSec, 60, 3600) {
		return errors.New("mail163 poll_interval_sec out of range")
	}
	if m.IMAPAddr != "" {
		host, port, err := net.SplitHostPort(m.IMAPAddr)
		if err != nil || strings.TrimSpace(host) == "" || !validPort(port) || strings.ContainsAny(host, "\r\n\t ") {
			return errors.New("mail163 imap_addr must be host:port")
		}
	}
	if m.PasswordFile != "" {
		if filepath.Base(m.PasswordFile) != m.PasswordFile || m.PasswordFile == "." || m.PasswordFile == ".." {
			return errors.New("mail163 password_file must be a local filename")
		}
	}
	if m.Username != "" {
		if len(m.Username) > 128 || !emailRE.MatchString(m.Username) {
			return errors.New("mail163 username must be a valid email address")
		}
	}
	if m.Enabled {
		if m.Username == "" || m.PasswordFile == "" {
			return errors.New("mail163 requires username and password_file when enabled")
		}
	}
	return nil
}
func validateItem(it Item) error {
	entityOK := entityRE.MatchString(it.EntityID)
	domain := strings.SplitN(it.EntityID, ".", 2)[0]
	switch it.Type {
	case "ha_switch":
		if !entityOK || (domain != "light" && domain != "switch") || (it.Risk != "low" && it.Risk != "medium") {
			return errors.New("invalid switch")
		}
	case "ha_scene":
		if !entityOK || domain != "scene" || it.Risk != "medium" {
			return errors.New("scene requires medium risk")
		}
	case "ha_state":
		if !entityOK || !(domain == "sensor" || domain == "binary_sensor" || domain == "light" || domain == "switch") || it.Risk != "readonly" {
			return errors.New("invalid read-only entity")
		}
	case "metric_readonly":
		if it.Risk != "readonly" || it.EntityID != "" {
			return errors.New("invalid metric")
		}
		switch it.Provider {
		case "cpu_percent", "mem_percent", "gateway_status":
			if it.MountPath != "" {
				return errors.New("unexpected mount_path")
			}
		case "disk_usage":
			if !mountRE.MatchString(it.MountPath) || filepath.Clean(it.MountPath) != it.MountPath {
				return errors.New("invalid mount_path")
			}
		default:
			return errors.New("unknown metric provider")
		}
	case "wol":
		mac, e := net.ParseMAC(it.MAC)
		if e != nil || len(mac) != 6 || it.Risk != "medium" || it.EntityID != "" {
			return errors.New("invalid WOL target")
		}
		ip, e := netip.ParseAddr(it.Broadcast)
		if e != nil || !ip.Is4() || (!ip.IsPrivate() && ip.String() != "255.255.255.255") {
			return errors.New("WOL requires a fixed private IPv4 broadcast")
		}
		if it.ProbeAddr != "" {
			host, p, e := net.SplitHostPort(it.ProbeAddr)
			ip, ie := netip.ParseAddr(host)
			if e != nil || ie != nil || !ip.Is4() || !ip.IsPrivate() || !validPort(p) {
				return errors.New("invalid fixed probe address")
			}
		}
	default:
		return errors.New("unsupported item type")
	}
	if it.Type != "metric_readonly" && (it.Provider != "" || it.MountPath != "") {
		return errors.New("unexpected metric fields")
	}
	if it.Type != "wol" && (it.MAC != "" || it.Broadcast != "" || it.ProbeAddr != "") {
		return errors.New("unexpected WOL fields")
	}
	return nil
}
func (c Config) Find(id string) (Item, bool) {
	for _, g := range c.Groups {
		for _, it := range g.Items {
			if it.ID == id {
				return it, true
			}
		}
	}
	return Item{}, false
}
func digest(v any) string {
	b, _ := json.Marshal(v)
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}
func (c Config) Hash() string { return digest(c) }

// Capability binds authorization to the actual target, type and risk, not UI labels.
func (it Item) Capability() string {
	return digest([]string{it.ID, it.Type, it.Risk, it.EntityID, it.Provider, it.MountPath, it.MAC, it.Broadcast, it.ProbeAddr})
}
func (it Item) Target() string {
	if it.EntityID != "" {
		return it.EntityID
	}
	if it.Type == "wol" {
		return strings.ToLower(it.MAC)
	}
	return it.ID
}
func (s Server) ProxyAllowed(ip netip.Addr) bool {
	for _, p := range s.TrustedProxies {
		n, e := netip.ParsePrefix(p)
		if e == nil && n.Contains(ip) {
			return true
		}
	}
	return false
}

// GrantFor binds HA authorizations to the configured HA origin as well as
// the target. Repointing a gateway to another HA instance requires approval.
func (c Config) GrantFor(it Item) string {
	if it.EntityID != "" {
		return digest([]string{it.Capability(), c.HA.BaseURL})
	}
	return it.Capability()
}
