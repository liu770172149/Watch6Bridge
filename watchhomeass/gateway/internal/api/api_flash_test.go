package api_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/google/uuid"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
)

func testFlashConfig() config.Config {
	return config.Config{
		SchemaVersion: 1,
		Server: config.Server{
			Listen:           "127.0.0.1:8765",
			PairTTL:          120,
			TokenTTL:         86400,
			IdempotencyTTL:   86400,
			StaleAfter:       30,
			DashboardTimeout: 3000,
			ItemTimeout:      1500,
		},
		Groups: []config.Group{
			{
				ID:    "nas",
				Title: "飞牛",
				Items: []config.Item{
					{ID: "gw_ok", Type: "metric_readonly", Provider: "gateway_status", Risk: "readonly", Title: "网关"},
				},
			},
		},
	}
}

func doJSON(t *testing.T, h http.Handler, method, path, token string, payload any, version ...string) *httptest.ResponseRecorder {
	t.Helper()
	var body []byte
	if payload != nil {
		var err error
		body, err = json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
	}
	req := httptest.NewRequest(method, path, bytes.NewReader(body))
	req.RemoteAddr = "127.0.0.1:54321"
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if len(version) > 0 {
		req.Header.Set("X-Flash-Version", version[0])
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestFlashCardsAndRoleIsolation(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()

	srv, err := api.New(st, testFlashConfig(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.Close()

	// 1. Pair a phone role device (no HA/WOL item grants required).
	phoneCode, err := srv.CreateCodeWithRole(context.Background(), store.RolePhone, nil)
	if err != nil {
		t.Fatalf("create phone code failed: %v", err)
	}
	if _, _, err := st.PairForRole(context.Background(), phoneCode, uuid.NewString(), "watch", 3600, time.Now(), "watch"); err == nil {
		t.Fatal("wrong role must not consume the phone code")
	}
	rec := doJSON(t, srv, "POST", "/watch/v1/pair", "", map[string]any{
		"pairCode":   phoneCode,
		"deviceId":   uuid.NewString(),
		"deviceName": "OnePlus 12",
	})
	if rec.Code != 200 {
		t.Fatalf("phone pair failed: %d %s", rec.Code, rec.Body.String())
	}
	var phonePair struct {
		DeviceID    string `json:"deviceId"`
		DeviceToken string `json:"deviceToken"`
		Role        string `json:"role"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &phonePair); err != nil || phonePair.Role != store.RolePhone {
		t.Fatalf("unexpected phone pair response: %s", rec.Body.String())
	}

	// Admin Grant must refuse assigning HA/WOL item grants to a phone-role device.
	if err := srv.Grant(context.Background(), phonePair.DeviceID, []string{"gw_ok"}); err == nil {
		t.Fatal("expected Grant to reject phone-role device")
	}

	// Phone must be forbidden from dashboard and actions.
	if r := doJSON(t, srv, "GET", "/watch/v1/dashboard", phonePair.DeviceToken, nil); r.Code != 403 {
		t.Fatalf("expected 403 for phone dashboard, got %d", r.Code)
	}
	if r := doJSON(t, srv, "POST", "/watch/v1/actions/gw_ok", phonePair.DeviceToken, map[string]any{"revision": 1}); r.Code != 403 {
		t.Fatalf("expected 403 for phone action, got %d", r.Code)
	}

	// 2. Pair a watch role device.
	watchCode, err := srv.CreateCodeWithRole(context.Background(), store.RoleWatch, []string{"gw_ok"})
	if err != nil {
		t.Fatalf("create watch code failed: %v", err)
	}
	rec = doJSON(t, srv, "POST", "/watch/v1/pair", "", map[string]any{
		"pairCode":   watchCode,
		"deviceId":   uuid.NewString(),
		"deviceName": "WATCH 6",
	})
	if rec.Code != 200 {
		t.Fatalf("watch pair failed: %d %s", rec.Code, rec.Body.String())
	}
	var watchPair struct {
		DeviceToken string `json:"deviceToken"`
		Role        string `json:"role"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &watchPair); err != nil || watchPair.Role != store.RoleWatch {
		t.Fatalf("unexpected watch pair response: %s", rec.Body.String())
	}

	// Watch cannot POST flash cards.
	if r := doJSON(t, srv, "POST", "/watch/v1/cards", watchPair.DeviceToken, map[string]any{
		"category":    "parcel",
		"title":       "菜鸟驿站",
		"primaryCode": "12-3-4567",
	}); r.Code != 403 {
		t.Fatalf("expected 403 for watch POST card, got %d", r.Code)
	}

	// 3. Phone creates a full train card, then receives a gate-only push (without route/seat) for same dedupeKey.
	r1 := doJSON(t, srv, "POST", "/watch/v1/cards", phonePair.DeviceToken, map[string]any{
		"dedupeKey":   "train:2026-12-30:G1234",
		"category":    "train",
		"title":       "G1234 上海→杭州",
		"primaryCode": "05车08F",
		"detail":      "12-30 14:20开",
		"source":      "phone_auto",
		"ttlSec":      7200,
	})
	if r1.Code != 200 {
		t.Fatalf("phone create card failed: %d %s", r1.Code, r1.Body.String())
	}
	r2 := doJSON(t, srv, "POST", "/watch/v1/cards", phonePair.DeviceToken, map[string]any{
		"dedupeKey":   "train:2026-12-30:G1234",
		"category":    "train",
		"title":       "G1234 列车",
		"primaryCode": "检票口A3",
		"detail":      "检票口A3",
		"source":      "phone_auto",
		"ttlSec":      7200,
	})
	if r2.Code != 200 {
		t.Fatalf("phone dedupe update failed: %d %s", r2.Code, r2.Body.String())
	}

	// 4. Watch dashboard returns merged single flash card preserving route and seat.
	dashRec := doJSON(t, srv, "GET", "/watch/v1/dashboard", watchPair.DeviceToken, nil)
	if dashRec.Code != 200 {
		t.Fatalf("watch dashboard failed: %d %s", dashRec.Code, dashRec.Body.String())
	}
	var dash struct {
		FlashCards []struct {
			Version     string `json:"version"`
			ID          string `json:"id"`
			Title       string `json:"title"`
			PrimaryCode string `json:"primaryCode"`
			Detail      string `json:"detail"`
		} `json:"flashCards"`
	}
	if err := json.Unmarshal(dashRec.Body.Bytes(), &dash); err != nil {
		t.Fatal(err)
	}
	if len(dash.FlashCards) != 1 || dash.FlashCards[0].Title != "G1234 上海→杭州" || dash.FlashCards[0].PrimaryCode != "05车08F" || dash.FlashCards[0].Detail != "12-30 14:20开 · 检票口A3" {
		t.Fatalf("unexpected dashboard flashCards: %+v", dash.FlashCards)
	}

	if err := st.DeleteCardVersion(context.Background(), dash.FlashCards[0].ID, "watch", "obsolete"); err != store.ErrConflict {
		t.Fatalf("stale version must not delete: %v", err)
	}

	// 5. Watch deletes the flash card and dashboard becomes empty.
	path := "/watch/v1/cards/" + dash.FlashCards[0].ID
	if r := doJSON(t, srv, "DELETE", path, phonePair.DeviceToken, nil); r.Code != 409 {
		t.Fatal("unversioned phone deletion accepted")
	}
	if r := doJSON(t, srv, "DELETE", path, phonePair.DeviceToken, nil, "old"); r.Code != 409 {
		t.Fatal("outdated phone deletion accepted")
	}
	admin := srv.AdminHandler("")
	adminPath := "/admin/cards/" + dash.FlashCards[0].ID
	for _, version := range []string{"", "obsolete"} {
		if r := doJSON(t, admin, "DELETE", adminPath, "", map[string]string{"version": version}); r.Code != 409 {
			t.Fatalf("admin deletion without current version: %d", r.Code)
		}
	}
	delRec := doJSON(t, srv, "DELETE", path, watchPair.DeviceToken, nil, dash.FlashCards[0].Version)
	if delRec.Code != 200 {
		t.Fatalf("watch delete card failed: %d %s", delRec.Code, delRec.Body.String())
	}
	dashRec2 := doJSON(t, srv, "GET", "/watch/v1/dashboard", watchPair.DeviceToken, nil)
	if err := json.Unmarshal(dashRec2.Body.Bytes(), &dash); err != nil || len(dash.FlashCards) != 0 {
		t.Fatalf("expected empty flashCards after delete, got %+v", dash.FlashCards)
	}
	_ = time.Now()
}
