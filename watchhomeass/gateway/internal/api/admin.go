package api

import (
	"net/http"
	"strings"
	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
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
			s.write(w, 200, response{"ready": true, "revision": rev, "stage": "M1"})
		case r.Method == "GET" && r.URL.Path == "/admin/devices":
			d, e := s.Devices(r.Context())
			if e != nil {
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"devices": d})
		case r.Method == "POST" && r.URL.Path == "/admin/pair-codes":
			var req struct {
				Role  string   `json:"role,omitempty"`
				Items []string `json:"items"`
			}
			if decode(w, r, &req) != nil {
				s.fail(w, 400, "invalid_items")
				return
			}
			role := req.Role
			if role == "" {
				role = "watch"
			}
			code, e := s.CreateCodeWithRole(r.Context(), role, req.Items)
			if e != nil {
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"pairCode": code, "role": role})
		case r.Method == "GET" && r.URL.Path == "/admin/cards":
			s.listCards(w, r)
		case r.Method == "DELETE" && strings.HasPrefix(r.URL.Path, "/admin/cards/"):
			id := strings.TrimPrefix(r.URL.Path, "/admin/cards/")
			if !uuidV4(id) {
				s.fail(w, 404, "not_found")
				return
			}
			var req struct {
				Version string `json:"version"`
			}
			if decode(w, r, &req) != nil || req.Version == "" {
				s.fail(w, 409, "card_changed")
				return
			}
			if e := s.store.DeleteCardVersion(r.Context(), id, "admin", req.Version); e != nil {
				if e == store.ErrConflict {
					s.fail(w, 409, "card_changed")
					return
				}
				s.storeError(w, e)
				return
			}
			s.write(w, 200, response{"ok": true})
		case r.Method == "GET" && r.URL.Path == "/admin/mail163/status":
			s.mutation.Lock()
			ms := s.mailSyncer
			s.mutation.Unlock()
			if ms == nil {
				s.write(w, 200, response{"mail163": map[string]any{"enabled": false, "lastResult": "disabled"}})
				return
			}
			s.write(w, 200, response{"mail163": ms.SyncStatus()})
		case r.Method == "POST" && r.URL.Path == "/admin/mail163/sync":
			s.mutation.Lock()
			ms := s.mailSyncer
			s.mutation.Unlock()
			if ms == nil {
				s.fail(w, 409, "mail163_disabled")
				return
			}
			st, err := ms.TriggerSync(r.Context())
			if err != nil {
				s.write(w, 502, response{"code": "mail163_sync_failed", "mail163": st})
				return
			}
			s.write(w, 200, response{"ok": true, "mail163": st})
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
