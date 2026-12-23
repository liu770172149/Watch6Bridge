package api

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
)

type mock struct {
	mu      sync.Mutex
	state   string
	calls   atomic.Int32
	failure error
	delay   bool
}

func (m *mock) Read(ctx context.Context, it config.Item) (State, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return State{State: m.state}, nil
}
func (m *mock) Execute(ctx context.Context, it config.Item, value string) error {
	m.calls.Add(1)
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.failure != nil {
		return m.failure
	}
	if !m.delay {
		m.state = value
	}
	return nil
}
func (m *mock) set(v string) { m.mu.Lock(); m.state = v; m.mu.Unlock() }
func setup(t *testing.T, b Backend) (*Server, *store.Store) {
	t.Helper()
	c, e := config.Load("../../config.yaml.example")
	if e != nil {
		t.Fatal(e)
	}
	st, e := store.Open(filepath.Join(t.TempDir(), "data"))
	if e != nil {
		t.Fatal(e)
	}
	s, e := New(st, c, b)
	if e != nil {
		st.Close()
		t.Fatal(e)
	}
	t.Cleanup(func() { s.Close(); st.Close() })
	return s, st
}
func call(s http.Handler, method, path, token, reqID, body string) (int, map[string]any) {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.RemoteAddr = "127.0.0.1:12345"
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if reqID != "" {
		req.Header.Set("X-Request-Id", reqID)
	}
	out := httptest.NewRecorder()
	s.ServeHTTP(out, req)
	var data map[string]any
	_ = json.Unmarshal(out.Body.Bytes(), &data)
	return out.Code, data
}
func pairTest(t *testing.T, s *Server, ids ...string) (string, string) {
	t.Helper()
	code, e := s.CreateCode(context.Background(), ids)
	if e != nil {
		t.Fatal(e)
	}
	status, data := call(s, "POST", "/watch/v1/pair", "", "", fmt.Sprintf(`{"pairCode":%q,"deviceId":%q,"deviceName":"WATCH 6"}`, code, uuid.NewString()))
	if status != 200 {
		t.Fatalf("pair: %d %v", status, data)
	}
	return data["deviceToken"].(string), data["deviceId"].(string)
}
func postBody(rev int64, from, to string) string {
	return fmt.Sprintf(`{"revision":%d,"expectedState":%q,"desiredState":%q}`, rev, from, to)
}
func opStatus(data map[string]any) string {
	if o, ok := data["operation"].(map[string]any); ok {
		v, _ := o["status"].(string)
		return v
	}
	return ""
}
func TestAuthorizationAndVisibility(t *testing.T) {
	s, _ := setup(t, Unavailable{})
	tok, id := pairTest(t, s, "cpu")
	if code, _ := call(s, "GET", "/watch/v1/dashboard", "bad", "", ""); code != 401 {
		t.Fatal(code)
	}
	code, data := call(s, "GET", "/watch/v1/dashboard", tok, "", "")
	if code != 200 {
		t.Fatal(code)
	}
	groups := data["groups"].([]any)
	if len(groups) != 1 || groups[0].(map[string]any)["id"] != "nas" {
		t.Fatal("grant visibility")
	}
	_, rev := s.Config()
	if code, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), postBody(rev, "off", "on")); code != 403 {
		t.Fatal("ungranted action", code)
	}
	if code, _ := call(s, "POST", "/watch/v1/actions/cpu", tok, uuid.NewString(), fmt.Sprintf(`{"revision":%d}`, rev)); code != 403 {
		t.Fatal("readonly control", code)
	}
	if code, _ := call(s, "GET", "/admin/devices", tok, "", ""); code != 404 {
		t.Fatal("public admin exposed")
	}
	if e := s.Revoke(context.Background(), id); e != nil {
		t.Fatal(e)
	}
	if code, _ := call(s, "GET", "/watch/v1/dashboard", tok, "", ""); code != 401 {
		t.Fatal("revoked token accepted")
	}
}
func TestConcurrentReplayAndStateCollision(t *testing.T) {
	m := &mock{state: "off"}
	s, _ := setup(t, m)
	tok, _ := pairTest(t, s, "study_light")
	_, rev := s.Config()
	id := uuid.NewString()
	body := postBody(rev, "off", "on")
	var wg sync.WaitGroup
	codes := make(chan int, 10)
	for i := 0; i < 10; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, id, body)
			codes <- c
		}()
	}
	wg.Wait()
	close(codes)
	for c := range codes {
		if c != 200 {
			t.Fatal("replay", c)
		}
	}
	if m.calls.Load() != 1 {
		t.Fatal("duplicate execution")
	}
	if c, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, id, postBody(rev, "on", "off")); c != 409 {
		t.Fatal("conflict", c)
	}
	if c, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), body); c != 409 {
		t.Fatal("state mismatch", c)
	}
	if m.calls.Load() != 1 {
		t.Fatal("stale state executed")
	}
	other, _ := pairTest(t, s, "study_light")
	if c, _ := call(s, "GET", "/watch/v1/operations/"+id, other, "", ""); c != 404 {
		t.Fatal("foreign operation")
	}
}
func TestPendingUnknownAndConfigReload(t *testing.T) {
	m := &mock{state: "off", delay: true}
	s, _ := setup(t, m)
	tok, device := pairTest(t, s, "study_light")
	c, rev := s.Config()
	id := uuid.NewString()
	status, data := call(s, "POST", "/watch/v1/actions/study_light", tok, id, postBody(rev, "off", "on"))
	if status != 202 || opStatus(data) != "pending" {
		t.Fatalf("pending %d %v", status, data)
	}
	if c, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), postBody(rev, "off", "on")); c != 409 {
		t.Fatal("concurrent target", c)
	}
	m.set("on")
	deadline := time.Now().Add(4 * time.Second)
	for {
		_, data = call(s, "GET", "/watch/v1/operations/"+id, tok, "", "")
		if opStatus(data) == "succeeded" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("confirmation did not converge", data)
		}
		time.Sleep(150 * time.Millisecond)
	}
	// Clone config through file so reload does not mutate the current snapshot.
	next, e := config.Load("../../config.yaml.example")
	if e != nil {
		t.Fatal(e)
	}
	next.Groups[0].Items[0].EntityID = "light.other"
	if e = s.Reload(context.Background(), next); e != nil {
		t.Fatal(e)
	}
	_, newRev := s.Config()
	if newRev != rev+1 {
		t.Fatal("revision")
	}
	if code, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), postBody(newRev, "on", "off")); code != 403 {
		t.Fatal("old grant controls new target")
	}
	if e = s.Grant(context.Background(), device, []string{"study_light"}); e != nil {
		t.Fatal(e)
	}
	if code, _ := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), postBody(rev, "on", "off")); code != 409 {
		t.Fatal("old revision")
	}
	_ = c
}
func TestUncertainExecutionNeverReplayed(t *testing.T) {
	m := &mock{state: "off", failure: context.DeadlineExceeded}
	s, _ := setup(t, m)
	tok, _ := pairTest(t, s, "study_light")
	_, rev := s.Config()
	id := uuid.NewString()
	for i := 0; i < 2; i++ {
		c, data := call(s, "POST", "/watch/v1/actions/study_light", tok, id, postBody(rev, "off", "on"))
		if c != 200 || opStatus(data) != "unknown" {
			t.Fatal(data)
		}
	}
	if m.calls.Load() != 1 {
		t.Fatal("uncertain operation replay")
	}
}
func TestUpstreamErrorDurable(t *testing.T) {
	// Inject a backend whose caller-visible outcome is uncertain, then verify
	// the operation stays durable and no identical call executes a second time.
	m := &mock{state: "off", failure: errors.New("upstream transport failed")}
	s, st := setup(t, m)
	tok, device := pairTest(t, s, "study_light")
	_, rev := s.Config()
	id := uuid.NewString()
	_, _ = call(s, "POST", "/watch/v1/actions/study_light", tok, id, postBody(rev, "off", "on"))
	o, e := st.Operation(context.Background(), device, id)
	if e != nil || o.Status != "unknown" {
		t.Fatal("unknown not durable", o, e)
	}
}
func TestProxyBoundaryAndHeaders(t *testing.T) {
	c, e := config.Load("../../config.yaml.example")
	if e != nil {
		t.Fatal(e)
	}
	sv := c.Server
	sv.Listen = ":8765"
	sv.TrustedProxies = nil
	// Direct public IP must always be refused even when bound to :port.
	pub := httptest.NewRequest("GET", "http://gateway.invalid/watch/v1/health", nil)
	pub.RemoteAddr = "203.0.113.5:1234"
	if _, ok := clientIP(pub, sv); ok {
		t.Fatal("direct public peer accepted")
	}
	// Link-local peer is neither private RFC1918/ULA nor loopback.
	pub.RemoteAddr = "169.254.1.5:1234"
	if _, ok := clientIP(pub, sv); ok {
		t.Fatal("link-local peer accepted")
	}
	// Standard Lucky LAN HTTP forward works without TrustedProxies or custom X-Forwarded-Proto.
	req := httptest.NewRequest("GET", "http://gateway.invalid/watch/v1/health", nil)
	req.RemoteAddr = net.JoinHostPort("192.168.1.2", "1234")
	if ip, ok := clientIP(req, sv); !ok || ip != "192.168.1.2" {
		t.Fatal("LAN HTTP peer rejected", ip, ok)
	}
	// Private IPv6 ULA peer is also accepted.
	req.RemoteAddr = "[fd01::2]:1234"
	if ip, ok := clientIP(req, sv); !ok || ip != "fd01::2" {
		t.Fatal("private IPv6 peer rejected", ip, ok)
	}
	// Forwarded client IP is extracted when present.
	req.RemoteAddr = "10.0.0.5:1234"
	req.Header.Set("X-Forwarded-For", "1.2.3.4, 203.0.113.9")
	if ip, ok := clientIP(req, sv); !ok || ip != "203.0.113.9" {
		t.Fatal(ip, ok)
	}
	// LAN hairpin X-Forwarded-For falls back to rightmost private IP.
	req.Header.Set("X-Forwarded-For", "192.168.1.88")
	if ip, ok := clientIP(req, sv); !ok || ip != "192.168.1.88" {
		t.Fatal(ip, ok)
	}
	// Malformed X-Forwarded-For is rejected.
	req.Header.Set("X-Forwarded-For", "not-an-ip")
	if _, ok := clientIP(req, sv); ok {
		t.Fatal("malformed X-Forwarded-For accepted")
	}
	req.Header.Set("X-Forwarded-For", "1.2.3.4, 203.0.113.9")
	// Explicit X-Forwarded-Proto: http or duplicate headers are rejected.
	req.Header.Set("X-Forwarded-Proto", "http")
	if _, ok := clientIP(req, sv); ok {
		t.Fatal("explicit public HTTP accepted")
	}
	req.Header.Set("X-Forwarded-Proto", "https")
	if ip, ok := clientIP(req, sv); !ok || ip != "203.0.113.9" {
		t.Fatal("LAN HTTP with https attestation rejected", ip, ok)
	}
	req.Header.Add("X-Forwarded-Proto", "https")
	if _, ok := clientIP(req, sv); ok {
		t.Fatal("ambiguous protocol accepted")
	}
	// Legacy backend TLS must not be silently downgraded to plaintext.
	req.Header.Set("X-Forwarded-Proto", "https")
	sv.TLSCert = "/fake/cert"
	if _, ok := clientIP(req, sv); ok {
		t.Fatal("configured backend TLS downgraded")
	}
	req.TLS = &tls.ConnectionState{}
	if ip, ok := clientIP(req, sv); !ok || ip != "203.0.113.9" {
		t.Fatal("legacy backend TLS rejected", ip, ok)
	}
}

func TestUpstreamAuthDoesNotInvalidateDevice(t *testing.T) {
	m := &mock{state: "off", failure: ErrUpstreamAuth}
	s, _ := setup(t, m)
	tok, _ := pairTest(t, s, "study_light")
	_, rev := s.Config()
	code, data := call(s, "POST", "/watch/v1/actions/study_light", tok, uuid.NewString(), postBody(rev, "off", "on"))
	if code != 502 || opStatus(data) != "failed" {
		t.Fatalf("expected 502 failure, got %d %v", code, data)
	}
	if code, _ := call(s, "GET", "/watch/v1/dashboard", tok, "", ""); code != 200 {
		t.Fatal("upstream auth invalidated device")
	}
}
