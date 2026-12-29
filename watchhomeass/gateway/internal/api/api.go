// Package api implements the V1 device contract. Providers are injected; M0
// deliberately has no real device-control adapter.
package api

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
)

var ErrUnavailable = errors.New("provider unavailable")
var ErrRejected = errors.New("upstream explicitly rejected action")
var ErrUpstreamAuth = errors.New("upstream authentication failed")

type State struct {
	State    string `json:"state"`
	Subtitle string `json:"subtitle"`
}
type Backend interface {
	Read(context.Context, config.Item) (State, error)
	Execute(context.Context, config.Item, string) error // nil means accepted, not physical completion.
}
type Unavailable struct{}

func (Unavailable) Read(context.Context, config.Item) (State, error)   { return State{}, ErrUnavailable }
func (Unavailable) Execute(context.Context, config.Item, string) error { return ErrUnavailable }

type window struct {
	minute int64
	count  int
}
type limiter struct {
	mu      sync.Mutex
	windows map[string]window
}

func (l *limiter) Allow(key string, limit int, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	minute := now.Unix() / 60
	if l.windows == nil {
		l.windows = map[string]window{}
	}
	if len(l.windows) >= 4096 {
		for k, v := range l.windows {
			if v.minute != minute {
				delete(l.windows, k)
			}
		}
		if _, ok := l.windows[key]; !ok && len(l.windows) >= 4096 {
			return false
		}
	}
	w := l.windows[key]
	if w.minute != minute {
		w = window{minute: minute}
	}
	if w.count >= limit {
		return false
	}
	w.count++
	l.windows[key] = w
	return true
}

type MailSyncer interface {
	SyncStatus() any
	TriggerSync(context.Context) (any, error)
}

type Server struct {
	store      *store.Store
	backend    Backend
	mailSyncer MailSyncer
	cfgMu      sync.RWMutex
	cfg        config.Config
	revision   int64
	mutation   sync.Mutex        // serializes dispatch/reload/revocation; no DB transaction held over network.
	active     map[string]string // physical target -> request ID while outcome is pending.
	limiter    limiter
	ctx        context.Context
	cancel     context.CancelFunc
	workers    sync.WaitGroup
}

func New(s *store.Store, c config.Config, b Backend) (*Server, error) {
	if e := c.Validate(); e != nil {
		return nil, e
	}
	if b == nil {
		b = Unavailable{}
	}
	rev, e := s.Revision(context.Background(), c.Hash())
	if e != nil {
		return nil, e
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Server{store: s, backend: b, cfg: c, revision: rev, active: map[string]string{}, ctx: ctx, cancel: cancel}, nil
}
func (s *Server) SetMailSyncer(m MailSyncer) {
	s.mutation.Lock()
	s.mailSyncer = m
	s.mutation.Unlock()
}
func (s *Server) Close() { s.mutation.Lock(); s.cancel(); s.mutation.Unlock(); s.workers.Wait() }
func (s *Server) Config() (config.Config, int64) {
	s.cfgMu.RLock()
	defer s.cfgMu.RUnlock()
	return s.cfg, s.revision
}
func (s *Server) Reload(ctx context.Context, c config.Config) error {
	if e := c.Validate(); e != nil {
		return e
	}
	s.mutation.Lock()
	defer s.mutation.Unlock()
	old, _ := s.Config()
	// Listener and provider connection settings require service restart in M0.
	if old.Server.Listen != c.Server.Listen || old.Server.TLSCert != c.Server.TLSCert || old.Server.TLSKey != c.Server.TLSKey || old.HA != c.HA || old.Mail163 != c.Mail163 {
		return errors.New("listener/provider changes require restart")
	}
	rev, e := s.store.Revision(ctx, c.Hash())
	if e != nil {
		return e
	}
	s.cfgMu.Lock()
	s.cfg, s.revision = c, rev
	s.cfgMu.Unlock()
	return nil
}
func (s *Server) grants(ids []string) (store.Grants, error) {
	c, _ := s.Config()
	out := store.Grants{}
	if len(ids) == 0 || len(ids) > 64 {
		return nil, store.ErrForbidden
	}
	for _, id := range ids {
		it, ok := c.Find(id)
		if !ok {
			return nil, store.ErrForbidden
		}
		out[id] = c.GrantFor(it)
	}
	return out, nil
}
func (s *Server) CreateCode(ctx context.Context, ids []string) (string, error) {
	return s.CreateCodeWithRole(ctx, store.RoleWatch, ids)
}
func (s *Server) CreateCodeWithRole(ctx context.Context, role string, ids []string) (string, error) {
	s.mutation.Lock()
	defer s.mutation.Unlock()
	if !store.ValidRole(role) {
		return "", store.ErrForbidden
	}
	var g store.Grants
	if role == store.RoleWatch {
		var e error
		g, e = s.grants(ids)
		if e != nil {
			return "", e
		}
	} else {
		g = store.Grants{}
	}
	c, _ := s.Config()
	return s.store.CreateCodeWithRole(ctx, role, g, c.Server.PairTTL, time.Now())
}
func (s *Server) Grant(ctx context.Context, device string, ids []string) error {
	s.mutation.Lock()
	defer s.mutation.Unlock()
	g := store.Grants{}
	if len(ids) > 0 {
		var e error
		g, e = s.grants(ids)
		if e != nil {
			return e
		}
	}
	return s.store.Grant(ctx, device, g)
}
func (s *Server) Revoke(ctx context.Context, device string) error {
	s.mutation.Lock()
	defer s.mutation.Unlock()
	return s.store.Revoke(ctx, device, time.Now())
}
func (s *Server) Devices(ctx context.Context) ([]store.Device, error) { return s.store.Devices(ctx) }
func (s *Server) Cleanup(ctx context.Context) error                   { return s.store.Cleanup(ctx, time.Now()) }

type response map[string]any

func (s *Server) write(w http.ResponseWriter, status int, data response) {
	if data == nil {
		data = response{}
	}
	data["schemaVersion"] = 1
	data["gatewayId"] = s.store.GatewayID
	data["serverTime"] = time.Now().UTC().Format(time.RFC3339)
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(data)
}
func (s *Server) fail(w http.ResponseWriter, status int, code string) {
	s.write(w, status, response{"code": code})
}
func (s *Server) storeError(w http.ResponseWriter, e error) {
	switch {
	case errors.Is(e, store.ErrUnauthorized):
		s.fail(w, 401, "unauthorized")
	case errors.Is(e, store.ErrForbidden):
		s.fail(w, 403, "forbidden")
	case errors.Is(e, store.ErrConflict):
		s.fail(w, 409, "idempotency_conflict")
	case errors.Is(e, store.ErrNotFound):
		s.fail(w, 404, "not_found")
	case errors.Is(e, store.ErrPair):
		s.fail(w, 403, "pair_invalid_or_locked")
	case errors.Is(e, store.ErrInvalidCard):
		s.fail(w, 400, "invalid_flash_card")
	case errors.Is(e, store.ErrCardLimit):
		s.fail(w, 429, "flash_card_limit_reached")
	default:
		s.fail(w, 503, "storage_unavailable")
	}
}
func decode(w http.ResponseWriter, r *http.Request, out any) error {
	if !strings.HasPrefix(strings.ToLower(r.Header.Get("Content-Type")), "application/json") {
		return errors.New("JSON required")
	}
	r.Body = http.MaxBytesReader(w, r.Body, 16*1024)
	defer r.Body.Close()
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if e := d.Decode(out); e != nil {
		return e
	}
	var tail any
	if e := d.Decode(&tail); e != io.EOF {
		return errors.New("one JSON object required")
	}
	return nil
}
func uuidV4(v string) bool {
	id, e := uuid.Parse(v)
	return e == nil && id.Version() == 4 && id.String() == v
}
func clientIP(r *http.Request, sv config.Server) (string, bool) {
	host, _, e := net.SplitHostPort(r.RemoteAddr)
	if e != nil {
		return "", false
	}
	peer, e := netip.ParseAddr(host)
	if e != nil {
		return "", false
	}
	peer = peer.Unmap()
	// Accept only private LAN or loopback direct peers (such as Lucky on the LAN).
	if !peer.IsPrivate() && !peer.IsLoopback() {
		return "", false
	}
	if r.TLS == nil {
		if sv.TLSCert != "" {
			return "", false
		}
		proto := r.Header.Values("X-Forwarded-Proto")
		if len(proto) > 1 || (len(proto) == 1 && !strings.EqualFold(strings.TrimSpace(proto[0]), "https")) {
			return "", false
		}
	}
	xff := r.Header.Values("X-Forwarded-For")
	if len(xff) == 0 {
		return peer.String(), true
	}
	parts := strings.Split(strings.Join(xff, ","), ",")
	if len(parts) > 16 {
		return "", false
	}
	// Extract the rightmost public client IP for rate limiting when forwarded by
	// a LAN proxy; fall back to the rightmost valid IP for LAN hairpin traffic.
	var last netip.Addr
	for i := len(parts) - 1; i >= 0; i-- {
		ip, e := netip.ParseAddr(strings.TrimSpace(parts[i]))
		if e != nil {
			return "", false
		}
		ip = ip.Unmap()
		if !last.IsValid() {
			last = ip
		}
		if !ip.IsPrivate() && !ip.IsLoopback() {
			return ip.String(), true
		}
	}
	if last.IsValid() {
		return last.String(), true
	}
	return peer.String(), true
}
func (s *Server) authenticate(w http.ResponseWriter, r *http.Request) (store.Device, bool) {
	values := r.Header.Values("Authorization")
	if len(values) != 1 || !strings.HasPrefix(values[0], "Bearer ") {
		s.fail(w, 401, "unauthorized")
		return store.Device{}, false
	}
	d, e := s.store.Auth(r.Context(), strings.TrimPrefix(values[0], "Bearer "), time.Now())
	if e != nil {
		s.storeError(w, e)
		return d, false
	}
	if !s.limiter.Allow("device:"+d.ID, 120, time.Now()) {
		s.fail(w, 429, "rate_limited")
		return d, false
	}
	return d, true
}
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	c, _ := s.Config()
	ip, ok := clientIP(r, c.Server)
	if !ok {
		s.fail(w, 403, "proxy_required")
		return
	}
	if !s.limiter.Allow("all", 600, time.Now()) || !s.limiter.Allow("source:"+ip, 180, time.Now()) {
		s.fail(w, 429, "rate_limited")
		return
	}
	if r.URL.RawQuery != "" || r.URL.RawPath != "" || strings.Contains(r.URL.Path, "//") {
		s.fail(w, 404, "not_found")
		return
	}
	path := r.URL.Path
	switch {
	case path == "/watch/v1/health" && r.Method == http.MethodGet:
		if !s.limiter.Allow("health:"+ip, 30, time.Now()) {
			s.fail(w, 429, "rate_limited")
			return
		}
		s.write(w, 200, response{"ok": true})
		return
	case path == "/watch/v1/pair" && r.Method == http.MethodPost:
		if !s.limiter.Allow("pair-global", 10, time.Now()) || !s.limiter.Allow("pair-ip:"+ip, 5, time.Now()) {
			s.fail(w, 429, "rate_limited")
			return
		}
		s.pair(w, r)
		return
	case path == "/watch/v1/pair" && r.Method == http.MethodDelete:
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if e := s.Revoke(r.Context(), d.ID); e != nil {
			s.storeError(w, e)
			return
		}
		s.write(w, 200, response{"ok": true})
		return
	case path == "/watch/v1/dashboard" && r.Method == http.MethodGet:
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if d.Role != store.RoleWatch {
			s.fail(w, 403, "forbidden")
			return
		}
		s.dashboard(w, r, d)
		return
	case path == "/watch/v1/cards" && r.Method == http.MethodGet:
		_, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		s.listCards(w, r)
		return
	case path == "/watch/v1/cards" && r.Method == http.MethodPost:
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if d.Role != store.RolePhone {
			s.fail(w, 403, "forbidden")
			return
		}
		s.upsertCard(w, r, d)
		return
	case strings.HasPrefix(path, "/watch/v1/cards/") && r.Method == http.MethodDelete:
		id := strings.TrimPrefix(path, "/watch/v1/cards/")
		if !uuidV4(id) {
			s.fail(w, 404, "not_found")
			return
		}
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if r.Header.Get("X-Flash-Version") == "" {
			s.fail(w, 409, "card_changed")
			return
		}
		if e := s.store.DeleteCardVersion(r.Context(), id, d.ID, r.Header.Get("X-Flash-Version")); e != nil {
			if errors.Is(e, store.ErrConflict) {
				s.fail(w, 409, "card_changed")
				return
			}
			s.storeError(w, e)
			return
		}
		s.write(w, 200, response{"ok": true})
		return
	case strings.HasPrefix(path, "/watch/v1/actions/") && r.Method == http.MethodPost:
		id := strings.TrimPrefix(path, "/watch/v1/actions/")
		if id == "" || strings.Contains(id, "/") {
			s.fail(w, 404, "not_found")
			return
		}
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if d.Role != store.RoleWatch {
			s.fail(w, 403, "forbidden")
			return
		}
		s.action(w, r, d, id)
		return
	case strings.HasPrefix(path, "/watch/v1/operations/") && r.Method == http.MethodGet:
		request := strings.TrimPrefix(path, "/watch/v1/operations/")
		if !uuidV4(request) {
			s.fail(w, 404, "not_found")
			return
		}
		d, ok := s.authenticate(w, r)
		if !ok {
			return
		}
		if d.Role != store.RoleWatch {
			s.fail(w, 403, "forbidden")
			return
		}
		o, e := s.store.Operation(r.Context(), d.ID, request)
		if e != nil {
			s.storeError(w, e)
			return
		}
		s.write(w, 200, response{"operation": o})
		return
	default:
		s.fail(w, 404, "not_found")
	}
}
func (s *Server) pair(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PairCode string `json:"pairCode"`
		DeviceID string `json:"deviceId"`
		Name     string `json:"deviceName"`
	}
	if e := decode(w, r, &req); e != nil || len(req.PairCode) != 6 || !uuidV4(req.DeviceID) || strings.TrimSpace(req.Name) == "" || utf8.RuneCountInString(req.Name) > 32 || strings.ContainsAny(req.Name, "\r\n\t") {
		s.fail(w, 400, "invalid_pair_request")
		return
	}
	if _, e := strconv.Atoi(req.PairCode); e != nil {
		s.fail(w, 400, "invalid_pair_request")
		return
	}
	for _, ch := range req.PairCode {
		if ch < '0' || ch > '9' {
			s.fail(w, 400, "invalid_pair_request")
			return
		}
	}
	s.mutation.Lock()
	defer s.mutation.Unlock()
	c, rev := s.Config()
	d, token, e := s.store.PairForRole(r.Context(), req.PairCode, req.DeviceID, req.Name, c.Server.TokenTTL, time.Now(), r.Header.Get("X-Watch-Role"))
	if e != nil {
		s.storeError(w, e)
		return
	}
	s.write(w, 200, response{"deviceId": d.ID, "deviceToken": token, "role": d.Role, "expiresAt": d.ExpiresAt, "revision": rev})
}

type flashCardWire struct {
	Version     string `json:"version"`
	ID          string `json:"id"`
	Category    string `json:"category"`
	Title       string `json:"title"`
	PrimaryCode string `json:"primaryCode"`
	Detail      string `json:"detail,omitempty"`
	Source      string `json:"source"`
	ExpiresAt   int64  `json:"expiresAt"`
	UpdatedAt   string `json:"updatedAt"`
}

func toFlashCardWire(c store.FlashCard) flashCardWire {
	return flashCardWire{
		Version:     c.Version(),
		ID:          c.ID,
		Category:    c.Category,
		Title:       c.Title,
		PrimaryCode: c.PrimaryCode,
		Detail:      c.Detail,
		Source:      c.Source,
		ExpiresAt:   c.ExpiresAt,
		UpdatedAt:   time.Unix(c.UpdatedAt, 0).UTC().Format(time.RFC3339),
	}
}
func (s *Server) activeFlashCardsWire(ctx context.Context) []flashCardWire {
	cards, err := s.store.ListActiveFlashCards(ctx, time.Now())
	if err != nil {
		return nil
	}
	out := make([]flashCardWire, 0, len(cards))
	for _, c := range cards {
		out = append(out, toFlashCardWire(c))
	}
	return out
}
func (s *Server) listCards(w http.ResponseWriter, r *http.Request) {
	cards, err := s.store.ListActiveFlashCards(r.Context(), time.Now())
	if err != nil {
		s.storeError(w, err)
		return
	}
	out := make([]flashCardWire, 0, len(cards))
	for _, c := range cards {
		out = append(out, toFlashCardWire(c))
	}
	s.write(w, 200, response{"flashCards": out})
}
func (s *Server) upsertCard(w http.ResponseWriter, r *http.Request, d store.Device) {
	var req struct {
		EventMS     int64  `json:"eventMs,omitempty"`
		EventID     string `json:"eventId,omitempty"`
		DedupeKey   string `json:"dedupeKey,omitempty"`
		Category    string `json:"category"`
		Title       string `json:"title"`
		PrimaryCode string `json:"primaryCode"`
		Detail      string `json:"detail,omitempty"`
		Source      string `json:"source,omitempty"`
		TTLSec      int64  `json:"ttlSec,omitempty"`
		ExpiresAt   int64  `json:"expiresAt,omitempty"`
	}
	if decode(w, r, &req) != nil {
		s.fail(w, 400, "invalid_flash_card")
		return
	}
	src := req.Source
	if src == "" {
		src = "phone_auto"
	}
	if src != "phone_auto" && src != "phone_share" {
		s.fail(w, 400, "invalid_flash_card")
		return
	}
	now := time.Now()
	if req.EventMS != 0 || req.EventID != "" {
		if !uuidV4(req.EventID) || req.EventMS > now.Add(2*time.Minute).UnixMilli() || req.EventMS < now.UnixMilli()-store.MaxFlashCardTTLSec*1000 || strings.TrimSpace(req.DedupeKey) == "" {
			s.fail(w, 400, "invalid_flash_event")
			return
		}
	}
	expiresAt := req.ExpiresAt
	if expiresAt == 0 {
		ttl := req.TTLSec
		if ttl == 0 {
			switch req.Category {
			case "parcel":
				ttl = 72 * 3600
			default:
				ttl = 24 * 3600
			}
		}
		if ttl < 60 || ttl > store.MaxFlashCardTTLSec {
			s.fail(w, 400, "invalid_flash_card")
			return
		}
		expiresAt = now.Unix() + ttl
	}
	saved, err := s.store.UpsertFlashCard(r.Context(), store.FlashCard{
		EventMS:     req.EventMS,
		EventID:     req.EventID,
		DedupeKey:   req.DedupeKey,
		Category:    req.Category,
		Title:       req.Title,
		PrimaryCode: req.PrimaryCode,
		Detail:      req.Detail,
		Source:      src,
		ExpiresAt:   expiresAt,
	}, d.ID, now)
	if errors.Is(err, store.ErrConflict) {
		s.fail(w, 409, "event_superseded")
		return
	}
	if err != nil {
		s.storeError(w, err)
		return
	}
	s.write(w, 200, response{"card": toFlashCardWire(saved)})
}

type card struct {
	ID        string `json:"id"`
	Type      string `json:"type"`
	Title     string `json:"title"`
	Icon      string `json:"icon,omitempty"`
	Risk      string `json:"risk"`
	Available bool   `json:"available"`
	State     string `json:"state"`
	Subtitle  string `json:"subtitle,omitempty"`
	UpdatedAt string `json:"updatedAt"`
}
type group struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Items []card `json:"items"`
}

func (s *Server) dashboard(w http.ResponseWriter, r *http.Request, d store.Device) {
	c, rev := s.Config()
	ctx, cancel := context.WithTimeout(r.Context(), time.Duration(c.Server.DashboardTimeout)*time.Millisecond)
	defer cancel()
	groups := []group{}
	type job struct {
		g, i int
		it   config.Item
	}
	jobs := []job{}
	for _, g := range c.Groups {
		row := group{ID: g.ID, Title: g.Title, Items: []card{}}
		for _, it := range g.Items {
			if d.Grants[it.ID] != c.GrantFor(it) {
				continue
			}
			jobs = append(jobs, job{len(groups), len(row.Items), it})
			row.Items = append(row.Items, card{ID: it.ID, Type: it.Type, Title: it.Title, Icon: it.Icon, Risk: it.Risk, State: "unavailable"})
		}
		if len(row.Items) > 0 {
			groups = append(groups, row)
		}
	}
	sem := make(chan struct{}, 4)
	var wg sync.WaitGroup
	for _, j := range jobs {
		wg.Add(1)
		go func(j job) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
			case <-ctx.Done():
				return
			}
			defer func() { <-sem }()
			itemCtx, stop := context.WithTimeout(ctx, time.Duration(c.Server.ItemTimeout)*time.Millisecond)
			defer stop()
			state, e := s.backend.Read(itemCtx, j.it)
			out := &groups[j.g].Items[j.i]
			out.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
			if e == nil {
				out.Available = true
				out.State = state.State
				out.Subtitle = state.Subtitle
			}
		}(j)
	}
	wg.Wait()
	flashCards := s.activeFlashCardsWire(r.Context())
	if flashCards == nil {
		s.fail(w, 503, "storage_unavailable")
		return
	}
	s.write(w, 200, response{"revision": rev, "staleAfterSec": c.Server.StaleAfter, "updatedAt": time.Now().UTC().Format(time.RFC3339), "groups": groups, "flashCards": flashCards})
}

type actionReq struct {
	Revision int64   `json:"revision"`
	Expected *string `json:"expectedState,omitempty"`
	Desired  *string `json:"desiredState,omitempty"`
}

func fingerprint(id string, r actionReq) string {
	b, _ := json.Marshal(struct {
		ID  string
		Req actionReq
	}{id, r})
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}
func (s *Server) opResponse(w http.ResponseWriter, o store.Operation) {
	s.write(w, o.HTTPStatus, response{"operation": o, "code": o.Code})
}
func (s *Server) action(w http.ResponseWriter, r *http.Request, d store.Device, id string) {
	reqID := r.Header.Get("X-Request-Id")
	var req actionReq
	if !uuidV4(reqID) || len(r.Header.Values("X-Request-Id")) != 1 || decode(w, r, &req) != nil || req.Revision <= 0 {
		s.fail(w, 400, "invalid_action")
		return
	}
	fp := fingerprint(id, req)
	s.mutation.Lock()
	defer s.mutation.Unlock()
	if r.Context().Err() != nil || s.ctx.Err() != nil {
		s.fail(w, 503, "cancelled")
		return
	}
	// Verify active device and current grants again under the dispatch lock.
	d, e := s.store.Device(r.Context(), d.ID, time.Now())
	if e != nil {
		s.storeError(w, e)
		return
	}
	existing, e := s.store.Operation(r.Context(), d.ID, reqID)
	if e == nil {
		if existing.Fingerprint != fp {
			s.fail(w, 409, "idempotency_conflict")
			return
		}
		s.opResponse(w, existing)
		return
	}
	if !errors.Is(e, store.ErrNotFound) {
		s.storeError(w, e)
		return
	}
	c, rev := s.Config()
	it, ok := c.Find(id)
	if !ok || d.Grants[id] != c.GrantFor(it) || it.Risk == "readonly" || it.Risk == "high" {
		s.fail(w, 403, "forbidden")
		return
	}
	if req.Revision != rev {
		s.write(w, 409, response{"code": "revision_mismatch", "revision": rev})
		return
	}
	desired := ""
	if it.Type == "ha_switch" {
		if req.Expected == nil || req.Desired == nil || (*req.Expected != "on" && *req.Expected != "off") || (*req.Desired != "on" && *req.Desired != "off") || *req.Expected == *req.Desired {
			s.fail(w, 400, "invalid_switch_state")
			return
		}
		desired = *req.Desired
	} else if req.Expected != nil || req.Desired != nil {
		s.fail(w, 400, "unexpected_state")
		return
	}
	target := it.Target()
	if _, busy := s.active[target]; busy {
		s.fail(w, 409, "target_busy")
		return
	}
	// Reserve durably before any provider execution, including case where
	// the request is cancelled or process crashes after dispatch.
	o, newOp, e := s.store.Reserve(r.Context(), d.ID, reqID, id, fp, c.Server.IdempotencyTTL, time.Now())
	if e != nil {
		s.storeError(w, e)
		return
	}
	if !newOp {
		s.opResponse(w, o)
		return
	}
	s.active[target] = reqID
	// Work is independent of the client connection after durable acceptance.
	ctx, cancel := context.WithTimeout(s.ctx, 6*time.Second)
	if it.Type == "ha_switch" {
		readCtx, stop := context.WithTimeout(ctx, time.Duration(c.Server.ItemTimeout)*time.Millisecond)
		state, e := s.backend.Read(readCtx, it)
		stop()
		if e != nil {
			cancel()
			code := "upstream_read_error"
			if errors.Is(e, ErrUpstreamAuth) {
				code = "upstream_auth_error"
			}
			s.finish(w, d.ID, target, o, "failed", 502, code, "state unavailable")
			return
		}
		if state.State != *req.Expected {
			cancel()
			s.finish(w, d.ID, target, o, "failed", 409, "state_mismatch", "refresh state")
			return
		}
	}
	execCtx, stop := context.WithTimeout(ctx, time.Duration(c.Server.ItemTimeout)*time.Millisecond)
	e = s.backend.Execute(execCtx, it, desired)
	stop()
	if e != nil {
		cancel()
		switch {
		case errors.Is(e, ErrUnavailable):
			s.finish(w, d.ID, target, o, "failed", 503, "provider_unavailable", "provider not configured")
		case errors.Is(e, ErrUpstreamAuth):
			s.finish(w, d.ID, target, o, "failed", 502, "upstream_auth_error", "upstream authentication failed")
		case errors.Is(e, ErrRejected):
			s.finish(w, d.ID, target, o, "failed", 502, "upstream_rejected", "request rejected")
		default:
			s.finish(w, d.ID, target, o, "unknown", 200, "unknown", "operation result unknown")
		}
		return
	}
	if it.Type != "ha_switch" {
		cancel()
		s.finish(w, d.ID, target, o, "succeeded", 200, "accepted", "请求已发送")
		return
	}
	// Try one immediate readback, with remaining confirmation in an
	// independent, bounded worker. The readback deadline includes dispatch.
	quick, done := context.WithTimeout(ctx, 400*time.Millisecond)
	state, e := s.backend.Read(quick, it)
	done()
	if e == nil && state.State == desired {
		cancel()
		s.finish(w, d.ID, target, o, "succeeded", 200, "confirmed", "state confirmed")
		return
	}
	s.workers.Add(1)
	go s.confirm(ctx, cancel, d.ID, target, o, it, desired)
	s.opResponse(w, o)
}
func (s *Server) finish(w http.ResponseWriter, device, target string, o store.Operation, status string, httpStatus int, code, msg string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	result, e := s.store.Finish(ctx, device, o, status, httpStatus, code, msg, time.Now())
	if e != nil {
		s.fail(w, 503, "result_persistence_unknown")
		return
	} // keep target blocked
	delete(s.active, target)
	s.opResponse(w, result)
}
func (s *Server) confirm(ctx context.Context, cancel context.CancelFunc, device, target string, o store.Operation, it config.Item, desired string) {
	defer s.workers.Done()
	defer cancel()
	status, code, msg := "unknown", "unknown", "operation result unknown"
	for {
		select {
		case <-ctx.Done():
			goto finish
		case <-time.After(500 * time.Millisecond):
		}
		attempt, stop := context.WithTimeout(ctx, 800*time.Millisecond)
		state, e := s.backend.Read(attempt, it)
		stop()
		if e == nil && state.State == desired {
			status, code, msg = "succeeded", "confirmed", "state confirmed"
			break
		}
	}
finish:
	s.mutation.Lock()
	defer s.mutation.Unlock()
	persist, stop := context.WithTimeout(context.Background(), 5*time.Second)
	defer stop()
	if _, e := s.store.Finish(persist, device, o, status, 200, code, msg, time.Now()); e == nil {
		delete(s.active, target)
	}
}
