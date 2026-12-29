package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"crypto/tls"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	"gopkg.in/yaml.v3"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/providers"
)

//go:embed web/*
var webAssets embed.FS

const uiPrefix = "/app/Watch6Gateway"

var uidPattern = regexp.MustCompile(`^[0-9]{1,20}$`)
var devicePattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)

type manager struct {
	mu                   sync.Mutex
	cfg, dir, sock, csrf string
	child                *exec.Cmd
	done                 chan struct{}
	note                 string
}

func randomHex() string {
	var b [32]byte
	if _, e := rand.Read(b[:]); e != nil {
		panic("secure random unavailable")
	}
	return hex.EncodeToString(b[:])
}
func lanPrivateIPv4s() []string {
	addrs, e := net.InterfaceAddrs()
	if e != nil {
		return []string{}
	}
	seen := map[string]bool{}
	out := []string{}
	for _, a := range addrs {
		ipNet, ok := a.(*net.IPNet)
		if !ok {
			continue
		}
		addr, ok := netip.AddrFromSlice(ipNet.IP)
		if !ok {
			continue
		}
		addr = addr.Unmap()
		if !addr.Is4() || !addr.IsPrivate() || addr.IsLoopback() {
			continue
		}
		s := addr.String()
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	sort.Strings(out)
	return out
}
func (m *manager) call(method, path string, body []byte) (int, []byte, error) {
	return m.callWithTimeout(method, path, body, 5*time.Second)
}
func (m *manager) callWithTimeout(method, path string, body []byte, timeout time.Duration) (int, []byte, error) {
	t := &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", m.sock)
	}}
	defer t.CloseIdleConnections()
	c := &http.Client{Transport: t, Timeout: timeout, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("redirect refused") }}
	r, e := http.NewRequest(method, "http://localhost"+path, bytes.NewReader(body))
	if e != nil {
		return 0, nil, e
	}
	r.Header.Set("Content-Type", "application/json")
	resp, e := c.Do(r)
	if e != nil {
		return 0, nil, e
	}
	defer resp.Body.Close()
	b, e := io.ReadAll(io.LimitReader(resp.Body, 256*1024+1))
	if e != nil || len(b) > 256*1024 {
		return 0, nil, errors.New("admin response too large")
	}
	return resp.StatusCode, b, nil
}
func (m *manager) ready() bool {
	status, _, e := m.call("GET", "/admin/status", nil)
	return e == nil && status == 200
}
func (m *manager) start() error {
	if m.child != nil {
		select {
		case <-m.done:
			m.child = nil
		default:
			return errors.New("gateway already running")
		}
	}
	if m.ready() {
		return errors.New("another gateway already owns the admin socket")
	}
	bin, e := os.Executable()
	if e != nil {
		return e
	}
	cmd := exec.Command(bin, "serve", "--config", m.cfg, "--data-dir", m.dir, "--socket", m.sock)
	cmd.Stdout = os.Stderr
	cmd.Stderr = os.Stderr
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
	if e = cmd.Start(); e != nil {
		return errors.New("gateway process start failed")
	}
	done := make(chan struct{})
	m.child = cmd
	m.done = done
	go func() { _ = cmd.Wait(); close(done) }()
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		select {
		case <-done:
			m.child = nil
			return errors.New("gateway exited; check listener, TLS or database")
		default:
		}
		if m.ready() {
			m.note = ""
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	if e = m.stop(); e != nil {
		return e
	}
	return errors.New("gateway readiness timeout")
}
func (m *manager) stop() error {
	if m.child == nil {
		return nil
	}
	select {
	case <-m.done:
		m.child = nil
		return nil
	default:
	}
	_ = m.child.Process.Signal(syscall.SIGTERM)
	select {
	case <-m.done:
		m.child = nil
		return nil
	case <-time.After(22 * time.Second):
		return errors.New("gateway did not stop safely; retry later")
	}
}
func manage(args []string) error {
	f := flag.NewFlagSet("manage", flag.ContinueOnError)
	cfg := f.String("config", "", "")
	dir := f.String("data-dir", "", "")
	sock := f.String("socket", "", "")
	ui := f.String("ui-socket", "", "")
	if e := f.Parse(args); e != nil {
		return e
	}
	if os.Geteuid() == 0 {
		return errors.New("manager must run as package user")
	}
	if !filepath.IsAbs(*ui) || !filepath.IsAbs(*dir) || filepath.Dir(*sock) != *dir || filepath.Dir(*cfg) != *dir {
		return errors.New("invalid manager paths")
	}
	if e := privateDir(*dir); e != nil {
		return e
	}
	lock, e := os.OpenFile(filepath.Join(*dir, "manager.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return e
	}
	defer lock.Close()
	if e = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
		return errors.New("manager already running")
	}
	if st, e := os.Lstat(*ui); e == nil {
		if st.Mode()&os.ModeSocket == 0 {
			return errors.New("UI socket path in use")
		}
		if e = os.Remove(*ui); e != nil {
			return e
		}
	} else if !errors.Is(e, os.ErrNotExist) {
		return e
	}
	l, e := net.Listen("unix", *ui)
	if e != nil {
		return e
	}
	defer l.Close()
	defer os.Remove(*ui)
	// Unlike a world-writable Unix socket, an ordinary local user cannot forge
	// the fnOS authentication headers. fnOS gateway must have root/owner access.
	if e = os.Chmod(*ui, 0600); e != nil {
		return e
	}
	m := &manager{cfg: *cfg, dir: *dir, sock: *sock, csrf: randomHex()}
	// Keep UI reachable even if the gateway cannot start (e.g. expired paths or
	// port conflict). A corrected save/restart must not require SSH.
	if e = m.start(); e != nil {
		m.note = e.Error()
	}
	srv := httpServer(m)
	srv.ReadTimeout = 15 * time.Second
	srv.WriteTimeout = 75 * time.Second
	done := make(chan error, 1)
	go func() { done <- srv.Serve(l) }()
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	select {
	case <-ctx.Done():
	case <-done:
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdown)
	_ = srv.Close()
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.stop()
}
func adminIdentity(r *http.Request) bool {
	a := r.Header.Values("X-Trim-Isadmin")
	u := r.Header.Values("X-Trim-Userid")
	return len(a) == 1 && a[0] == "true" && len(u) == 1 && uidPattern.MatchString(u[0])
}
func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func bad(w http.ResponseWriter, status int, msg string) {
	reply(w, status, map[string]string{"error": msg})
}
func (m *manager) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self'; frame-ancestors 'self'; base-uri 'none'; form-action 'none'")
	if r.Method == "GET" && r.URL.Path == "/internal/ready" {
		reply(w, 200, map[string]bool{"ready": true})
		return
	}
	if !adminIdentity(r) {
		bad(w, 403, "仅飞牛管理员可访问")
		return
	}
	if r.URL.RawPath != "" || r.URL.RawQuery != "" {
		bad(w, 404, "not found")
		return
	}
	path := strings.TrimPrefix(r.URL.Path, uiPrefix)
	if path == r.URL.Path {
		bad(w, 404, "not found")
		return
	}
	if r.Method == "GET" {
		files := map[string]string{"": "index.html", "/": "index.html", "/ui.js": "ui.js", "/style.css": "style.css"}
		if name, ok := files[path]; ok {
			b, e := webAssets.ReadFile("web/" + name)
			if e != nil {
				bad(w, 500, "resource missing")
				return
			}
			types := map[string]string{"index.html": "text/html; charset=utf-8", "ui.js": "application/javascript; charset=utf-8", "style.css": "text/css; charset=utf-8"}
			w.Header().Set("Content-Type", types[name])
			_, _ = w.Write(b)
			return
		}
	} else if r.Method != "POST" {
		bad(w, 405, "method not allowed")
		return
	}
	if r.Method == "POST" && (subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Watch-CSRF")), []byte(m.csrf)) != 1 || !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json")) {
		bad(w, 403, "操作校验失败，请刷新页面")
		return
	}
	if r.Method == "POST" && path == "/api/ha-probe" {
		m.mu.Lock()
		c, e := config.Load(m.cfg)
		dir := m.dir
		m.mu.Unlock()
		if e != nil || c.HA.BaseURL == "" {
			bad(w, 409, "请先保存 HA 配置")
			return
		}
		ha, e := providers.NewHAClient(c.HA, dir)
		if e != nil {
			bad(w, 409, "HA 配置无效")
			return
		}
		defer ha.Close()
		if e = ha.Probe(r.Context()); e != nil {
			bad(w, 502, "HA 地址或令牌验证失败")
			return
		}
		reply(w, 200, map[string]bool{"ok": true})
		return
	}
	if r.Method == "GET" && path == "/api/ha-entities" {
		m.mu.Lock()
		c, e := config.Load(m.cfg)
		dir := m.dir
		m.mu.Unlock()
		if e != nil || c.HA.BaseURL == "" {
			reply(w, 200, map[string]any{"configured": false, "entities": []providers.HAEntity{}})
			return
		}
		ha, e := providers.NewHAClient(c.HA, dir)
		if e != nil {
			bad(w, 409, "HA 配置无效")
			return
		}
		defer ha.Close()
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer cancel()
		entities, e := ha.ListEntities(ctx)
		if e != nil {
			bad(w, 502, "无法从 Home Assistant 获取实体列表，请检查地址与 Token")
			return
		}
		reply(w, 200, map[string]any{"configured": true, "entities": entities})
		return
	}
	if r.Method == "POST" && path == "/api/mail163/sync" {
		status, body, e := m.callWithTimeout("POST", "/admin/mail163/sync", nil, 25*time.Second)
		if e != nil {
			bad(w, 503, "网关尚未运行或同步超时")
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(status)
		_, _ = w.Write(body)
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case r.Method == "GET" && path == "/api/config":
		c, e := config.Load(m.cfg)
		if e != nil {
			bad(w, 409, "无法读取配置文件")
			return
		}
		reply(w, 200, map[string]any{"config": c, "hash": c.Hash(), "directory": m.dir, "csrf": m.csrf, "ready": m.ready(), "message": m.note, "lanIPs": lanPrivateIPv4s()})
	case r.Method == "POST" && path == "/api/save":
		var req saveRequest
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512*1024))
		d.DisallowUnknownFields()
		if e := d.Decode(&req); e != nil {
			bad(w, 400, "配置格式错误或超过大小限制")
			return
		}
		var extra any
		if d.Decode(&extra) != io.EOF {
			bad(w, 400, "配置格式错误")
			return
		}
		if e := m.save(req); e != nil {
			bad(w, 409, e.Error())
			return
		}
		reply(w, 200, map[string]bool{"ok": true})
	case r.Method == "POST" && path == "/api/restart":
		if e := m.stop(); e != nil {
			bad(w, 409, e.Error())
			return
		}
		if e := m.start(); e != nil {
			m.note = e.Error()
			bad(w, 409, e.Error())
			return
		}
		reply(w, 200, map[string]bool{"ok": true})
	default:
		adminPath := ""
		adminMethod := r.Method
		if r.Method == "GET" && path == "/api/devices" {
			adminPath = "/admin/devices"
		}
		if r.Method == "POST" && path == "/api/pair-codes" {
			adminPath = "/admin/pair-codes"
		}
		if r.Method == "GET" && path == "/api/cards" {
			adminPath = "/admin/cards"
		}
		if r.Method == "POST" && strings.HasPrefix(path, "/api/cards/") && strings.HasSuffix(path, "/delete") {
			id := strings.TrimSuffix(strings.TrimPrefix(path, "/api/cards/"), "/delete")
			if devicePattern.MatchString(id) {
				adminPath = "/admin/cards/" + id
				adminMethod = "DELETE"
			}
		}
		if r.Method == "GET" && path == "/api/mail163/status" {
			adminPath = "/admin/mail163/status"
		}
		if r.Method == "POST" && strings.HasPrefix(path, "/api/devices/") {
			p := strings.Split(strings.TrimPrefix(path, "/api/devices/"), "/")
			if len(p) == 2 && devicePattern.MatchString(p[0]) && (p[1] == "grant" || p[1] == "revoke") {
				adminPath = "/admin/devices/" + p[0] + "/" + p[1]
			}
		}
		if adminPath == "" {
			bad(w, 404, "not found")
			return
		}
		b, e := io.ReadAll(http.MaxBytesReader(w, r.Body, 16*1024))
		if e != nil {
			bad(w, 400, "请求过大")
			return
		}
		if adminMethod == "DELETE" {
			b = nil
		}
		status, body, e := m.call(adminMethod, adminPath, b)
		if e != nil {
			bad(w, 503, "网关尚未运行")
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.WriteHeader(status)
		_, _ = w.Write(body)
	}
}

type saveRequest struct {
	Config          config.Config
	Hash            string
	Token           string
	Mail163Password string
	Certificate     string
	PrivateKey      string
	DisableTLS      bool
}

func (m *manager) save(req saveRequest) error {
	old, e := config.Load(m.cfg)
	if e != nil {
		return errors.New("当前配置无法读取")
	}
	if req.Hash != old.Hash() {
		return errors.New("配置已变化，请刷新后重试")
	}
	c := req.Config
	// Paths in a request are not file-read capabilities. Keep the existing
	// credential references, or accept uploaded values into private files.
	c.Server.TLSCert = old.Server.TLSCert
	c.Server.TLSKey = old.Server.TLSKey
	c.HA.TokenFile = old.HA.TokenFile
	c.Mail163.PasswordFile = old.Mail163.PasswordFile
	var staged []string
	committed := false
	defer func() {
		if !committed {
			for _, p := range staged {
				_ = os.Remove(p)
			}
		}
	}()
	write := func(suffix, value string) (string, error) {
		p := filepath.Join(m.dir, "managed-"+randomHex()+suffix)
		if e := atomicPrivate(p, []byte(value)); e != nil {
			return "", errors.New("无法持久化凭据")
		}
		staged = append(staged, p)
		return p, nil
	}
	if req.DisableTLS {
		if req.Certificate != "" || req.PrivateKey != "" {
			return errors.New("关闭 TLS 和上传证书不可同时选择")
		}
		c.Server.TLSCert = ""
		c.Server.TLSKey = ""
	} else if req.Certificate != "" || req.PrivateKey != "" {
		if len(req.Certificate) > 128*1024 || len(req.PrivateKey) > 64*1024 {
			return errors.New("证书文件过大")
		}
		if _, e := tls.X509KeyPair([]byte(req.Certificate), []byte(req.PrivateKey)); e != nil {
			return errors.New("证书和私钥不匹配或格式无效")
		}
		c.Server.TLSCert, e = write(".crt", req.Certificate)
		if e != nil {
			return e
		}
		c.Server.TLSKey, e = write(".key", req.PrivateKey)
		if e != nil {
			return e
		}
	}
	if c.HA.BaseURL == "" {
		if req.Token != "" {
			return errors.New("先填写 HA HTTP(S) 地址")
		}
		c.HA.TokenFile = ""
	} else if req.Token != "" {
		if len(req.Token) > 4096 || strings.IndexFunc(req.Token, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
			return errors.New("HA Token 格式错误")
		}
		p, e := write(".token", req.Token)
		if e != nil {
			return e
		}
		c.HA.TokenFile = filepath.Base(p)
	} else if c.HA.BaseURL != old.HA.BaseURL {
		return errors.New("变更 HA 地址必须重新填写 Token")
	}
	if !c.Mail163.Enabled && c.Mail163.Username == "" {
		if req.Mail163Password != "" {
			return errors.New("先填写 163 邮箱地址")
		}
		c.Mail163.PasswordFile = ""
	} else if req.Mail163Password != "" {
		if len(req.Mail163Password) > 256 || strings.IndexFunc(req.Mail163Password, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
			return errors.New("163 授权码格式错误")
		}
		p, e := write(".mail163", req.Mail163Password)
		if e != nil {
			return e
		}
		c.Mail163.PasswordFile = filepath.Base(p)
	} else if c.Mail163.Enabled && c.Mail163.Username != old.Mail163.Username {
		return errors.New("变更 163 邮箱地址必须重新填写授权码")
	}
	if e = c.Validate(); e != nil {
		return fmt.Errorf("配置校验失败：%s", e)
	}
	if c.Server.TLSCert != "" {
		key, e := readPrivate(c.Server.TLSKey, 64*1024)
		if e != nil {
			return errors.New("TLS 私钥不可读或权限不安全")
		}
		cert, e := os.ReadFile(c.Server.TLSCert)
		if e != nil || len(cert) > 128*1024 {
			return errors.New("TLS 证书不可读")
		}
		if _, e = tls.X509KeyPair(cert, key); e != nil {
			return errors.New("TLS 证书无效")
		}
	}
	if c.HA.TokenFile != "" {
		if _, e = readPrivate(filepath.Join(m.dir, c.HA.TokenFile), 4096); e != nil {
			return errors.New("HA Token 不可读或权限不安全")
		}
	}
	if c.Mail163.PasswordFile != "" {
		if _, e = readPrivate(filepath.Join(m.dir, c.Mail163.PasswordFile), 256); e != nil {
			return errors.New("163 授权码不可读或权限不安全")
		}
	}
	b, e := yaml.Marshal(c)
	if e != nil {
		return errors.New("无法编码配置")
	}
	if _, e = config.Parse(b); e != nil {
		return errors.New("配置超过限制")
	}
	prior, e := readPrivate(m.cfg, config.MaxConfigBytes)
	if e != nil {
		return errors.New("无法备份旧配置")
	}
	if e = m.stop(); e != nil {
		return e
	}
	if e = atomicPrivate(m.cfg, b); e == nil {
		e = m.start()
	}
	if e != nil {
		m.note = "新配置启动失败，尝试恢复原配置"
		if stopErr := m.stop(); stopErr != nil {
			committed = true
			return errors.New("无法安全停止网关；保留新配置与凭据，请重启应用")
		}
		if restoreErr := atomicPrivate(m.cfg, prior); restoreErr != nil {
			committed = true
			return errors.New("旧配置恢复写入失败；保留已写入的凭据，请检查存储")
		}
		if restartErr := m.start(); restartErr != nil {
			m.note = "旧配置已恢复，但网关未能启动"
			return errors.New(m.note)
		}
		return errors.New("新配置启动失败，已恢复旧配置")
	}
	committed = true
	// Remove only files generated by this UI, not migrated/user-owned paths.
	keep := map[string]bool{
		c.Server.TLSCert:                             true,
		c.Server.TLSKey:                              true,
		filepath.Join(m.dir, c.HA.TokenFile):         true,
		filepath.Join(m.dir, c.Mail163.PasswordFile): true,
	}
	for _, p := range []string{old.Server.TLSCert, old.Server.TLSKey, filepath.Join(m.dir, old.HA.TokenFile), filepath.Join(m.dir, old.Mail163.PasswordFile)} {
		if filepath.Dir(p) == m.dir && strings.HasPrefix(filepath.Base(p), "managed-") && !keep[p] {
			_ = os.Remove(p)
		}
	}
	return nil
}
