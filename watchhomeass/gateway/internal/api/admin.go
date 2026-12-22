package api

import (
	"net/http"
	"strings"
	"watchhomeass/gateway/internal/config"
)

// AdminHandler must only be mounted on the private 0600 Unix socket. It is
// never registered in the public handler.
func (s *Server) AdminHandler(configPath string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.RawQuery != "" || r.URL.RawPath != "" {
			s.fail(w, 404, "not_found")
			return
		}
		switch {
		case r.Method == "GET" && r.URL.Path == "/admin/status":
			_, rev := s.Config()
			s.write(w, 200, response{"ready": true, "revision": rev, "stage": "M0"})
		case r.Method == "GET" && r.URL.Path == "/admin/devices":
			d, e := s.Devices(r.Context())
			if e != nil {
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"devices": d})
		case r.Method == "POST" && r.URL.Path == "/admin/pair-codes":
			var req struct {
				Items []string `json:"items"`
			}
			if decode(w, r, &req) != nil {
				s.fail(w, 400, "invalid_items")
				return
			}
			code, e := s.CreateCode(r.Context(), req.Items)
			if e != nil {
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"pairCode": code})
		case r.Method == "POST" && r.URL.Path == "/admin/reload":
			c, e := config.Load(configPath)
			if e != nil {
				s.fail(w, 400, "invalid_config")
				return
			}
			if e = s.Reload(r.Context(), c); e != nil {
				s.fail(w, 409, "reload_requires_restart_or_storage_unavailable")
				return
			}
			_, rev := s.Config()
			s.write(w, 200, response{"revision": rev})
		case r.Method == "POST" && strings.HasPrefix(r.URL.Path, "/admin/devices/"):
			parts := strings.Split(strings.TrimPrefix(r.URL.Path, "/admin/devices/"), "/")
			if len(parts) != 2 || !uuidV4(parts[0]) {
				s.fail(w, 404, "not_found")
				return
			}
			var e error
			switch parts[1] {
			case "revoke":
				e = s.Revoke(r.Context(), parts[0])
			case "grant":
				var req struct {
					Items []string `json:"items"`
				}
				if decode(w, r, &req) != nil {
					s.fail(w, 400, "invalid_items")
					return
				}
				e = s.Grant(r.Context(), parts[0], req.Items)
			default:
				s.fail(w, 404, "not_found")
				return
			}
			if e != nil {
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"ok": true})
		default:
			s.fail(w, 404, "not_found")
		}
	})
}
