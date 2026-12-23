package config

import (
	"strings"
	"testing"
)

func sample(t *testing.T) Config {
	t.Helper()
	c, e := Load("../../config.yaml.example")
	if e != nil {
		t.Fatal(e)
	}
	return c
}
func TestConfigSafety(t *testing.T) {
	cases := []struct {
		name string
		edit func(*Config)
	}{
		{"public IP bind", func(c *Config) { c.Server.Listen = "8.8.8.8:8765" }},
		{"privileged port", func(c *Config) { c.Server.Listen = ":80" }},
		{"zero port", func(c *Config) { c.Server.Listen = ":0" }},
		{"overflow port", func(c *Config) { c.Server.Listen = ":65536" }},
		{"hostname listen", func(c *Config) { c.Server.Listen = "example.com:8765" }},
		{"wildcard proxy", func(c *Config) { c.Server.TrustedProxies = []string{"192.168.1.0/24"} }},
		{"public proxy", func(c *Config) { c.Server.TrustedProxies = []string{"8.8.8.8/32"} }},
		{"high risk", func(c *Config) { c.Groups[0].Items[0].Risk = "high" }},
		{"wrong service", func(c *Config) { c.Groups[0].Items[0].EntityID = "lock.front" }},
		{"duplicate item", func(c *Config) { c.Groups[1].Items[0].ID = c.Groups[0].Items[0].ID }},
		{"arbitrary command", func(c *Config) { c.Groups[0].Items[0].Type = "shell" }},
		{"WOL public", func(c *Config) { c.Groups[1].Items[1].Broadcast = "8.8.8.8" }},
		{"probe DNS", func(c *Config) { c.Groups[1].Items[1].ProbeAddr = "example.com:80" }},
		{"HA HTTP hostname", func(c *Config) { c.HA.BaseURL = "http://example.invalid" }},
		{"HA public IPv4 HTTP", func(c *Config) { c.HA.BaseURL = "http://8.8.8.8:8123" }},
		{"HA public IPv6 HTTP", func(c *Config) { c.HA.BaseURL = "http://[2001:4860:4860::8888]:8123" }},
		{"HA link-local HTTP", func(c *Config) { c.HA.BaseURL = "http://169.254.169.254" }},
		{"HA invalid port", func(c *Config) { c.HA.BaseURL = "http://192.168.1.1:65536" }},
		{"token path escape", func(c *Config) { c.HA.TokenFile = "../token" }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c := sample(t)
			tc.edit(&c)
			if c.Validate() == nil {
				t.Fatal("unsafe configuration accepted")
			}
		})
	}
	c := sample(t)
	for _, listen := range []string{":8765", ":18765", "0.0.0.0:8765", "[::]:8765", "127.0.0.1:8765", "192.168.1.10:8765"} {
		c.Server.Listen = listen
		c.Server.TrustedProxies = nil
		if e := c.Validate(); e != nil {
			t.Fatalf("listen %q rejected: %v", listen, e)
		}
	}
	if p, e := c.Server.Port(); e != nil || p != 8765 {
		t.Fatalf("unexpected port: %d %v", p, e)
	}
	c.Server.TLSCert = "/etc/watch/cert.pem"
	c.Server.TLSKey = "/etc/watch/key.pem"
	c.Server.TrustedProxies = []string{"192.168.1.2/32"}
	if e := c.Validate(); e != nil {
		t.Fatal(e)
	}
	c.Server.TLSCert = ""
	c.Server.TLSKey = ""
	c.HA.BaseURL = "http://192.168.1.20:8123"
	if e := c.Validate(); e != nil {
		t.Fatal("LAN HTTP should be accepted", e)
	}
	c.HA.BaseURL = "http://[fd01::1234]:8123"
	if e := c.Validate(); e != nil {
		t.Fatal("private IPv6 HTTP should be accepted", e)
	}
}
func TestStrictYAML(t *testing.T) {
	if _, e := Parse([]byte("schema_version: 1\nunknown: yes")); e == nil {
		t.Fatal("unknown field accepted")
	}
	if _, e := Parse([]byte(strings.Repeat("a", MaxConfigBytes+1))); e == nil {
		t.Fatal("oversized accepted")
	}
}
func TestCapability(t *testing.T) {
	it := sample(t).Groups[0].Items[0]
	h := it.Capability()
	it.Title = "new title"
	if h != it.Capability() {
		t.Fatal("visual change lost grant")
	}
	it.EntityID = "light.other"
	if h == it.Capability() {
		t.Fatal("grant survived changed target")
	}
}
