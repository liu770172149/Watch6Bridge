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
	"sort"
	"strings"
	"syscall"
	"time"
	"unicode"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

var entityPattern = regexp.MustCompile(`^[a-z_]+\.[a-z0-9_]+$`)

const (
	maxHAStatesBytes = 16 * 1024 * 1024
	maxHAEntities    = 2000
)

type HAEntity struct {
	EntityID      string   `json:"entityId"`
	Domain        string   `json:"domain"`
	DomainLabel   string   `json:"domainLabel"`
	FriendlyName  string   `json:"friendlyName"`
	State         string   `json:"state"`
	StateLabel    string   `json:"stateLabel"`
	Unit          string   `json:"unit,omitempty"`
	DeviceClass   string   `json:"deviceClass,omitempty"`
	ClassLabel    string   `json:"classLabel,omitempty"`
	Available     bool     `json:"available"`
	ItemTypes     []string `json:"itemTypes"`
	SuggestedIcon string   `json:"suggestedIcon"`
	Description   string   `json:"description"`
}

var domainLabels = map[string]string{
	"light":         "灯光",
	"switch":        "开关",
	"scene":         "场景",
	"sensor":        "传感器",
	"binary_sensor": "状态传感器",
}

var deviceClassLabels = map[string]string{
	"temperature":     "温度",
	"humidity":        "湿度",
	"battery":         "电量",
	"power":           "功率",
	"energy":          "能耗",
	"voltage":         "电压",
	"current":         "电流",
	"illuminance":     "光照",
	"pm25":            "PM2.5",
	"pm10":            "PM10",
	"co2":             "二氧化碳",
	"pressure":        "气压",
	"signal_strength": "信号强度",
	"duration":        "时长",
	"data_size":       "数据大小",
	"door":            "门",
	"window":          "窗户",
	"garage_door":     "车库门",
	"opening":         "开合",
	"motion":          "人体移动",
	"occupancy":       "有人状态",
	"presence":        "在家状态",
	"moisture":        "漏水/潮湿",
	"smoke":           "烟雾",
	"gas":             "燃气",
	"safety":          "安全",
	"problem":         "故障",
	"connectivity":    "连接状态",
	"plug":            "插座",
	"outlet":          "插座",
	"light":           "光线",
	"power_factor":    "功率因数",
	"running":         "运行状态",
	"vibration":       "震动",
	"sound":           "声音",
	"heat":            "高温",
	"cold":            "低温",
}

type HAClient struct {
	base      string
	tokenPath string
	client    *http.Client
	transport *http.Transport
}

func NewHAClient(c config.HA, dir string) (*HAClient, error) {
	if e := config.ValidateHAOrigin(c.BaseURL); e != nil {
		return nil, e
	}
	if c.TokenFile == "" || filepath.Base(c.TokenFile) != c.TokenFile || c.TokenFile == "." || c.TokenFile == ".." {
		return nil, errors.New("invalid token filename")
	}
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.Proxy = nil // configured HA origin must not be sent through an implicit system proxy.
	t.MaxIdleConnsPerHost = 4
	t.ResponseHeaderTimeout = 8 * time.Second
	t.TLSHandshakeTimeout = 3 * time.Second
	h := &HAClient{base: strings.TrimSuffix(c.BaseURL, "/"), tokenPath: filepath.Join(dir, c.TokenFile), transport: t}
	h.client = &http.Client{Transport: t, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("HA redirect refused") }}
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
func itemTypesForDomain(domain string) []string {
	switch domain {
	case "light", "switch":
		return []string{"ha_switch", "ha_state"}
	case "scene":
		return []string{"ha_scene"}
	case "sensor", "binary_sensor":
		return []string{"ha_state"}
	default:
		return nil
	}
}
func suggestedIcon(domain, class string) string {
	switch domain {
	case "light":
		return "light"
	case "switch":
		if class == "outlet" || class == "plug" {
			return "power"
		}
		return "switch"
	case "scene":
		return "scene"
	case "sensor", "binary_sensor":
		switch class {
		case "temperature":
			return "temp"
		case "humidity":
			return "humidity"
		case "power", "energy", "battery":
			return "power"
		default:
			return "sensor"
		}
	default:
		return ""
	}
}
func haStateLabel(domain, state, unit string) string {
	switch state {
	case "unavailable":
		return "不可用"
	case "unknown", "":
		if domain == "scene" {
			return "可触发"
		}
		return "未知"
	case "on":
		return "开启"
	case "off":
		return "关闭"
	default:
		if unit != "" {
			return state + " " + unit
		}
		return state
	}
}
func haDescription(domain, domainLabel, classLabel, stateLabel string) string {
	kind := domainLabel
	if classLabel != "" {
		if domain == "sensor" || domain == "binary_sensor" {
			kind = classLabel + domainLabel
		} else {
			kind = domainLabel + "（" + classLabel + "）"
		}
	}
	switch domain {
	case "scene":
		return kind + " · 触发类场景（手表端长按确认）"
	case "sensor":
		return kind + " · 当前读数：" + stateLabel
	default:
		return kind + " · 当前状态：" + stateLabel
	}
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

// Probe verifies the configured token and fixed HTTP(S) origin without changing HA.
func (h *HAClient) Probe(ctx context.Context) error {
	r, e := h.request(ctx, "GET", "/api/", nil)
	if e != nil {
		return e
	}
	defer r.Body.Close()
	return nil
}

// ListEntities fetches all supported V1 entities from Home Assistant with
// bounded streaming decode and Chinese display metadata for the admin UI.
func (h *HAClient) ListEntities(ctx context.Context) ([]HAEntity, error) {
	r, e := h.request(ctx, "GET", "/api/states", nil)
	if e != nil {
		return nil, e
	}
	defer r.Body.Close()
	dec := json.NewDecoder(io.LimitReader(r.Body, maxHAStatesBytes+1))
	tok, e := dec.Token()
	if e != nil {
		return nil, errors.New("HA states response invalid")
	}
	if delim, ok := tok.(json.Delim); !ok || delim != '[' {
		return nil, errors.New("HA states response invalid")
	}
	out := make([]HAEntity, 0, 32)
	for dec.More() {
		var raw struct {
			EntityID   string `json:"entity_id"`
			State      string `json:"state"`
			Attributes struct {
				FriendlyName string `json:"friendly_name"`
				Unit         string `json:"unit_of_measurement"`
				DeviceClass  string `json:"device_class"`
			} `json:"attributes"`
		}
		if e := dec.Decode(&raw); e != nil {
			return nil, errors.New("HA states response invalid")
		}
		if !entityPattern.MatchString(raw.EntityID) {
			continue
		}
		domain := strings.SplitN(raw.EntityID, ".", 2)[0]
		itemTypes := itemTypesForDomain(domain)
		if len(itemTypes) == 0 {
			continue
		}
		if len(out) >= maxHAEntities {
			continue
		}
		state := bounded(strings.TrimSpace(raw.State), 64)
		unit := bounded(strings.TrimSpace(raw.Attributes.Unit), 24)
		class := bounded(strings.TrimSpace(raw.Attributes.DeviceClass), 32)
		friendly := bounded(strings.TrimSpace(raw.Attributes.FriendlyName), 64)
		if friendly == "" {
			friendly = raw.EntityID
		}
		domainLabel := domainLabels[domain]
		classLabel := deviceClassLabels[class]
		stateLabel := haStateLabel(domain, state, unit)
		out = append(out, HAEntity{
			EntityID:      raw.EntityID,
			Domain:        domain,
			DomainLabel:   domainLabel,
			FriendlyName:  friendly,
			State:         state,
			StateLabel:    stateLabel,
			Unit:          unit,
			DeviceClass:   class,
			ClassLabel:    classLabel,
			Available:     state != "unavailable",
			ItemTypes:     itemTypes,
			SuggestedIcon: suggestedIcon(domain, class),
			Description:   haDescription(domain, domainLabel, classLabel, stateLabel),
		})
	}
	if _, e := dec.Token(); e != nil {
		return nil, errors.New("HA states response invalid")
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Available != out[j].Available {
			return out[i].Available
		}
		if out[i].Domain != out[j].Domain {
			return out[i].Domain < out[j].Domain
		}
		ai, aj := strings.ToLower(out[i].FriendlyName), strings.ToLower(out[j].FriendlyName)
		if ai != aj {
			return ai < aj
		}
		return out[i].EntityID < out[j].EntityID
	})
	return out, nil
}
