// Package store provides durable authorization and operation records. The
// gateway never dispatches an action until its pending record commits.
package store

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/url"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"github.com/google/uuid"
	_ "modernc.org/sqlite"
)

var (
	ErrUnauthorized = errors.New("unauthorized")
	ErrForbidden    = errors.New("forbidden")
	ErrPair         = errors.New("invalid, expired or locked pairing code")
	ErrNotFound     = errors.New("not found")
	ErrConflict     = errors.New("idempotency conflict")
)

type Grants map[string]string
type Device struct {
	ID        string `json:"deviceId"`
	Name      string `json:"deviceName"`
	ExpiresAt int64  `json:"expiresAt"`
	RevokedAt *int64 `json:"revokedAt,omitempty"`
	Grants    Grants `json:"grants"`
}
type Operation struct {
	RequestID   string `json:"requestId"`
	ActionID    string `json:"actionId"`
	Fingerprint string `json:"-"`
	Status      string `json:"status"`
	HTTPStatus  int    `json:"-"`
	Code        string `json:"code,omitempty"`
	Message     string `json:"message,omitempty"`
	CreatedAt   int64  `json:"createdAt"`
	UpdatedAt   int64  `json:"updatedAt"`
}
type Store struct {
	db        *sql.DB
	pepper    []byte
	GatewayID string
	lock      *os.File
}

const schema = `
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS pair_codes(id INTEGER PRIMARY KEY CHECK(id=1),code_hash TEXT NOT NULL,expires_at INTEGER NOT NULL,attempts INTEGER NOT NULL DEFAULT 0,grants TEXT NOT NULL,consumed INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS devices(device_id TEXT PRIMARY KEY,client_id TEXT NOT NULL,name TEXT NOT NULL,token_hash TEXT NOT NULL UNIQUE,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,revoked_at INTEGER,grants TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS idx_device_client ON devices(client_id);
CREATE TABLE IF NOT EXISTS operations(device_id TEXT NOT NULL REFERENCES devices(device_id),request_id TEXT NOT NULL,action_id TEXT NOT NULL,fingerprint TEXT NOT NULL,status TEXT NOT NULL CHECK(status IN ('pending','succeeded','failed','unknown')),http_status INTEGER NOT NULL,code TEXT NOT NULL DEFAULT '',message TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,PRIMARY KEY(device_id,request_id));
CREATE INDEX IF NOT EXISTS idx_ops_expiry ON operations(expires_at);
CREATE TABLE IF NOT EXISTS audit_logs(id INTEGER PRIMARY KEY AUTOINCREMENT,ts INTEGER NOT NULL,actor TEXT NOT NULL,event TEXT NOT NULL,target TEXT NOT NULL,outcome TEXT NOT NULL);
`

func Open(dir string) (*Store, error) {
	abs, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	dir = abs
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	info, err := os.Stat(dir)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("data directory must be private (0700)")
	}
	lock, err := os.OpenFile(filepath.Join(dir, "gateway.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		lock.Close()
		return nil, errors.New("gateway is already running")
	}
	opened := false
	defer func() {
		if !opened {
			lock.Close()
		}
	}()
	pepper, err := loadPepper(filepath.Join(dir, "pair-pepper"))
	if err != nil {
		return nil, err
	}
	path := filepath.Join(dir, "watch-gateway.db")
	// Create mode before opening SQLite so DB, WAL and SHM inherit private perms.
	fi, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	stat, e := fi.Stat()
	fi.Close()
	if e != nil || !stat.Mode().IsRegular() || stat.Mode().Perm()&0077 != 0 {
		return nil, errors.New("database must be private")
	}
	u := url.URL{Scheme: "file", Path: path}
	q := u.Query()
	q.Set("_txlock", "immediate")
	q.Add("_pragma", "foreign_keys(1)")
	q.Add("_pragma", "busy_timeout(5000)")
	q.Add("_pragma", "journal_mode(WAL)")
	q.Add("_pragma", "synchronous(FULL)")
	u.RawQuery = q.Encode()
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	s := &Store{db: db, pepper: pepper, lock: lock}
	if err = s.init(); err != nil {
		db.Close()
		return nil, err
	}
	opened = true
	return s, nil
}
func loadPepper(path string) ([]byte, error) {
	b := make([]byte, 32)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err == nil {
		if _, err = io.ReadFull(rand.Reader, b); err == nil {
			_, err = f.Write(b)
		}
		if err == nil {
			err = f.Sync()
		}
		closeErr := f.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			return nil, err
		}
		return b, nil
	}
	if !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	f, err = os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Size() != 32 {
		return nil, errors.New("invalid pairing pepper file")
	}
	_, err = io.ReadFull(f, b)
	return b, err
}
func (s *Store) init() error {
	ctx := context.Background()
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return e
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(ctx, schema); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "INSERT OR IGNORE INTO meta VALUES ('schema_version','1'),('gateway_id',?),('config_revision','0'),('config_hash','')", uuid.NewString()); e != nil {
		return e
	}
	var version string
	if e = tx.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='schema_version'").Scan(&version); e != nil || version != "1" {
		return errors.New("unsupported database schema")
	}
	if e = tx.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='gateway_id'").Scan(&s.GatewayID); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "UPDATE operations SET status='unknown',http_status=200,code='restart_unknown',message='operation result unknown after restart',updated_at=? WHERE status='pending'", time.Now().Unix()); e != nil {
		return e
	}
	return tx.Commit()
}
func (s *Store) Close() error {
	e := s.db.Close()
	clear(s.pepper)
	if s.lock != nil {
		s.lock.Close()
	}
	return e
}
func (s *Store) Revision(ctx context.Context, hash string) (int64, error) {
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return 0, e
	}
	defer tx.Rollback()
	var old string
	var rev int64
	if e = tx.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='config_hash'").Scan(&old); e != nil {
		return 0, e
	}
	if e = tx.QueryRowContext(ctx, "SELECT CAST(value AS INTEGER) FROM meta WHERE key='config_revision'").Scan(&rev); e != nil {
		return 0, e
	}
	if old != hash {
		rev++
		if _, e = tx.ExecContext(ctx, "UPDATE meta SET value=? WHERE key='config_hash'", hash); e != nil {
			return 0, e
		}
		if _, e = tx.ExecContext(ctx, "UPDATE meta SET value=? WHERE key='config_revision'", rev); e != nil {
			return 0, e
		}
	}
	return rev, tx.Commit()
}
func hash(v string) string { b := sha256.Sum256([]byte(v)); return hex.EncodeToString(b[:]) }
func (s *Store) codeHash(code string) string {
	mac := hmac.New(sha256.New, s.pepper)
	mac.Write([]byte(code))
	return hex.EncodeToString(mac.Sum(nil))
}
func randomToken() (string, error) {
	b := make([]byte, 32)
	if _, e := io.ReadFull(rand.Reader, b); e != nil {
		return "", e
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}
func audit(ctx context.Context, tx *sql.Tx, actor, event, target, outcome string) error {
	_, e := tx.ExecContext(ctx, "INSERT INTO audit_logs(ts,actor,event,target,outcome) VALUES(?,?,?,?,?)", time.Now().Unix(), actor, event, target, outcome)
	return e
}
func (s *Store) CreateCode(ctx context.Context, grants Grants, ttl int, now time.Time) (string, error) {
	if len(grants) == 0 || ttl < 30 || ttl > 300 {
		return "", ErrForbidden
	}
	n, e := rand.Int(rand.Reader, big.NewInt(1000000))
	if e != nil {
		return "", e
	}
	code := fmt.Sprintf("%06d", n.Int64())
	b, e := json.Marshal(grants)
	if e != nil {
		return "", e
	}
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return "", e
	}
	defer tx.Rollback()
	// Only one outstanding code exists. Wrong guesses count against that
	// code regardless of the supplied device identifier or guessed digits.
	if _, e = tx.ExecContext(ctx, "INSERT INTO pair_codes(id,code_hash,expires_at,attempts,grants,consumed) VALUES(1,?,?,0,?,0) ON CONFLICT(id) DO UPDATE SET code_hash=excluded.code_hash,expires_at=excluded.expires_at,attempts=0,grants=excluded.grants,consumed=0", s.codeHash(code), now.Unix()+int64(ttl), string(b)); e != nil {
		return "", e
	}
	if e = audit(ctx, tx, "admin", "pair_created", "", "ok"); e != nil {
		return "", e
	}
	if e = tx.Commit(); e != nil {
		return "", e
	}
	return code, nil
}
func (s *Store) Pair(ctx context.Context, code, clientID, name string, ttl int, now time.Time) (Device, string, error) {
	var device Device
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return device, "", e
	}
	defer tx.Rollback()
	var ch, grants string
	var expires int64
	var attempts, consumed int
	e = tx.QueryRowContext(ctx, "SELECT code_hash,expires_at,attempts,grants,consumed FROM pair_codes WHERE id=1").Scan(&ch, &expires, &attempts, &grants, &consumed)
	if errors.Is(e, sql.ErrNoRows) {
		return device, "", ErrPair
	}
	if e != nil {
		return device, "", e
	}
	if expires <= now.Unix() || attempts >= 5 || consumed != 0 {
		return device, "", ErrPair
	}
	if !hmac.Equal([]byte(ch), []byte(s.codeHash(code))) {
		if _, e = tx.ExecContext(ctx, "UPDATE pair_codes SET attempts=attempts+1 WHERE id=1"); e != nil {
			return device, "", e
		}
		if e = audit(ctx, tx, "anonymous", "pair_fail", "", "denied"); e != nil {
			return device, "", e
		}
		if e = tx.Commit(); e != nil {
			return device, "", e
		}
		return device, "", ErrPair
	}
	token, e := randomToken()
	if e != nil {
		return device, "", e
	}
	device = Device{ID: uuid.NewString(), Name: name, ExpiresAt: now.Unix() + int64(ttl)}
	if e = json.Unmarshal([]byte(grants), &device.Grants); e != nil {
		return device, "", e
	}
	// Pairing a client again invalidates its earlier tokens yet assigns a fresh
	// server device ID so an unrelated old operation is never inherited.
	if _, e = tx.ExecContext(ctx, "UPDATE devices SET revoked_at=? WHERE client_id=? AND revoked_at IS NULL", now.Unix(), clientID); e != nil {
		return device, "", e
	}
	if _, e = tx.ExecContext(ctx, "INSERT INTO devices(device_id,client_id,name,token_hash,created_at,expires_at,grants) VALUES(?,?,?,?,?,?,?)", device.ID, clientID, name, hash(token), now.Unix(), device.ExpiresAt, grants); e != nil {
		return device, "", e
	}
	if _, e = tx.ExecContext(ctx, "UPDATE pair_codes SET consumed=1 WHERE id=1"); e != nil {
		return device, "", e
	}
	if e = audit(ctx, tx, device.ID, "pair_ok", "", "ok"); e != nil {
		return device, "", e
	}
	if e = tx.Commit(); e != nil {
		return Device{}, "", e
	}
	return device, token, nil
}
func scanDevice(row interface{ Scan(...any) error }) (Device, error) {
	var d Device
	var grants string
	e := row.Scan(&d.ID, &d.Name, &d.ExpiresAt, &d.RevokedAt, &grants)
	if e != nil {
		return d, e
	}
	e = json.Unmarshal([]byte(grants), &d.Grants)
	return d, e
}
func (s *Store) Auth(ctx context.Context, token string, now time.Time) (Device, error) {
	var d Device
	if len(token) != 43 {
		return d, ErrUnauthorized
	}
	d, e := scanDevice(s.db.QueryRowContext(ctx, "SELECT device_id,name,expires_at,revoked_at,grants FROM devices WHERE token_hash=?", hash(token)))
	if errors.Is(e, sql.ErrNoRows) {
		return Device{}, ErrUnauthorized
	}
	if e != nil {
		return Device{}, e
	}
	if d.RevokedAt != nil || d.ExpiresAt <= now.Unix() {
		return Device{}, ErrUnauthorized
	}
	return d, nil
}
func (s *Store) Device(ctx context.Context, id string, now time.Time) (Device, error) {
	d, e := scanDevice(s.db.QueryRowContext(ctx, "SELECT device_id,name,expires_at,revoked_at,grants FROM devices WHERE device_id=?", id))
	if errors.Is(e, sql.ErrNoRows) {
		return Device{}, ErrUnauthorized
	}
	if e != nil {
		return Device{}, e
	}
	if d.RevokedAt != nil || d.ExpiresAt <= now.Unix() {
		return Device{}, ErrUnauthorized
	}
	return d, nil
}
func (s *Store) Devices(ctx context.Context) ([]Device, error) {
	rows, e := s.db.QueryContext(ctx, "SELECT device_id,name,expires_at,revoked_at,grants FROM devices ORDER BY created_at DESC LIMIT 200")
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	out := []Device{}
	for rows.Next() {
		d, e := scanDevice(rows)
		if e != nil {
			return nil, e
		}
		out = append(out, d)
	}
	return out, rows.Err()
}
func (s *Store) Revoke(ctx context.Context, id string, now time.Time) error {
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return e
	}
	defer tx.Rollback()
	r, e := tx.ExecContext(ctx, "UPDATE devices SET revoked_at=COALESCE(revoked_at,?) WHERE device_id=?", now.Unix(), id)
	if e != nil {
		return e
	}
	n, e := r.RowsAffected()
	if e != nil {
		return e
	}
	if n == 0 {
		return ErrNotFound
	}
	if e = audit(ctx, tx, "admin", "device_revoked", id, "ok"); e != nil {
		return e
	}
	return tx.Commit()
}
func (s *Store) Grant(ctx context.Context, id string, grants Grants) error {
	b, e := json.Marshal(grants)
	if e != nil {
		return e
	}
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return e
	}
	defer tx.Rollback()
	r, e := tx.ExecContext(ctx, "UPDATE devices SET grants=? WHERE device_id=? AND revoked_at IS NULL", string(b), id)
	if e != nil {
		return e
	}
	n, e := r.RowsAffected()
	if e != nil {
		return e
	}
	if n == 0 {
		return ErrNotFound
	}
	if e = audit(ctx, tx, "admin", "device_grants", id, "ok"); e != nil {
		return e
	}
	return tx.Commit()
}

const operationCols = "request_id,action_id,fingerprint,status,http_status,code,message,created_at,updated_at"

func scanOp(row interface{ Scan(...any) error }) (Operation, error) {
	var o Operation
	e := row.Scan(&o.RequestID, &o.ActionID, &o.Fingerprint, &o.Status, &o.HTTPStatus, &o.Code, &o.Message, &o.CreatedAt, &o.UpdatedAt)
	if errors.Is(e, sql.ErrNoRows) {
		e = ErrNotFound
	}
	return o, e
}
func (s *Store) Operation(ctx context.Context, id, request string) (Operation, error) {
	return scanOp(s.db.QueryRowContext(ctx, "SELECT "+operationCols+" FROM operations WHERE device_id=? AND request_id=?", id, request))
}
func (s *Store) Reserve(ctx context.Context, device, request, action, fp string, ttl int, now time.Time) (Operation, bool, error) {
	var o Operation
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return o, false, e
	}
	defer tx.Rollback()
	o, e = scanOp(tx.QueryRowContext(ctx, "SELECT "+operationCols+" FROM operations WHERE device_id=? AND request_id=?", device, request))
	if e == nil {
		if o.Fingerprint != fp {
			return o, false, ErrConflict
		}
		return o, false, nil
	}
	if !errors.Is(e, ErrNotFound) {
		return o, false, e
	}
	t := now.Unix()
	o = Operation{RequestID: request, ActionID: action, Fingerprint: fp, Status: "pending", HTTPStatus: 202, CreatedAt: t, UpdatedAt: t}
	if _, e = tx.ExecContext(ctx, "INSERT INTO operations(device_id,request_id,action_id,fingerprint,status,http_status,created_at,updated_at,expires_at) VALUES(?,?,?,?,?,?,?,?,?)", device, request, action, fp, o.Status, o.HTTPStatus, t, t, t+int64(ttl)); e != nil {
		return o, false, e
	}
	if e = audit(ctx, tx, device, "action_reserved", action, "pending"); e != nil {
		return o, false, e
	}
	if e = tx.Commit(); e != nil {
		return o, false, e
	}
	return o, true, nil
}
func (s *Store) Finish(ctx context.Context, id string, o Operation, status string, httpStatus int, code, msg string, now time.Time) (Operation, error) {
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return o, e
	}
	defer tx.Rollback()
	r, e := tx.ExecContext(ctx, "UPDATE operations SET status=?,http_status=?,code=?,message=?,updated_at=? WHERE device_id=? AND request_id=? AND status='pending'", status, httpStatus, code, msg, now.Unix(), id, o.RequestID)
	if e != nil {
		return o, e
	}
	n, e := r.RowsAffected()
	if e != nil {
		return o, e
	}
	if n == 1 {
		if e = audit(ctx, tx, id, "action_result", o.ActionID, status); e != nil {
			return o, e
		}
	}
	result, e := scanOp(tx.QueryRowContext(ctx, "SELECT "+operationCols+" FROM operations WHERE device_id=? AND request_id=?", id, o.RequestID))
	if e != nil {
		return o, e
	}
	if e = tx.Commit(); e != nil {
		return o, e
	}
	return result, nil
}

// Cleanup never deletes a pending operation; terminal records remain at least
// the configured window. Audit retention is bounded without deleting recent records.
func (s *Store) Cleanup(ctx context.Context, now time.Time) error {
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return e
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(ctx, "DELETE FROM operations WHERE status!='pending' AND expires_at<=?", now.Unix()); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "DELETE FROM audit_logs WHERE ts<?", now.Add(-30*24*time.Hour).Unix()); e != nil {
		return e
	}
	return tx.Commit()
}
