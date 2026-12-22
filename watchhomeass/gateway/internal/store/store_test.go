package store

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func fixture(t *testing.T) (*Store, string) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "data")
	s, e := Open(dir)
	if e != nil {
		t.Fatal(e)
	}
	return s, dir
}
func TestPairLockRotateAndExpiry(t *testing.T) {
	s, _ := fixture(t)
	defer s.Close()
	ctx := context.Background()
	now := time.Now()
	grants := Grants{"lamp": "hash"}
	code, e := s.CreateCode(ctx, grants, 120, now)
	if e != nil {
		t.Fatal(e)
	}
	wrong := "000000"
	if wrong == code {
		wrong = "111111"
	}
	for i := 0; i < 5; i++ {
		if _, _, e = s.Pair(ctx, wrong, fmt.Sprint(i), "test", 3600, now); !errors.Is(e, ErrPair) {
			t.Fatalf("guess %d: %v", i, e)
		}
	}
	if _, _, e = s.Pair(ctx, code, "client", "test", 3600, now); !errors.Is(e, ErrPair) {
		t.Fatal("locked code used")
	}
	code, e = s.CreateCode(ctx, grants, 120, now)
	if e != nil {
		t.Fatal(e)
	}
	if _, _, e = s.Pair(ctx, code, "client", "test", 3600, now.Add(120*time.Second)); !errors.Is(e, ErrPair) {
		t.Fatal("expired code used")
	}
	code, _ = s.CreateCode(ctx, grants, 120, now)
	d, token, e := s.Pair(ctx, code, "client", "test", 3600, now)
	if e != nil {
		t.Fatal(e)
	}
	if _, _, e = s.Pair(ctx, code, "new-client", "test", 3600, now); !errors.Is(e, ErrPair) {
		t.Fatal("code reused")
	}
	if got, e := s.Auth(ctx, token, now); e != nil || got.Grants["lamp"] != "hash" {
		t.Fatalf("auth %v %v", got, e)
	}
	if _, e = s.Auth(ctx, token, now.Add(time.Hour)); !errors.Is(e, ErrUnauthorized) {
		t.Fatal("expired token accepted")
	}
	code, _ = s.CreateCode(ctx, grants, 120, now)
	next, newToken, e := s.Pair(ctx, code, "client", "test", 3600, now)
	if e != nil || d.ID == next.ID {
		t.Fatalf("rotation %v", e)
	}
	if _, e = s.Auth(ctx, token, now); !errors.Is(e, ErrUnauthorized) {
		t.Fatal("old token accepted")
	}
	if e = s.Revoke(ctx, next.ID, now); e != nil {
		t.Fatal(e)
	}
	if _, e = s.Auth(ctx, newToken, now); !errors.Is(e, ErrUnauthorized) {
		t.Fatal("revoked token accepted")
	}
}
func TestDurableOperationsAndRestart(t *testing.T) {
	s, dir := fixture(t)
	ctx := context.Background()
	now := time.Now()
	code, _ := s.CreateCode(ctx, Grants{"lamp": "hash"}, 120, now)
	d, _, e := s.Pair(ctx, code, "client", "test", 3600, now)
	if e != nil {
		t.Fatal(e)
	}
	if other, e := Open(dir); e == nil {
		other.Close()
		t.Fatal("second process accepted")
	}
	o, newOp, e := s.Reserve(ctx, d.ID, "request", "lamp", "fp", 86400, now)
	if e != nil || !newOp || o.Status != "pending" {
		t.Fatalf("reserve: %v", e)
	}
	if _, created, e := s.Reserve(ctx, d.ID, "request", "lamp", "fp", 86400, now); e != nil || created {
		t.Fatal("duplicate reserved")
	}
	if _, _, e := s.Reserve(ctx, d.ID, "request", "lamp", "different", 86400, now); !errors.Is(e, ErrConflict) {
		t.Fatal("mismatch accepted")
	}
	if e = s.Close(); e != nil {
		t.Fatal(e)
	}
	if _, finishErr := s.Finish(ctx, d.ID, o, "succeeded", 200, "confirmed", "test", now); finishErr == nil {
		t.Fatal("closed DB falsely persisted a result")
	}
	s, e = Open(dir)
	if e != nil {
		t.Fatal(e)
	}
	defer s.Close()
	o, e = s.Operation(ctx, d.ID, "request")
	if e != nil || o.Status != "unknown" {
		t.Fatalf("restart state %v %v", o, e)
	}
	if _, e = s.Operation(ctx, "someone-else", "request"); !errors.Is(e, ErrNotFound) {
		t.Fatal("foreign operation exposed")
	}
	// Simulate disk-full within SQLite. Reservation must fail atomically.
	var pages int
	if e = s.db.QueryRow("PRAGMA page_count").Scan(&pages); e != nil {
		t.Fatal(e)
	}
	if _, e = s.db.Exec(fmt.Sprintf("PRAGMA max_page_count=%d", pages)); e != nil {
		t.Fatal(e)
	}
	if _, created, e := s.Reserve(ctx, d.ID, "huge", "lamp", strings.Repeat("x", 2*1024*1024), 86400, now); e == nil || created {
		t.Fatal("reservation unexpectedly survived disk-full")
	}
	if _, e = s.Operation(ctx, d.ID, "huge"); !errors.Is(e, ErrNotFound) {
		t.Fatalf("partial reservation: %v", e)
	}
}
