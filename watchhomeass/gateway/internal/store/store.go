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
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	_ "modernc.org/sqlite"
)

const (
	RoleWatch = "watch"
	RolePhone = "phone"
)

func ValidRole(role string) bool {
	return role == RoleWatch || role == RolePhone
}

var (
	ErrUnauthorized = errors.New("unauthorized")
	ErrForbidden    = errors.New("forbidden")
	ErrPair         = errors.New("invalid, expired or locked pairing code")
	ErrNotFound     = errors.New("not found")
	ErrConflict     = errors.New("idempotency conflict")
	ErrInvalidCard  = errors.New("invalid flash card")
	ErrCardLimit    = errors.New("flash card limit exceeded")
)

type Grants map[string]string
type Device struct {
	ID        string `json:"deviceId"`
	Name      string `json:"deviceName"`
	Role      string `json:"role"`
	ExpiresAt int64  `json:"expiresAt"`
	RevokedAt *int64 `json:"revokedAt,omitempty"`
	Grants    Grants `json:"grants"`
}
type FlashCard struct {
	EventMS     int64  `json:"-"`
	EventID     string `json:"-"`
	ID          string `json:"id"`
	DedupeKey   string `json:"dedupeKey,omitempty"`
	Category    string `json:"category"`
	Title       string `json:"title"`
	PrimaryCode string `json:"primaryCode"`
	Detail      string `json:"detail,omitempty"`
	Source      string `json:"source"`
	CreatedAt   int64  `json:"createdAt"`
	UpdatedAt   int64  `json:"updatedAt"`
	ExpiresAt   int64  `json:"expiresAt"`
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
CREATE TABLE IF NOT EXISTS pair_codes(id INTEGER PRIMARY KEY CHECK(id=1),code_hash TEXT NOT NULL,expires_at INTEGER NOT NULL,attempts INTEGER NOT NULL DEFAULT 0,grants TEXT NOT NULL,consumed INTEGER NOT NULL DEFAULT 0,role TEXT NOT NULL DEFAULT 'watch');
CREATE TABLE IF NOT EXISTS devices(device_id TEXT PRIMARY KEY,client_id TEXT NOT NULL,name TEXT NOT NULL,token_hash TEXT NOT NULL UNIQUE,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,revoked_at INTEGER,grants TEXT NOT NULL,role TEXT NOT NULL DEFAULT 'watch');
CREATE INDEX IF NOT EXISTS idx_device_client ON devices(client_id);
CREATE TABLE IF NOT EXISTS operations(device_id TEXT NOT NULL REFERENCES devices(device_id),request_id TEXT NOT NULL,action_id TEXT NOT NULL,fingerprint TEXT NOT NULL,status TEXT NOT NULL CHECK(status IN ('pending','succeeded','failed','unknown')),http_status INTEGER NOT NULL,code TEXT NOT NULL DEFAULT '',message TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,PRIMARY KEY(device_id,request_id));
CREATE INDEX IF NOT EXISTS idx_ops_expiry ON operations(expires_at);
CREATE TABLE IF NOT EXISTS audit_logs(id INTEGER PRIMARY KEY AUTOINCREMENT,ts INTEGER NOT NULL,actor TEXT NOT NULL,event TEXT NOT NULL,target TEXT NOT NULL,outcome TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS flash_clock(key_hash TEXT PRIMARY KEY,latest INTEGER NOT NULL,barrier INTEGER NOT NULL,event_id TEXT NOT NULL,expires_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS mail_fetch(mailbox TEXT NOT NULL,uid INTEGER NOT NULL,first_seen INTEGER NOT NULL,last_try INTEGER NOT NULL,PRIMARY KEY(mailbox,uid));
CREATE TABLE IF NOT EXISTS mail_queue(seq INTEGER PRIMARY KEY,mailbox TEXT NOT NULL,uid TEXT NOT NULL,payload TEXT NOT NULL,expires_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_mail_pending ON mail_queue(mailbox,seq);
CREATE TABLE IF NOT EXISTS flash_cards(id TEXT PRIMARY KEY,dedupe_key TEXT NOT NULL DEFAULT '',category TEXT NOT NULL CHECK(category IN ('parcel','train','movie','hospital','note')),title TEXT NOT NULL,primary_code TEXT NOT NULL,detail TEXT NOT NULL DEFAULT '',source TEXT NOT NULL CHECK(source IN ('phone_auto','phone_share','mail_163')),created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,expires_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_flash_expiry ON flash_cards(expires_at);
CREATE INDEX IF NOT EXISTS idx_flash_dedupe ON flash_cards(dedupe_key) WHERE dedupe_key != '';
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
	if e = ensureColumn(ctx, tx, "pair_codes", "role", "TEXT NOT NULL DEFAULT 'watch'"); e != nil {
		return e
	}
	if e = ensureColumn(ctx, tx, "devices", "role", "TEXT NOT NULL DEFAULT 'watch'"); e != nil {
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
func ensureColumn(ctx context.Context, tx *sql.Tx, table, column, def string) error {
	rows, e := tx.QueryContext(ctx, "PRAGMA table_info("+table+")")
	if e != nil {
		return e
	}
	defer rows.Close()
	for rows.Next() {
		var cid int
		var name, typ string
		var notnull, pk int
		var dflt sql.NullString
		if e = rows.Scan(&cid, &name, &typ, &notnull, &dflt, &pk); e != nil {
			return e
		}
		if name == column {
			return nil
		}
	}
	if e = rows.Err(); e != nil {
		return e
	}
	_, e = tx.ExecContext(ctx, "ALTER TABLE "+table+" ADD COLUMN "+column+" "+def)
	return e
}
func (s *Store) CreateCode(ctx context.Context, grants Grants, ttl int, now time.Time) (string, error) {
	return s.CreateCodeWithRole(ctx, RoleWatch, grants, ttl, now)
}
func (s *Store) CreateCodeWithRole(ctx context.Context, role string, grants Grants, ttl int, now time.Time) (string, error) {
	if !ValidRole(role) || ttl < 30 || ttl > 300 {
		return "", ErrForbidden
	}
	if role == RoleWatch && len(grants) == 0 {
		return "", ErrForbidden
	}
	if grants == nil {
		grants = Grants{}
	}
	if role == RolePhone {
		grants = Grants{}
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
	if _, e = tx.ExecContext(ctx, "INSERT INTO pair_codes(id,code_hash,expires_at,attempts,grants,consumed,role) VALUES(1,?,?,0,?,0,?) ON CONFLICT(id) DO UPDATE SET code_hash=excluded.code_hash,expires_at=excluded.expires_at,attempts=0,grants=excluded.grants,consumed=0,role=excluded.role", s.codeHash(code), now.Unix()+int64(ttl), string(b), role); e != nil {
		return "", e
	}
	if e = audit(ctx, tx, "admin", "pair_created", role, "ok"); e != nil {
		return "", e
	}
	if e = tx.Commit(); e != nil {
		return "", e
	}
	return code, nil
}
func (s *Store) Pair(ctx context.Context, code, clientID, name string, ttl int, now time.Time) (Device, string, error) {
	return s.PairForRole(ctx, code, clientID, name, ttl, now, "")
}

func (s *Store) PairForRole(ctx context.Context, code, clientID, name string, ttl int, now time.Time, expected string) (Device, string, error) {
	var device Device
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return device, "", e
	}
	defer tx.Rollback()
	var ch, grants, role string
	var expires int64
	var attempts, consumed int
	e = tx.QueryRowContext(ctx, "SELECT code_hash,expires_at,attempts,grants,consumed,role FROM pair_codes WHERE id=1").Scan(&ch, &expires, &attempts, &grants, &consumed, &role)
	if errors.Is(e, sql.ErrNoRows) {
		return device, "", ErrPair
	}
	if e != nil {
		return device, "", e
	}
	if !ValidRole(role) {
		return device, "", ErrPair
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
	if expected != "" && expected != role {
		return device, "", ErrPair
	}
	token, e := randomToken()
	if e != nil {
		return device, "", e
	}
	device = Device{ID: uuid.NewString(), Name: name, Role: role, ExpiresAt: now.Unix() + int64(ttl)}
	if e = json.Unmarshal([]byte(grants), &device.Grants); e != nil {
		return device, "", e
	}
	// Pairing a client again invalidates its earlier tokens yet assigns a fresh
	// server device ID so an unrelated old operation is never inherited.
	if _, e = tx.ExecContext(ctx, "UPDATE devices SET revoked_at=? WHERE client_id=? AND revoked_at IS NULL", now.Unix(), clientID); e != nil {
		return device, "", e
	}
	if _, e = tx.ExecContext(ctx, "INSERT INTO devices(device_id,client_id,name,token_hash,created_at,expires_at,grants,role) VALUES(?,?,?,?,?,?,?,?)", device.ID, clientID, name, hash(token), now.Unix(), device.ExpiresAt, grants, role); e != nil {
		return device, "", e
	}
	if _, e = tx.ExecContext(ctx, "UPDATE pair_codes SET consumed=1 WHERE id=1"); e != nil {
		return device, "", e
	}
	if e = audit(ctx, tx, device.ID, "pair_ok", role, "ok"); e != nil {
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
	e := row.Scan(&d.ID, &d.Name, &d.Role, &d.ExpiresAt, &d.RevokedAt, &grants)
	if e != nil {
		return d, e
	}
	if !ValidRole(d.Role) {
		d.Role = RoleWatch
	}
	e = json.Unmarshal([]byte(grants), &d.Grants)
	return d, e
}
func (s *Store) Auth(ctx context.Context, token string, now time.Time) (Device, error) {
	var d Device
	if len(token) != 43 {
		return d, ErrUnauthorized
	}
	d, e := scanDevice(s.db.QueryRowContext(ctx, "SELECT device_id,name,role,expires_at,revoked_at,grants FROM devices WHERE token_hash=?", hash(token)))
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
	d, e := scanDevice(s.db.QueryRowContext(ctx, "SELECT device_id,name,role,expires_at,revoked_at,grants FROM devices WHERE device_id=?", id))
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
	rows, e := s.db.QueryContext(ctx, "SELECT device_id,name,role,expires_at,revoked_at,grants FROM devices ORDER BY created_at DESC LIMIT 200")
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
	r, e := tx.ExecContext(ctx, "UPDATE devices SET grants=? WHERE device_id=? AND revoked_at IS NULL AND role='watch'", string(b), id)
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

const (
	MaxActiveFlashCards = 32
	MaxFlashCardTTLSec  = 16 * 24 * 3600
)

func validFlashCategory(v string) bool {
	switch v {
	case "parcel", "train", "movie", "hospital", "note":
		return true
	default:
		return false
	}
}
func validFlashSource(v string) bool {
	switch v {
	case "phone_auto", "phone_share", "mail_163":
		return true
	default:
		return false
	}
}
func cleanSingleLine(v string, maxRunes int) (string, bool) {
	v = strings.TrimSpace(v)
	if strings.ContainsAny(v, "\r\n\t") || utf8.RuneCountInString(v) > maxRunes {
		return "", false
	}
	return v, true
}
func sanitizeFlashCard(c FlashCard, now time.Time) (FlashCard, error) {
	if !validFlashCategory(c.Category) || !validFlashSource(c.Source) {
		return FlashCard{}, ErrInvalidCard
	}
	title, ok := cleanSingleLine(c.Title, 48)
	if !ok || title == "" {
		return FlashCard{}, ErrInvalidCard
	}
	code, ok := cleanSingleLine(c.PrimaryCode, 64)
	if !ok || code == "" {
		return FlashCard{}, ErrInvalidCard
	}
	detail, ok := cleanSingleLine(c.Detail, 96)
	if !ok {
		return FlashCard{}, ErrInvalidCard
	}
	dedupe, ok := cleanSingleLine(c.DedupeKey, 96)
	if !ok {
		return FlashCard{}, ErrInvalidCard
	}
	nowUnix := now.Unix()
	if c.ExpiresAt <= nowUnix || c.ExpiresAt > nowUnix+MaxFlashCardTTLSec {
		return FlashCard{}, ErrInvalidCard
	}
	c.Title = title
	c.PrimaryCode = code
	c.Detail = detail
	c.DedupeKey = dedupe
	return c, nil
}

var seatPattern = regexp.MustCompile(`[0-9]{1,2}车([0-9]{1,3}[A-Fa-f]?|无座|上铺|中铺|下铺)`)

func TrainSeats(value string) []string {
	var seats []string
	for _, seat := range seatPattern.FindAllString(strings.ToUpper(value), -1) {
		if !slices.Contains(seats, seat) {
			seats = append(seats, seat)
		}
	}
	return seats
}

func trainDetail(old, incoming string) string {
	var info, gate string
	var check bool
	for _, part := range strings.Split(old+" · "+incoming, " · ") {
		switch {
		case strings.HasPrefix(part, "检票口"):
			gate = part
		case part == "退票待核对":
			check = true
		case part != "" && (info == "" || strings.Contains(part, ":")):
			info = part
		}
	}
	info = mergeFlashDetail(info, gate)
	if check {
		info = mergeFlashDetail(info, "退票待核对")
	}
	return info
}

func mergeFlashDetail(oldDetail, newDetail string) string {
	if newDetail == "" {
		return oldDetail
	}
	if oldDetail == "" || oldDetail == newDetail || strings.Contains(newDetail, oldDetail) {
		return newDetail
	}
	if strings.Contains(oldDetail, newDetail) {
		return oldDetail
	}
	merged := oldDetail + " · " + newDetail
	if utf8.RuneCountInString(merged) <= 96 {
		return merged
	}
	return newDetail
}
func scanFlashCard(row interface{ Scan(...any) error }) (FlashCard, error) {
	var c FlashCard
	e := row.Scan(&c.ID, &c.DedupeKey, &c.Category, &c.Title, &c.PrimaryCode, &c.Detail, &c.Source, &c.CreatedAt, &c.UpdatedAt, &c.ExpiresAt)
	if errors.Is(e, sql.ErrNoRows) {
		e = ErrNotFound
	}
	return c, e
}

const flashCols = "id,dedupe_key,category,title,primary_code,detail,source,created_at,updated_at,expires_at"

func (s *Store) UpsertFlashCard(ctx context.Context, card FlashCard, actor string, now time.Time) (FlashCard, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return FlashCard{}, err
	}
	defer tx.Rollback()
	saved, err := upsertFlash(ctx, tx, card, actor, now)
	if err != nil {
		return FlashCard{}, err
	}
	return saved, tx.Commit()
}

func upsertFlash(ctx context.Context, tx *sql.Tx, card FlashCard, actor string, now time.Time) (FlashCard, error) {
	c, err := sanitizeFlashCard(card, now)
	if err != nil {
		return FlashCard{}, err
	}
	t := now.Unix()
	var e error
	if _, e = tx.ExecContext(ctx, "DELETE FROM flash_cards WHERE expires_at<=?", t); e != nil {
		return FlashCard{}, e
	}
	if c.DedupeKey != "" {
		if c.EventMS > 0 {
			if err := advanceClock(ctx, tx, c.DedupeKey, c.EventMS, c.EventID, false, now); err != nil {
				return FlashCard{}, err
			}
		}
		existing, e := scanFlashCard(tx.QueryRowContext(ctx, "SELECT "+flashCols+" FROM flash_cards WHERE dedupe_key=? AND expires_at>? ORDER BY updated_at DESC LIMIT 1", c.DedupeKey, t))
		if e == nil {
			mergedDetail := mergeFlashDetail(existing.Detail, c.Detail)
			expiresAt := c.ExpiresAt
			if existing.ExpiresAt > expiresAt {
				expiresAt = existing.ExpiresAt
			}
			primaryCode := c.PrimaryCode
			title := c.Title
			if c.Category == "hospital" {
				mergedDetail = c.Detail
			}
			if existing.Category == "train" && c.Category == "train" {
				if strings.Contains(existing.Title, "→") && !strings.Contains(title, "→") {
					title = existing.Title
				}
				mergedDetail = trainDetail(existing.Detail, c.Detail)
				seats := TrainSeats(existing.PrimaryCode + "、" + c.PrimaryCode)
				if len(seats) > 0 {
					primaryCode = strings.Join(seats, "、")
					if utf8.RuneCountInString(primaryCode) > 64 {
						return FlashCard{}, ErrInvalidCard
					}
				}
			}
			if primaryCode == "" {
				primaryCode = existing.PrimaryCode
			}
			if title == "" {
				title = existing.Title
			}
			if _, e = tx.ExecContext(ctx, "UPDATE flash_cards SET category=?,title=?,primary_code=?,detail=?,source=?,updated_at=?,expires_at=? WHERE id=?", c.Category, title, primaryCode, mergedDetail, c.Source, t, expiresAt, existing.ID); e != nil {
				return FlashCard{}, e
			}
			if e = audit(ctx, tx, actor, "flash_upsert", c.Category, "updated"); e != nil {
				return FlashCard{}, e
			}
			existing.Category = c.Category
			existing.Title = title
			existing.PrimaryCode = primaryCode
			existing.Detail = mergedDetail
			existing.Source = c.Source
			existing.UpdatedAt = t
			existing.ExpiresAt = expiresAt
			return existing, nil
		}
		if !errors.Is(e, ErrNotFound) {
			return FlashCard{}, e
		}
	}
	var count int
	if e = tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM flash_cards WHERE expires_at>?", t).Scan(&count); e != nil {
		return FlashCard{}, e
	}
	if count >= MaxActiveFlashCards {
		return FlashCard{}, ErrCardLimit
	}
	c.ID = uuid.NewString()
	c.CreatedAt = t
	c.UpdatedAt = t
	if _, e = tx.ExecContext(ctx, "INSERT INTO flash_cards("+flashCols+") VALUES(?,?,?,?,?,?,?,?,?,?)", c.ID, c.DedupeKey, c.Category, c.Title, c.PrimaryCode, c.Detail, c.Source, c.CreatedAt, c.UpdatedAt, c.ExpiresAt); e != nil {
		return FlashCard{}, e
	}
	if e = audit(ctx, tx, actor, "flash_upsert", c.Category, "created"); e != nil {
		return FlashCard{}, e
	}
	return c, nil
}
func (s *Store) ListActiveFlashCards(ctx context.Context, now time.Time) ([]FlashCard, error) {
	rows, e := s.db.QueryContext(ctx, "SELECT "+flashCols+" FROM flash_cards WHERE expires_at>? ORDER BY updated_at DESC, created_at DESC LIMIT ?", now.Unix(), MaxActiveFlashCards)
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	out := []FlashCard{}
	for rows.Next() {
		c, e := scanFlashCard(rows)
		if e != nil {
			return nil, e
		}
		out = append(out, c)
	}
	return out, rows.Err()
}
func (c FlashCard) Version() string {
	b, _ := json.Marshal(c)
	return hash(string(b))
}

func (s *Store) DeleteFlashCard(ctx context.Context, id, actor string) error {
	return s.DeleteCardVersion(ctx, id, actor, "")
}

func (s *Store) DeleteCardVersion(ctx context.Context, id, actor, version string) error {
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return e
	}
	defer tx.Rollback()
	c, err := scanFlashCard(tx.QueryRowContext(ctx, "SELECT "+flashCols+" FROM flash_cards WHERE id=?", id))
	if err != nil {
		return err
	}
	if version != "" && c.Version() != version {
		return ErrConflict
	}
	if c.DedupeKey != "" {
		now := time.Now()
		if err := advanceClock(ctx, tx, c.DedupeKey, now.UnixMilli(), "", true, now); err != nil {
			return err
		}
	}
	r, e := tx.ExecContext(ctx, "DELETE FROM flash_cards WHERE id=?", id)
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
	if e = audit(ctx, tx, actor, "flash_delete", id, "ok"); e != nil {
		return e
	}
	return tx.Commit()
}

// ApplyMail commits the mailbox cursor with the corresponding card mutation.
func (s *Store) ApplyMail(ctx context.Context, key, cursor string, card *FlashCard, refundKey, refundSeats string, now time.Time) (bool, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	changed := false
	if card != nil {
		if _, err = upsertFlash(ctx, tx, *card, "mail_163", now); err != nil {
			return false, err
		}
		changed = true
	} else if refundKey != "" {
		changed, err = refundTrain(ctx, tx, refundKey, refundSeats, now.Unix())
		if err != nil {
			return false, err
		}
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, cursor); err != nil {
		return false, err
	}
	return changed, tx.Commit()
}

func refundTrain(ctx context.Context, tx *sql.Tx, key, refund string, now int64) (bool, error) {
	c, err := scanFlashCard(tx.QueryRowContext(ctx, "SELECT "+flashCols+" FROM flash_cards WHERE category='train' AND dedupe_key=? AND expires_at>?", key, now))
	if errors.Is(err, ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	seats, removed := TrainSeats(c.PrimaryCode), TrainSeats(refund)
	var keep []string
	for _, seat := range seats {
		if !slices.Contains(removed, seat) {
			keep = append(keep, seat)
		}
	}
	switch {
	case len(removed) == 0 && len(seats) > 1, len(removed) > 0 && len(keep) == len(seats):
		_, err = tx.ExecContext(ctx, "UPDATE flash_cards SET detail=?,updated_at=? WHERE id=?", trainDetail(c.Detail, "退票待核对"), now, c.ID)
	case len(keep) == 0 || len(removed) == 0:
		_, err = tx.ExecContext(ctx, "DELETE FROM flash_cards WHERE id=?", c.ID)
	default:
		_, err = tx.ExecContext(ctx, "UPDATE flash_cards SET primary_code=?,updated_at=? WHERE id=?", strings.Join(keep, "、"), now, c.ID)
	}
	if err != nil {
		return false, err
	}
	return true, audit(ctx, tx, "mail_163", "flash_refund", c.ID, "ok")
}

func (s *Store) DeleteFlashCardByDedupe(ctx context.Context, dedupeKey, actor string) (int64, error) {
	if strings.TrimSpace(dedupeKey) == "" {
		return 0, nil
	}
	tx, e := s.db.BeginTx(ctx, nil)
	if e != nil {
		return 0, e
	}
	defer tx.Rollback()
	r, e := tx.ExecContext(ctx, "DELETE FROM flash_cards WHERE dedupe_key=?", dedupeKey)
	if e != nil {
		return 0, e
	}
	n, e := r.RowsAffected()
	if e != nil {
		return 0, e
	}
	if n > 0 {
		if e = audit(ctx, tx, actor, "flash_delete_dedupe", hash(dedupeKey)[:12], "ok"); e != nil {
			return 0, e
		}
	}
	return n, tx.Commit()
}
func (s *Store) GetMeta(ctx context.Context, key string) (string, error) {
	var v string
	e := s.db.QueryRowContext(ctx, "SELECT value FROM meta WHERE key=?", key).Scan(&v)
	if errors.Is(e, sql.ErrNoRows) {
		return "", ErrNotFound
	}
	return v, e
}
func (s *Store) SetMeta(ctx context.Context, key, value string) error {
	_, e := s.db.ExecContext(ctx, "INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, value)
	return e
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
	if _, e = tx.ExecContext(ctx, "DELETE FROM flash_cards WHERE expires_at<=?", now.Unix()); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "DELETE FROM flash_clock WHERE expires_at<=?", now.Unix()); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "DELETE FROM mail_fetch WHERE first_seen<=?", now.Unix()-MaxFlashCardTTLSec); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "DELETE FROM mail_queue WHERE expires_at<=?", now.Unix()); e != nil {
		return e
	}
	if _, e = tx.ExecContext(ctx, "DELETE FROM audit_logs WHERE ts<?", now.Add(-30*24*time.Hour).Unix()); e != nil {
		return e
	}
	return tx.Commit()
}
