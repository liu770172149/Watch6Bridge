// watch-gateway is the M1 gateway and local-only administrator client.
package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/providers"
	"watchhomeass/gateway/internal/store"
)

func main() {
	// All state, journal and socket files start private. Never expose panic
	// traces, raw YAML, bearer or pairing codes in service diagnostics.
	syscall.Umask(0077)
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: watch-gateway serve|admin")
		os.Exit(2)
	}
	var e error
	switch os.Args[1] {
	case "storage-prepare":
		e = storagePrepare(os.Args[2:])
	case "manage":
		e = manage(os.Args[2:])
	case "serve":
		e = serve(os.Args[2:])
	case "admin":
		e = admin(os.Args[2:])
	default:
		e = errors.New("unknown command")
	}
	if e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
func httpServer(h http.Handler) *http.Server {
	return &http.Server{Handler: h, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 6 * time.Second, WriteTimeout: 20 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 * 1024}
}
func serve(args []string) error {
	flags := flag.NewFlagSet("serve", flag.ContinueOnError)
	cfgPath := flags.String("config", "config.yaml", "configuration file")
	dir := flags.String("data-dir", "data", "private persistent directory")
	sock := flags.String("socket", "", "admin socket in data directory")
	if e := flags.Parse(args); e != nil {
		return e
	}
	c, e := config.Load(*cfgPath)
	if e != nil {
		return errors.New("configuration invalid; use admin config-check")
	}
	abs, e := filepath.Abs(*dir)
	if e != nil {
		return errors.New("invalid data path")
	}
	if *sock == "" {
		*sock = filepath.Join(abs, "admin.sock")
	}
	socket, e := filepath.Abs(*sock)
	if e != nil || filepath.Dir(socket) != abs {
		return errors.New("admin socket must be inside private data directory")
	}
	if c.Server.TLSCert != "" {
		if !filepath.IsAbs(c.Server.TLSCert) || !filepath.IsAbs(c.Server.TLSKey) {
			return errors.New("TLS files require absolute paths")
		}
		key, e := os.Stat(c.Server.TLSKey)
		if e != nil || !key.Mode().IsRegular() || key.Mode().Perm()&0077 != 0 {
			return errors.New("TLS private key must be protected")
		}
	}
	st, e := store.Open(abs)
	if e != nil {
		return errors.New("cannot open private gateway database")
	}
	defer st.Close()
	backend, e := providers.New(c, filepath.Dir(*cfgPath))
	if e != nil {
		return errors.New("cannot initialize configured providers")
	}
	defer backend.Close()
	s, e := api.New(st, c, backend)
	if e != nil {
		return errors.New("cannot initialize gateway")
	}
	defer s.Close()
	mailSyncer, e := providers.NewMail163Syncer(c.Mail163, filepath.Dir(*cfgPath), st, nil)
	if e != nil {
		return errors.New("cannot initialize 163 mail syncer")
	}
	if mailSyncer != nil {
		s.SetMailSyncer(mailSyncer)
	}
	if stat, e := os.Lstat(socket); e == nil {
		if stat.Mode()&os.ModeSocket == 0 {
			return errors.New("admin socket path exists and is not a socket")
		}
		if e = os.Remove(socket); e != nil {
			return errors.New("cannot remove stale socket")
		}
	} else if !errors.Is(e, os.ErrNotExist) {
		return errors.New("cannot inspect admin socket")
	}
	local, e := net.Listen("unix", socket)
	if e != nil {
		return errors.New("cannot listen on admin socket")
	}
	defer local.Close()
	defer os.Remove(socket)
	if e = os.Chmod(socket, 0600); e != nil {
		return errors.New("cannot protect admin socket")
	}
	public, e := net.Listen("tcp", c.Server.Listen)
	if e != nil {
		return errors.New("cannot listen on gateway port")
	}
	defer public.Close()
	pubServer, adminServer := httpServer(s), httpServer(s.AdminHandler(*cfgPath))
	if c.Server.TLSCert != "" {
		cert, e := tls.LoadX509KeyPair(c.Server.TLSCert, c.Server.TLSKey)
		if e != nil {
			return errors.New("cannot load TLS certificate")
		}
		pubServer.TLSConfig = &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}}
		public = tls.NewListener(public, pubServer.TLSConfig)
	}
	errs := make(chan error, 2)
	go func() { errs <- adminServer.Serve(local) }()
	go func() { errs <- pubServer.Serve(public) }()
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	if mailSyncer != nil {
		go func() {
			first := time.NewTimer(10 * time.Second)
			defer first.Stop()
			select {
			case <-ctx.Done():
				return
			case <-first.C:
				_, _ = mailSyncer.SyncNow(ctx)
			}
			mt := time.NewTicker(mailSyncer.PollInterval())
			defer mt.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-mt.C:
					_, _ = mailSyncer.SyncNow(ctx)
				}
			}
		}()
	}
	ticker := time.NewTicker(time.Hour)
	defer ticker.Stop()
	fmt.Fprintln(os.Stderr, "watch-gateway M1 ready")
	var ret error
loop:
	for {
		select {
		case <-ctx.Done():
			break loop
		case err := <-errs:
			if err != nil && !errors.Is(err, http.ErrServerClosed) {
				ret = errors.New("gateway listener stopped unexpectedly")
			}
			break loop
		case <-ticker.C:
			cleanup, cancel := context.WithTimeout(ctx, 3*time.Second)
			if e = s.Cleanup(cleanup); e != nil {
				fmt.Fprintln(os.Stderr, "gateway cleanup failed")
			}
			cancel()
		}
	}
	// Shut down handlers before closing provider workers/database.
	shutdown, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = pubServer.Shutdown(shutdown)
	_ = adminServer.Shutdown(shutdown)
	_ = pubServer.Close()
	_ = adminServer.Close()
	return ret
}
func admin(args []string) error {
	if len(args) < 1 {
		return errors.New("admin requires command")
	}
	command := args[0]
	flags := flag.NewFlagSet("admin "+command, flag.ContinueOnError)
	cfg := flags.String("config", "config.yaml", "configuration file")
	expectedPort := flags.String("port", "", "require listener port to match manifest")
	socket := flags.String("socket", "data/admin.sock", "local administrative socket")
	items := flags.String("items", "", "comma-separated authorized item IDs")
	device := flags.String("device", "", "server device ID")
	if e := flags.Parse(args[1:]); e != nil {
		return e
	}
	if command == "config-check" {
		c, e := config.Load(*cfg)
		if e != nil {
			return errors.New("config check failed")
		}
		if *expectedPort != "" {
			_, port, _ := net.SplitHostPort(c.Server.Listen)
			if port != *expectedPort {
				return errors.New("listener port does not match package manifest")
			}
		}
		fmt.Println("valid")
		return nil
	}
	method, path, body := "GET", "", []byte(nil)
	itemList := []string{}
	if *items != "" {
		itemList = strings.Split(*items, ",")
	}
	switch command {
	case "ui-ready":
		path = "/internal/ready"
	case "status":
		path = "/admin/status"
	case "devices":
		path = "/admin/devices"
	case "pair-create":
		method, path = "POST", "/admin/pair-codes"
		body, _ = json.Marshal(map[string]any{"items": itemList})
	case "revoke", "grant":
		if *device == "" || strings.ContainsAny(*device, "/?#") {
			return errors.New("device ID required")
		}
		method, path = "POST", "/admin/devices/"+*device+"/"+command
		if command == "grant" {
			body, _ = json.Marshal(map[string]any{"items": itemList})
		}
	case "reload":
		method, path = "POST", "/admin/reload"
	default:
		return errors.New("unknown admin command")
	}
	transport := &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", *socket)
	}}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("redirect refused") }}
	req, e := http.NewRequest(method, "http://localhost"+path, bytes.NewReader(body))
	if e != nil {
		return e
	}
	req.Header.Set("Content-Type", "application/json")
	r, e := client.Do(req)
	if e != nil {
		return errors.New("admin socket unavailable")
	}
	defer r.Body.Close()
	b, e := io.ReadAll(io.LimitReader(r.Body, 256*1024))
	if e != nil {
		return errors.New("admin response unavailable")
	}
	// Successful pair-create prints code only to the requesting local administrator.
	fmt.Println(string(b))
	if r.StatusCode >= 300 {
		return errors.New("admin command failed")
	}
	return nil
}
