package providers

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

func testHA(t *testing.T, handler http.Handler) (*HAClient, string) {
	t.Helper()
	sv := httptest.NewTLSServer(handler)
	t.Cleanup(sv.Close)
	dir := t.TempDir()
	token := filepath.Join(dir, "ha-token")
	if e := os.WriteFile(token, []byte("fixture-token\n"), 0600); e != nil {
		t.Fatal(e)
	}
	h, e := NewHAClient(config.HA{BaseURL: sv.URL, TokenFile: "ha-token"}, dir)
	if e != nil {
		t.Fatal(e)
	}
	// Trust only the httptest certificate via its transport. Preserve our
	// redirect policy; production never bypasses TLS verification.
	h.transport.CloseIdleConnections()
	h.client.Transport = sv.Client().Transport
	t.Cleanup(h.Close)
	return h, token
}
func TestHAReadAndSwitch(t *testing.T) {
	var posted atomic.Value
	posted.Store("")
	h, _ := testHA(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer fixture-token" {
			t.Error("wrong bearer")
			w.WriteHeader(401)
			return
		}
		switch r.URL.Path {
		case "/api/states/light.study":
			if r.Method != "GET" {
				t.Error("method")
			}
			w.Write([]byte(`{"state":"on","attributes":{"unit_of_measurement":"","other":"ignore"}}`))
		case "/api/services/light/turn_off":
			if r.Method != "POST" {
				t.Error("method")
			}
			var b map[string]string
			_ = json.NewDecoder(r.Body).Decode(&b)
			posted.Store(b["entity_id"])
			w.Write([]byte("[]"))
		default:
			t.Error("wrong path", r.URL.Path)
			w.WriteHeader(404)
		}
	}))
	item := config.Item{Type: "ha_switch", EntityID: "light.study", Risk: "low"}
	state, e := h.Read(context.Background(), item)
	if e != nil || state.State != "on" {
		t.Fatal(state, e)
	}
	if e = h.Execute(context.Background(), item, "off"); e != nil || posted.Load() != "light.study" {
		t.Fatal(posted.Load(), e)
	}
	item.EntityID = "lock.front"
	if e = h.Execute(context.Background(), item, "off"); !errors.Is(e, api.ErrRejected) {
		t.Fatal("unallowlisted domain")
	}
}
func TestHAErrorsAndRedirect(t *testing.T) {
	var targetCalls atomic.Int32
	target := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { targetCalls.Add(1); w.WriteHeader(200) }))
	defer target.Close()
	var status atomic.Int32
	status.Store(401)
	h, token := testHA(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if status.Load() == 302 {
			http.Redirect(w, r, target.URL, 302)
			return
		}
		w.WriteHeader(int(status.Load()))
	}))
	it := config.Item{Type: "ha_switch", EntityID: "light.study", Risk: "low"}
	if _, e := h.Read(context.Background(), it); !errors.Is(e, api.ErrUpstreamAuth) {
		t.Fatal(e)
	}
	status.Store(302)
	if e := h.Execute(context.Background(), it, "off"); e == nil || targetCalls.Load() != 0 {
		t.Fatal("redirect followed")
	}
	status.Store(503)
	if e := h.Execute(context.Background(), it, "off"); e == nil || errors.Is(e, api.ErrRejected) {
		t.Fatal("ambiguous 5xx treated as explicit refusal")
	}
	if e := os.Chmod(token, 0644); e != nil {
		t.Fatal(e)
	}
	if _, e := h.Read(context.Background(), it); !errors.Is(e, api.ErrUpstreamAuth) {
		t.Fatal("unsafe token readable")
	}
}
func TestHAUnavailableAndScene(t *testing.T) {
	h, _ := testHA(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/services/scene/turn_on" && r.Method == "POST" {
			w.Write([]byte("[]"))
			return
		}
		w.Write([]byte(`{"state":"unavailable"}`))
	}))
	s := config.Item{Type: "ha_scene", EntityID: "scene.sleep", Risk: "medium"}
	if e := h.Execute(context.Background(), s, ""); e != nil {
		t.Fatal(e)
	}
	if _, e := h.Read(context.Background(), s); !errors.Is(e, api.ErrUnavailable) {
		t.Fatal(e)
	}
	s.Risk = "low"
	if e := h.Execute(context.Background(), s, ""); !errors.Is(e, api.ErrRejected) {
		t.Fatal("low risk scene accepted")
	}
}
func TestHAOriginValidation(t *testing.T) {
	for _, u := range []string{"http://test.invalid", "http://8.8.8.8:8123", "http://169.254.169.254", "http://[2001:4860:4860::8888]:8123", "http://192.168.1.1:0", "http://user:pass@192.168.1.1", "https://user:password@test.invalid", "https://test.invalid/path", "https://test.invalid?x=1"} {
		if h, e := NewHAClient(config.HA{BaseURL: u, TokenFile: "ha-token"}, t.TempDir()); e == nil {
			h.Close()
			t.Fatal("accepted", u)
		}
	}
}
func TestHALocalHTTP(t *testing.T) {
	var seen atomic.Int32
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { seen.Add(100); w.WriteHeader(200) }))
	defer target.Close()
	sv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer fixture-token" {
			t.Error("wrong token")
			w.WriteHeader(401)
			return
		}
		seen.Add(1)
		switch r.URL.Path {
		case "/api/":
			w.Write([]byte(`{"message":"API running."}`))
		case "/api/states/light.study":
			w.Write([]byte(`{"state":"on","attributes":{}}`))
		case "/api/services/light/turn_off":
			http.Redirect(w, r, target.URL, http.StatusTemporaryRedirect)
		default:
			w.WriteHeader(404)
		}
	}))
	defer sv.Close()
	dir := t.TempDir()
	if e := os.WriteFile(filepath.Join(dir, "ha-token"), []byte("fixture-token"), 0600); e != nil {
		t.Fatal(e)
	}
	h, e := NewHAClient(config.HA{BaseURL: sv.URL, TokenFile: "ha-token"}, dir)
	if e != nil {
		t.Fatal(e)
	}
	defer h.Close()
	if e = h.Probe(context.Background()); e != nil {
		t.Fatal(e)
	}
	it := config.Item{Type: "ha_switch", EntityID: "light.study", Risk: "low"}
	if state, e := h.Read(context.Background(), it); e != nil || state.State != "on" {
		t.Fatal(state, e)
	}
	if e = h.Execute(context.Background(), it, "off"); e == nil || seen.Load() != 3 {
		t.Fatal("redirect followed or missing request", seen.Load(), e)
	}
}
func TestMetricsParsers(t *testing.T) {
	a, e := cpuParse([]byte("cpu 10 0 10 80 0 0 0 0 50 0\n"))
	if e != nil {
		t.Fatal(e)
	}
	b, e := cpuParse([]byte("cpu 20 0 20 160 0 0 0 0 90 0\n"))
	if e != nil {
		t.Fatal(e)
	}
	if v, e := cpuPercent(a, b); e != nil || v != 20 {
		t.Fatal(v, e)
	}
	if _, e := cpuPercent(b, a); e == nil {
		t.Fatal("counter reset accepted")
	}
	if v, e := memoryPercent([]byte("MemTotal: 1000 kB\nMemAvailable: 300 kB\n")); e != nil || v != 70 {
		t.Fatal(v, e)
	}
	if _, e := memoryPercent([]byte("MemTotal: 1000 kB")); e == nil {
		t.Fatal("unknown available accepted")
	}
	if mounted("/vol1", []byte("1 2 0:1 / /vol10 rw - btrfs /dev/test rw")) {
		t.Fatal("wrong mount matched")
	}
	if !mounted("/vol1", []byte("1 2 0:1 / /vol1 rw - btrfs /dev/test rw")) {
		t.Fatal("mount not matched")
	}
	if _, e := diskUsage("/etc"); !errors.Is(e, api.ErrRejected) {
		t.Fatal("arbitrary path accepted")
	}
}
func TestWOLFixedPacketAndProbe(t *testing.T) {
	sends := 0
	w := &WOL{send: func(_ context.Context, addr string, p []byte) error {
		sends++
		if addr != "192.168.1.255:9" || len(p) != 102 || !bytes.Equal(p[:6], bytes.Repeat([]byte{255}, 6)) || !bytes.Equal(p[6:], bytes.Repeat([]byte{170, 187, 204, 221, 238, 255}, 16)) {
			t.Fatal("incorrect WOL packet")
		}
		return nil
	}, probe: func(_ context.Context, addr string) bool { return strings.HasSuffix(addr, ":3389") }}
	it := config.Item{Type: "wol", Risk: "medium", MAC: "AA:BB:CC:DD:EE:FF", Broadcast: "192.168.1.255", ProbeAddr: "192.168.1.10:3389"}
	if e := w.Send(context.Background(), it); e != nil || sends != 1 {
		t.Fatal(sends, e)
	}
	state, e := w.Read(context.Background(), it)
	if e != nil || state.State != "reachable" {
		t.Fatal(state, e)
	}
	it.ProbeAddr = "192.168.1.10:22"
	state, e = w.Read(context.Background(), it)
	if e != nil || state.State != "unknown" {
		t.Fatal(state, e)
	}
	it.Broadcast = "8.8.8.8"
	if e = w.Send(context.Background(), it); !errors.Is(e, api.ErrRejected) || sends != 1 {
		t.Fatal("arbitrary public destination")
	}
}
func TestNoHAConfiguredDoesNotBreakLocal(t *testing.T) {
	b, e := New(config.Config{}, t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	defer b.Close()
	if _, e = b.Read(context.Background(), config.Item{Type: "ha_state", EntityID: "sensor.temp"}); !errors.Is(e, api.ErrUnavailable) {
		t.Fatal(e)
	}
	v, e := b.Read(context.Background(), config.Item{Type: "metric_readonly", Risk: "readonly", Provider: "gateway_status"})
	if e != nil || v.State != "running" {
		t.Fatal(v, e)
	}
}

func TestLocalTCPReachability(t *testing.T) {
	l, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		t.Fatal(e)
	}
	defer l.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if !probeTCP(ctx, l.Addr().String()) {
		t.Fatal("loopback listener unreachable")
	}
}
func TestHAListEntitiesFilteringSortingAndChineseLabels(t *testing.T) {
	h, _ := testHA(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/states" || r.Method != "GET" {
			w.WriteHeader(404)
			return
		}
		w.Write([]byte(`[
			{"entity_id":"lock.front_door","state":"locked","attributes":{"friendly_name":"前门锁"}},
			{"entity_id":"climate.living","state":"cool","attributes":{"friendly_name":"客厅空调"}},
			{"entity_id":"light.offline_lamp","state":"unavailable","attributes":{"friendly_name":"离线台灯"}},
			{"entity_id":"sensor.room_temp","state":"24.5","attributes":{"friendly_name":"客厅温度","device_class":"temperature","unit_of_measurement":"°C"}},
			{"entity_id":"light.study","state":"off","attributes":{"friendly_name":"书房灯"}},
			{"entity_id":"switch.desk_plug","state":"on","attributes":{"friendly_name":"书桌插座","device_class":"outlet"}},
			{"entity_id":"scene.sleep","state":"unknown","attributes":{"friendly_name":"睡眠模式"}},
			{"entity_id":"binary_sensor.front_door","state":"off","attributes":{"friendly_name":"入户门","device_class":"door"}}
		]`))
	}))
	list, e := h.ListEntities(context.Background())
	if e != nil {
		t.Fatal(e)
	}
	if len(list) != 6 {
		t.Fatalf("expected 6 supported entities, got %d: %+v", len(list), list)
	}
	if list[len(list)-1].EntityID != "light.offline_lamp" || list[len(list)-1].Available || list[len(list)-1].StateLabel != "不可用" {
		t.Fatalf("unavailable entity should sort last with Chinese label: %+v", list[len(list)-1])
	}
	byID := map[string]HAEntity{}
	for _, it := range list {
		byID[it.EntityID] = it
	}
	if _, ok := byID["lock.front_door"]; ok {
		t.Fatal("unsupported lock domain leaked")
	}
	if _, ok := byID["climate.living"]; ok {
		t.Fatal("unsupported climate domain leaked")
	}
	if temp := byID["sensor.room_temp"]; temp.SuggestedIcon != "temp" || temp.ClassLabel != "温度" || !strings.Contains(temp.Description, "24.5 °C") {
		t.Fatalf("unexpected temp entity: %+v", temp)
	}
	if plug := byID["switch.desk_plug"]; plug.SuggestedIcon != "power" || plug.StateLabel != "开启" || !strings.Contains(plug.Description, "插座") {
		t.Fatalf("unexpected switch entity: %+v", plug)
	}
	if sc := byID["scene.sleep"]; sc.SuggestedIcon != "scene" || sc.StateLabel != "可触发" || len(sc.ItemTypes) != 1 || sc.ItemTypes[0] != "ha_scene" {
		t.Fatalf("unexpected scene entity: %+v", sc)
	}
	if door := byID["binary_sensor.front_door"]; door.ClassLabel != "门" || door.DomainLabel != "状态传感器" {
		t.Fatalf("unexpected binary sensor: %+v", door)
	}
}
