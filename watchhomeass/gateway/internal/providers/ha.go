package providers

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unicode"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

var entityPattern = regexp.MustCompile(`^[a-z_]+\.[a-z0-9_]+$`)

type HAClient struct {
	base      string
	tokenPath string
	client    *http.Client
	transport *http.Transport
}

func NewHAClient(c config.HA, dir string) (*HAClient, error) {
	u, e := url.Parse(c.BaseURL)
	if e != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return nil, errors.New("invalid HA HTTPS origin")
	}
	if c.TokenFile == "" || filepath.Base(c.TokenFile) != c.TokenFile || c.TokenFile == "." || c.TokenFile == ".." {
		return nil, errors.New("invalid token filename")
	}
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.Proxy = nil // configured HA origin must not be sent through an implicit system proxy.
	t.MaxIdleConnsPerHost = 4
	t.ResponseHeaderTimeout = 3 * time.Second
	t.TLSHandshakeTimeout = 3 * time.Second
	h := &HAClient{base: strings.TrimSuffix(c.BaseURL, "/"), tokenPath: filepath.Join(dir, c.TokenFile), transport: t}
	h.client = &http.Client{Transport: t, Timeout: 5 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("HA redirect refused") }}
	return h, nil
}
func (h *HAClient) Close() { h.transport.CloseIdleConnections() }
func loadToken(path string) (string, error) {
	// Config filename is fixed and protected. Do not follow an attacker-controlled symlink.
	f, e := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if e != nil {
		return "", api.ErrUpstreamAuth
	}
	defer f.Close()
	st, e := f.Stat()
	if e != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Size() > 4096 {
		return "", api.ErrUpstreamAuth
	}
	b, e := io.ReadAll(io.LimitReader(f, 4097))
	if e != nil || len(b) > 4096 {
		return "", api.ErrUpstreamAuth
	}
	defer clear(b)
	token := strings.TrimSpace(string(b))
	if token == "" || strings.IndexFunc(token, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
		return "", api.ErrUpstreamAuth
	}
	return token, nil
}
func (h *HAClient) request(ctx context.Context, method, path string, body []byte) (*http.Response, error) {
	token, e := loadToken(h.tokenPath)
	if e != nil {
		return nil, e
	}
	req, e := http.NewRequestWithContext(ctx, method, h.base+path, bytes.NewReader(body))
	if e != nil {
		return nil, api.ErrRejected
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/json")
	if method == "POST" {
		req.Header.Set("Content-Type", "application/json")
	}
	r, e := h.client.Do(req)
	if e != nil {
		return nil, errors.New("HA transport failed")
	}
	if r.StatusCode == 401 || r.StatusCode == 403 {
		r.Body.Close()
		return nil, api.ErrUpstreamAuth
	}
	if r.StatusCode < 200 || r.StatusCode >= 300 {
		r.Body.Close()
		if r.StatusCode >= 400 && r.StatusCode < 500 {
			return nil, api.ErrRejected
		}
		return nil, errors.New("HA upstream result unknown")
	}
	return r, nil
}
func validDomain(it config.Item) bool {
	if !entityPattern.MatchString(it.EntityID) {
		return false
	}
	d := strings.SplitN(it.EntityID, ".", 2)[0]
	switch it.Type {
	case "ha_switch":
		return d == "light" || d == "switch"
	case "ha_scene":
		return d == "scene"
	case "ha_state":
		return d == "light" || d == "switch" || d == "sensor" || d == "binary_sensor"
	}
	return false
}
func bounded(s string, max int) string {
	var out strings.Builder
	n := 0
	for _, r := range s {
		if unicode.IsControl(r) {
			continue
		}
		if n >= max {
			break
		}
		out.WriteRune(r)
		n++
	}
	return out.String()
}
func (h *HAClient) Read(ctx context.Context, it config.Item) (api.State, error) {
	if !validDomain(it) {
		return api.State{}, api.ErrRejected
	}
	r, e := h.request(ctx, "GET", "/api/states/"+url.PathEscape(it.EntityID), nil)
	if e != nil {
		return api.State{}, e
	}
	defer r.Body.Close()
	data, e := io.ReadAll(io.LimitReader(r.Body, 128*1024+1))
	if e != nil || len(data) > 128*1024 {
		return api.State{}, errors.New("HA state response invalid")
	}
	var v struct {
		State      string `json:"state"`
		Attributes struct {
			Unit string `json:"unit_of_measurement"`
		} `json:"attributes"`
	}
	if json.Unmarshal(data, &v) != nil || v.State == "" || v.State == "unavailable" || (v.State == "unknown" && it.Type != "ha_scene") {
		return api.State{}, api.ErrUnavailable
	}
	if it.Type == "ha_scene" && v.State == "unknown" {
		return api.State{State: "idle", Subtitle: "可触发"}, nil
	}
	if it.Type == "ha_switch" && v.State != "on" && v.State != "off" {
		return api.State{}, api.ErrUnavailable
	}
	return api.State{State: bounded(v.State, 64), Subtitle: bounded(v.Attributes.Unit, 24)}, nil
}
func (h *HAClient) Execute(ctx context.Context, it config.Item, desired string) error {
	if !validDomain(it) {
		return api.ErrRejected
	}
	d := strings.SplitN(it.EntityID, ".", 2)[0]
	service := ""
	switch it.Type {
	case "ha_switch":
		if desired == "on" {
			service = "turn_on"
		} else if desired == "off" {
			service = "turn_off"
		} else {
			return api.ErrRejected
		}
	case "ha_scene":
		if desired != "" || it.Risk != "medium" {
			return api.ErrRejected
		}
		service = "turn_on"
	default:
		return api.ErrRejected
	}
	body, _ := json.Marshal(map[string]string{"entity_id": it.EntityID})
	r, e := h.request(ctx, "POST", "/api/services/"+d+"/"+service, body)
	if e != nil {
		return e
	}
	// A successful HTTP response only acknowledges service execution.
	// The API state machine performs explicit switch readback.
	r.Body.Close()
	return nil
}

// Probe verifies the configured token and HTTPS origin without changing HA.
func (h *HAClient) Probe(ctx context.Context) error {
	r, e := h.request(ctx, "GET", "/api/", nil)
	if e != nil {
		return e
	}
	defer r.Body.Close()
	return nil
}
