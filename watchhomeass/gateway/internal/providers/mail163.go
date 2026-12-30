package providers

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"mime/quotedprintable"
	"net"
	"net/mail"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/transform"

	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
)

const (
	default163IMAPAddr   = "imap.163.com:993"
	maxMailBytes         = 256 * 1024
	maxMailsPerSync      = 20
	maxHeaderScanPerSync = 120
	mailLookbackDays     = 7
)

// Mail163Status exposes sanitized sync status to the local admin UI.
type Mail163Status struct {
	Enabled     bool   `json:"enabled"`
	Running     bool   `json:"running"`
	LastSyncAt  int64  `json:"lastSyncAt,omitempty"`
	LastResult  string `json:"lastResult"`
	LastError   string `json:"lastError,omitempty"`
	SyncedCount int    `json:"syncedCount"`
}

// Mail163Syncer polls 163 IMAP over TLS (read-only) to extract 12306 train flash cards.
type Mail163Syncer struct {
	cfg      config.Mail163
	password string
	store    *store.Store
	tlsCfg   *tls.Config

	syncMu sync.Mutex
	statMu sync.RWMutex
	status Mail163Status
}

// NewMail163Syncer creates a syncer when mail163 is enabled in config.
func NewMail163Syncer(cfg config.Mail163, configDir string, st *store.Store, tlsCfg *tls.Config) (*Mail163Syncer, error) {
	if !cfg.Enabled {
		return nil, nil
	}
	p := filepath.Join(configDir, cfg.PasswordFile)
	info, err := os.Stat(p)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("mail163 password file must be private (0600)")
	}
	b, err := os.ReadFile(p)
	if err != nil {
		return nil, errors.New("mail163 password unreadable")
	}
	pass := strings.TrimSpace(string(b))
	if pass == "" || strings.ContainsAny(pass, "\r\n") {
		return nil, errors.New("mail163 password invalid")
	}
	if cfg.IMAPAddr == "" {
		cfg.IMAPAddr = default163IMAPAddr
	}
	if cfg.PollIntervalSec == 0 {
		cfg.PollIntervalSec = 300
	}
	return &Mail163Syncer{
		cfg:      cfg,
		password: pass,
		store:    st,
		tlsCfg:   tlsCfg,
		status:   Mail163Status{Enabled: true, LastResult: "idle"},
	}, nil
}

func (m *Mail163Syncer) PollInterval() time.Duration {
	if m == nil || m.cfg.PollIntervalSec <= 0 {
		return 5 * time.Minute
	}
	return time.Duration(m.cfg.PollIntervalSec) * time.Second
}

func (m *Mail163Syncer) Status() Mail163Status {
	if m == nil {
		return Mail163Status{Enabled: false, LastResult: "disabled"}
	}
	m.statMu.RLock()
	defer m.statMu.RUnlock()
	return m.status
}

func (m *Mail163Syncer) SyncStatus() any {
	return m.Status()
}

func (m *Mail163Syncer) TriggerSync(ctx context.Context) (any, error) {
	return m.SyncNow(ctx)
}

func (m *Mail163Syncer) setStatus(running bool, result, errCode string, synced int, now time.Time) {
	m.statMu.Lock()
	defer m.statMu.Unlock()
	m.status.Running = running
	if result != "" {
		m.status.LastResult = result
		m.status.LastError = errCode
		m.status.LastSyncAt = now.Unix()
		m.status.SyncedCount = synced
	}
}

// SyncNow runs one read-only IMAP sync cycle. Safe for concurrent callers.
func (m *Mail163Syncer) SyncNow(ctx context.Context) (Mail163Status, error) {
	if m == nil {
		return Mail163Status{Enabled: false, LastResult: "disabled"}, nil
	}
	if !m.syncMu.TryLock() {
		return m.Status(), errors.New("mail sync already running")
	}
	defer m.syncMu.Unlock()

	now := time.Now()
	m.setStatus(true, "", "", 0, now)
	syncCtx, cancel := context.WithTimeout(ctx, 16*time.Second)
	defer cancel()

	synced, errCode, err := m.runSync(syncCtx, now)
	if err != nil {
		m.setStatus(false, "error", errCode, synced, time.Now())
		return m.Status(), err
	}
	if errCode != "" {
		m.setStatus(false, "partial", errCode, synced, time.Now())
	} else {
		m.setStatus(false, "ok", "", synced, time.Now())
	}
	return m.Status(), nil
}

func (m *Mail163Syncer) cursorKey(validity string) string {
	account := m.cfg.IMAPAddr + "|" + m.cfg.Username
	return fmt.Sprintf("mail163:INBOX:%x:%s", sha256.Sum256([]byte(account)), validity)
}

func pendingUIDs(uids []uint64, last uint64) []uint64 {
	return pendingUIDsLimit(uids, last, maxMailsPerSync)
}

func pendingUIDsLimit(uids []uint64, last uint64, limit int) []uint64 {
	sort.Slice(uids, func(i, j int) bool { return uids[i] < uids[j] })
	var pending []uint64
	for _, u := range uids {
		if u > last {
			pending = append(pending, u)
			last = u
			if len(pending) == limit {
				break
			}
		}
	}
	return pending
}

func (m *Mail163Syncer) runSync(ctx context.Context, now time.Time) (int, string, error) {
	c, err := dialIMAP(ctx, m.cfg.IMAPAddr, m.tlsCfg)
	if err != nil {
		return 0, "connect_failed", errors.New("imap connect failed")
	}
	defer c.close()

	if err := c.login(m.cfg.Username, m.password); err != nil {
		return 0, "auth_failed", errors.New("imap authentication failed")
	}
	// RFC 2971 ID is mandatory on 163.com before EXAMINE/SELECT.
	if err := c.sendID(); err != nil {
		return 0, "imap_id_failed", errors.New("imap ID command failed")
	}
	validity, err := c.examineInbox()
	if err != nil {
		return 0, "imap_examine_failed", errors.New("imap EXAMINE INBOX failed")
	}

	since := now.AddDate(0, 0, -mailLookbackDays)
	uids, err := c.uidSearch12306(since)
	if err != nil {
		return 0, "imap_search_failed", errors.New("imap search failed")
	}
	key := m.cursorKey(validity)
	var last uint64
	rawCursor, err := m.store.GetMeta(ctx, key)
	if err == nil {
		last, err = strconv.ParseUint(rawCursor, 10, 64)
	}
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return 0, "cursor_read_failed", err
	}
	applied, reason, err := m.store.DrainMail(ctx, key, now)
	if err != nil {
		return 0, "queue_read_failed", err
	}
	retry, firstSeen, err := m.store.RetryUID(ctx, key)
	if err != nil {
		return applied, "queue_read_failed", err
	}
	pending := pendingUIDsLimit(uids, last, maxHeaderScanPerSync)
	if retry != 0 {
		pending = append(pending[:min(len(pending), maxHeaderScanPerSync-1)], retry)
	}
	bodyFetched := 0
	skipNew := false
	for _, u := range pending {
		if skipNew && u != retry {
			continue
		}
		cursor := strconv.FormatUint(u, 10)
		failed := func(code string) (int, string, error) {
			if err := m.store.DeferFetch(ctx, key, cursor, now); err != nil {
				return applied, "queue_write_failed", err
			}
			n, _, err := m.store.DrainMail(ctx, key, now)
			return applied + n, code, err
		}
		size, from, subject, err := c.uidFetchMeta(u)
		if err != nil {
			return failed("imap_header_failed")
		}
		var actions []store.MailAction
		if is12306Message(from, subject) && size <= maxMailBytes {
			if u != retry && bodyFetched >= maxMailsPerSync {
				// Keep unprocessed 12306 UIDs above cursor for the next sync cycle.
				skipNew = true
				continue
			}
			bodyFetched++
			raw, err := c.uidFetchBodyPeek(u)
			if err != nil || len(raw) == 0 {
				return failed("imap_body_failed")
			}
			fallback := now
			if u == retry {
				fallback = firstSeen
			}
			from, subject, body, date := parseRawEmail(raw, fallback)
			if is12306Message(from, subject) {
				actions = parseTrips(subject, body, date, now)
				addr, parseErr := mail.ParseAddress(from)
				for i := range actions {
					if actions[i].Refund && (parseErr != nil || !trustedRailSender(addr.Address)) {
						actions[i].Refund, actions[i].Review = false, true
					}
				}
			}
		}
		if err := m.store.EnqueueMail(ctx, key, cursor, actions, now); err != nil {
			return applied, "queue_write_failed", err
		}
	}
	c.logout()
	n, warning, err := m.store.DrainMail(ctx, key, now)
	if err != nil {
		return applied, "card_write_failed", err
	}
	if reason != "invalid_card_skipped" {
		reason = warning
	}
	return applied + n, reason, nil
}

// --- Minimal read-only IMAP4rev1 client (stdlib only) ---

type imapClient struct {
	conn net.Conn
	r    *bufio.Reader
	seq  int
}

func dialIMAP(ctx context.Context, addr string, tlsCfg *tls.Config) (*imapClient, error) {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	cfg := tlsCfg
	if cfg == nil {
		cfg = &tls.Config{MinVersion: tls.VersionTLS12, ServerName: host}
	} else {
		cfg = cfg.Clone()
		if cfg.MinVersion < tls.VersionTLS12 {
			cfg.MinVersion = tls.VersionTLS12
		}
		if cfg.ServerName == "" {
			cfg.ServerName = host
		}
	}
	dialer := &net.Dialer{Timeout: 8 * time.Second}
	rawConn, err := dialer.DialContext(ctx, "tcp", addr)
	if err != nil {
		return nil, err
	}
	if deadline, ok := ctx.Deadline(); ok {
		_ = rawConn.SetDeadline(deadline)
	}
	conn := tls.Client(rawConn, cfg)
	if err := conn.HandshakeContext(ctx); err != nil {
		rawConn.Close()
		return nil, err
	}
	c := &imapClient{conn: conn, r: bufio.NewReaderSize(conn, 16*1024)}
	line, err := c.readLine()
	if err != nil || !strings.HasPrefix(line, "* OK") {
		conn.Close()
		return nil, errors.New("unexpected IMAP greeting")
	}
	return c, nil
}

func (c *imapClient) close() {
	if c.conn != nil {
		_ = c.conn.Close()
	}
}

func (c *imapClient) readLine() (string, error) {
	line, err := c.r.ReadString('\n')
	if err != nil {
		return "", err
	}
	return strings.TrimRight(line, "\r\n"), nil
}

func imapQuote(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return `"` + s + `"`
}

func (c *imapClient) cmd(command string) ([]string, error) {
	c.seq++
	tag := fmt.Sprintf("A%04d", c.seq)
	if _, err := fmt.Fprintf(c.conn, "%s %s\r\n", tag, command); err != nil {
		return nil, err
	}
	var lines []string
	for {
		line, err := c.readLine()
		if err != nil {
			return nil, err
		}
		if strings.HasPrefix(line, tag+" ") {
			rest := strings.TrimPrefix(line, tag+" ")
			if strings.HasPrefix(strings.ToUpper(rest), "OK") {
				return lines, nil
			}
			return lines, errors.New("imap command rejected")
		}
		lines = append(lines, line)
	}
}

func (c *imapClient) login(user, pass string) error {
	_, err := c.cmd("LOGIN " + imapQuote(user) + " " + imapQuote(pass))
	return err
}

func (c *imapClient) sendID() error {
	_, err := c.cmd(`ID ("name" "Watch6Gateway" "version" "1.0" "vendor" "Watch6Bridge")`)
	return err
}

var uidValidityRE = regexp.MustCompile(`(?i)\[UIDVALIDITY ([0-9]+)\]`)

func (c *imapClient) examineInbox() (string, error) {
	lines, err := c.cmd("EXAMINE INBOX")
	if err != nil {
		return "", err
	}
	for _, line := range lines {
		if match := uidValidityRE.FindStringSubmatch(line); len(match) == 2 {
			return match[1], nil
		}
	}
	return "", errors.New("missing UIDVALIDITY")
}

func (c *imapClient) logout() {
	_, _ = c.cmd("LOGOUT")
}

func imapDate(t time.Time) string {
	months := [...]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	return fmt.Sprintf("%02d-%s-%04d", t.Day(), months[t.Month()-1], t.Year())
}

func (c *imapClient) uidSearch12306(since time.Time) ([]uint64, error) {
	// 163.com IMAP silently returns OK with 0 UIDs for FROM queries;
	// fetch all UIDs since the lookback date and filter From/Subject locally.
	dateStr := imapDate(since)
	lines, err := c.cmd("UID SEARCH SINCE " + dateStr)
	if err != nil {
		return nil, err
	}
	var out []uint64
	for _, line := range lines {
		if !strings.HasPrefix(strings.ToUpper(line), "* SEARCH") {
			continue
		}
		fields := strings.Fields(line)[2:]
		for _, f := range fields {
			if u, e := strconv.ParseUint(f, 10, 64); e == nil && u > 0 {
				out = append(out, u)
			}
		}
	}
	return out, nil
}

var imapLiteralRE = regexp.MustCompile(`\{(\d+)\}$`)
var imapSizeRE = regexp.MustCompile(`(?i)RFC822\.SIZE\s+(\d+)`)

func (c *imapClient) uidFetchMeta(uid uint64) (size int, from, subject string, err error) {
	c.seq++
	tag := fmt.Sprintf("A%04d", c.seq)
	if _, err = fmt.Fprintf(c.conn, "%s UID FETCH %d (RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)])\r\n", tag, uid); err != nil {
		return 0, "", "", err
	}
	var hdrPayload []byte
	for {
		line, rerr := c.readLine()
		if rerr != nil {
			return 0, "", "", rerr
		}
		if strings.HasPrefix(line, tag+" ") {
			rest := strings.TrimPrefix(line, tag+" ")
			if strings.HasPrefix(strings.ToUpper(rest), "OK") {
				if len(hdrPayload) > 0 {
					msg, perr := mail.ReadMessage(bytes.NewReader(append(hdrPayload, "\r\n"...)))
					if perr == nil {
						from = decodeHeaderValue(msg.Header.Get("From"))
						subject = decodeHeaderValue(msg.Header.Get("Subject"))
					}
				}
				return size, from, subject, nil
			}
			return 0, "", "", errors.New("imap meta fetch failed")
		}
		if m := imapSizeRE.FindStringSubmatch(line); len(m) == 2 {
			if n, perr := strconv.Atoi(m[1]); perr == nil && n >= 0 {
				size = n
			}
		}
		if m := imapLiteralRE.FindStringSubmatch(line); len(m) == 2 {
			litSize, perr := strconv.Atoi(m[1])
			if perr != nil || litSize < 0 || litSize > 32*1024 {
				return 0, "", "", errors.New("imap header literal out of bounds")
			}
			buf := make([]byte, litSize)
			if _, rerr = io.ReadFull(c.r, buf); rerr != nil {
				return 0, "", "", rerr
			}
			if hdrPayload == nil {
				hdrPayload = buf
			}
		}
	}
}

func (c *imapClient) uidFetchBodyPeek(uid uint64) ([]byte, error) {
	c.seq++
	tag := fmt.Sprintf("A%04d", c.seq)
	if _, err := fmt.Fprintf(c.conn, "%s UID FETCH %d (BODY.PEEK[])\r\n", tag, uid); err != nil {
		return nil, err
	}
	var payload []byte
	for {
		line, err := c.readLine()
		if err != nil {
			return nil, err
		}
		if strings.HasPrefix(line, tag+" ") {
			rest := strings.TrimPrefix(line, tag+" ")
			if strings.HasPrefix(strings.ToUpper(rest), "OK") {
				return payload, nil
			}
			return nil, errors.New("imap fetch failed")
		}
		if m := imapLiteralRE.FindStringSubmatch(line); len(m) == 2 {
			size, err := strconv.Atoi(m[1])
			if err != nil || size < 0 || size > maxMailBytes {
				return nil, errors.New("imap message size out of bounds")
			}
			buf := make([]byte, size)
			if _, err := io.ReadFull(c.r, buf); err != nil {
				return nil, err
			}
			if payload == nil {
				payload = buf
			}
		}
	}
}

// --- Email decoding & 12306 parser ---

var htmlTagRE = regexp.MustCompile(`<[^>]+>`)
var multiSpaceRE = regexp.MustCompile(`[ \t\f\v]+`)

func isGBCharset(charset string) bool {
	c := strings.ToLower(strings.TrimSpace(charset))
	return c == "gbk" || c == "gb2312" || c == "gb18030" || c == "gb_2312" || c == "gb_2312-80" || c == "cp936"
}

func decodeHeaderValue(v string) string {
	dec := &mime.WordDecoder{
		CharsetReader: func(charset string, input io.Reader) (io.Reader, error) {
			if isGBCharset(charset) {
				return transform.NewReader(input, simplifiedchinese.GB18030.NewDecoder()), nil
			}
			return input, nil
		},
	}
	out, err := dec.DecodeHeader(v)
	if err != nil {
		return v
	}
	return out
}

func parseRawEmail(raw []byte, fallback time.Time) (from, subject, body string, date time.Time) {
	date = fallback
	msg, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		return "", "", decodeCharsetBytes("", raw), date
	}
	from = decodeHeaderValue(msg.Header.Get("From"))
	subject = decodeHeaderValue(msg.Header.Get("Subject"))
	if d, err := msg.Header.Date(); err == nil {
		date = d
	}
	ct := msg.Header.Get("Content-Type")
	cte := msg.Header.Get("Content-Transfer-Encoding")
	body = extractBody(ct, cte, msg.Body)
	return from, subject, body, date
}

func extractBody(contentType, transferEnc string, r io.Reader) string {
	if contentType == "" {
		return decodeTransfer(transferEnc, "", r)
	}
	mediaType, params, err := mime.ParseMediaType(contentType)
	if err != nil {
		return decodeTransfer(transferEnc, "", r)
	}
	if strings.HasPrefix(strings.ToLower(mediaType), "multipart/") && params["boundary"] != "" {
		mr := multipart.NewReader(r, params["boundary"])
		var plain, html string
		for i := 0; i < 12; i++ {
			part, err := mr.NextPart()
			if err != nil {
				break
			}
			pct := part.Header.Get("Content-Type")
			pcte := part.Header.Get("Content-Transfer-Encoding")
			text := extractBody(pct, pcte, io.LimitReader(part, maxMailBytes))
			_ = part.Close()
			lower := strings.ToLower(pct)
			if strings.Contains(lower, "text/plain") && plain == "" {
				plain = text
			} else if strings.Contains(lower, "text/html") && html == "" {
				html = stripHTML(text)
			} else if plain == "" && text != "" {
				plain = stripHTML(text)
			}
		}
		if plain != "" {
			return plain
		}
		return html
	}
	text := decodeTransfer(transferEnc, params["charset"], r)
	if strings.Contains(strings.ToLower(mediaType), "html") {
		return stripHTML(text)
	}
	return text
}

func decodeTransfer(enc, charset string, r io.Reader) string {
	limited := io.LimitReader(r, maxMailBytes)
	switch strings.ToLower(strings.TrimSpace(enc)) {
	case "base64":
		b, err := io.ReadAll(base64.NewDecoder(base64.StdEncoding, limited))
		if err == nil {
			return decodeCharsetBytes(charset, b)
		}
	case "quoted-printable":
		b, err := io.ReadAll(quotedprintable.NewReader(limited))
		if err == nil {
			return decodeCharsetBytes(charset, b)
		}
	}
	b, _ := io.ReadAll(limited)
	return decodeCharsetBytes(charset, b)
}

func decodeCharsetBytes(charset string, b []byte) string {
	if isGBCharset(charset) {
		if decoded, err := io.ReadAll(transform.NewReader(bytes.NewReader(b), simplifiedchinese.GB18030.NewDecoder())); err == nil {
			return sanitizeUTF8(decoded)
		}
	}
	if utf8.Valid(b) {
		return string(b)
	}
	if decoded, err := io.ReadAll(transform.NewReader(bytes.NewReader(b), simplifiedchinese.GB18030.NewDecoder())); err == nil && utf8.Valid(decoded) {
		return string(decoded)
	}
	return sanitizeUTF8(b)
}

func sanitizeUTF8(b []byte) string {
	if utf8.Valid(b) {
		return string(b)
	}
	return strings.ToValidUTF8(string(b), "")
}

func stripHTML(s string) string {
	s = htmlTagRE.ReplaceAllString(s, " ")
	s = strings.ReplaceAll(s, "&nbsp;", " ")
	s = strings.ReplaceAll(s, "&amp;", "&")
	s = strings.ReplaceAll(s, "&lt;", "<")
	s = strings.ReplaceAll(s, "&gt;", ">")
	return multiSpaceRE.ReplaceAllString(s, " ")
}

func is12306Message(from, subject string) bool {
	f := strings.ToLower(from)
	s := strings.ToLower(subject)
	return strings.Contains(f, "12306") || strings.Contains(s, "12306") || strings.Contains(subject, "铁路") || strings.Contains(subject, "网上购票")
}

// TrainMailAction represents a parsed 12306 ticket upsert or refund deletion.
type TrainMailAction = store.MailAction

func trustedRailSender(address string) bool {
	address = strings.ToLower(address)
	return address == "12306@rails.com.cn" || strings.HasSuffix(address, "@12306.cn")
}

var (
	trainNoRE       = regexp.MustCompile(`\b([GDCZTKYL]\d{1,4})\b`)
	trainNoCNRE     = regexp.MustCompile(`([GDCZTKYL]\d{1,4})次`)
	fullDateRE      = regexp.MustCompile(`(20\d{2})[年\-/](\d{1,2})[月\-/](\d{1,2})日?`)
	shortDateRE     = regexp.MustCompile(`(\d{1,2})月(\d{1,2})日`)
	departTimeRE    = regexp.MustCompile(`(\d{1,2}):(\d{2})(?:开|发车)?`)
	seatRE          = regexp.MustCompile(`(\d{1,2})车(?:厢)?\s*(\d{1,3}[A-Fa-f]?号?|无座|上铺|中铺|下铺)`)
	stationPairRE   = regexp.MustCompile(`([\p{Han}]{2,8}站)\s*(?:开往|至|—|->|→|-)\s*([\p{Han}]{2,8}站)`)
	gateRE          = regexp.MustCompile(`检票口[:：\s]*([A-Za-z0-9\-]+)`)
	refundConfirmRE = regexp.MustCompile(`(已退票|退票成功|办理退票手续成功|退票业务已办理|成功办理了?退票)`)
)

var refundUncertain = regexp.MustCompile(`失败|未成功|未退票|未完成|未办理|不成功|不予|取消退票|处理中|受理中|审核中|待审核|待确认|申请中|异常|尚未|如果|若已|如已|是否|未能|不能|无法|退票成功后|退票成功前|未确认|未能成功|退票不成功|未实际退票|退票须知|退票规则|退票说明`)
var legTrain = regexp.MustCompile(`[GDCZTKYL][0-9]{1,4}(次|\b)`)
var legDate = regexp.MustCompile(`20\d{2}[年/-]\d{1,2}[月/-]\d{1,2}日?|\d{1,2}月\d{1,2}日?`)

// Group by train occurrence. A date between trains belongs to the next
// leg in date-first itineraries. Same-day transfers inherit the last date.
func parseTrips(subject, body string, date, now time.Time) []store.MailAction {
	// C3 and D2 are also valid gate labels. Mask them without moving byte offsets.
	masked := gateRE.ReplaceAllStringFunc(body, func(gate string) string {
		return strings.Repeat(" ", len(gate))
	})
	matches := legTrain.FindAllStringIndex(masked, 33)
	if len(matches) > 32 {
		return nil
	}
	if len(matches) == 0 {
		matches = [][]int{{0, 0}}
	} else if len(matches) > 1 {
		subject = legTrain.ReplaceAllString(legDate.ReplaceAllString(subject, ""), "")
	}
	dateFirst := legDate.MatchString(body[:matches[0][0]])
	start, inherited := 0, ""
	var actions []store.MailAction
	for i, match := range matches {
		end := len(body)
		if i+1 < len(matches) {
			end = matches[i+1][0]
			if dateFirst {
				if loc := legDate.FindStringIndex(body[match[1]:end]); loc != nil {
					end = match[1] + loc[0]
				}
			}
		}
		part := body[start:end]
		start = end
		if d := legDate.FindString(part); d != "" {
			inherited = d
		} else {
			part = inherited + " " + part
		}
		if a := Parse12306Mail(subject, part, date, now); a != nil {
			a.EventMS = min(date.UnixMilli(), now.UnixMilli())
			actions = append(actions, *a)
		}
	}
	return actions
}

// Parse12306Mail extracts structured train flash card or refund action from 12306 mail text.
func Parse12306Mail(subject, body string, mailDate, now time.Time) *TrainMailAction {
	combined := subject + "\n" + body
	trainNo := ""
	if m := trainNoCNRE.FindStringSubmatch(combined); len(m) == 2 {
		trainNo = strings.ToUpper(m[1])
	} else if m := trainNoRE.FindStringSubmatch(combined); len(m) == 2 {
		trainNo = strings.ToUpper(m[1])
	}
	if trainNo == "" {
		return nil
	}

	loc := time.FixedZone("CST", 8*3600)
	year, month, day := mailDate.In(loc).Year(), int(mailDate.In(loc).Month()), mailDate.In(loc).Day()
	hasDate := false
	if m := fullDateRE.FindStringSubmatch(combined); len(m) == 4 {
		y, _ := strconv.Atoi(m[1])
		mo, _ := strconv.Atoi(m[2])
		d, _ := strconv.Atoi(m[3])
		if mo >= 1 && mo <= 12 && d >= 1 && d <= 31 {
			year, month, day, hasDate = y, mo, d, true
		}
	} else if m := shortDateRE.FindStringSubmatch(combined); len(m) == 3 {
		mo, _ := strconv.Atoi(m[1])
		d, _ := strconv.Atoi(m[2])
		if mo >= 1 && mo <= 12 && d >= 1 && d <= 31 {
			month, day, hasDate = mo, d, true
			if time.Date(year, time.Month(month), day, 23, 59, 0, 0, loc).Before(mailDate.In(loc).AddDate(0, 0, -2)) {
				year++
			}
		}
	}
	dayCheck := time.Date(year, time.Month(month), day, 0, 0, 0, 0, loc)
	if !hasDate || dayCheck.Day() != day {
		return nil
	}

	dateStr := fmt.Sprintf("%04d-%02d-%02d", year, month, day)
	dedupeKey := fmt.Sprintf("train:%s:%s", dateStr, trainNo)

	var seats []string
	for _, match := range seatRE.FindAllStringSubmatch(combined, -1) {
		seats = append(seats, match[1]+"车"+strings.TrimSuffix(match[2], "号"))
	}
	seatList := strings.Join(store.TrainSeats(strings.Join(seats, "、")), "、")
	// A purchase message can include refund instructions in its footer.
	refundText, _, _ := strings.Cut(body, "温馨提示")
	if strings.Contains(subject, "退票") || refundConfirmRE.MatchString(refundText) || strings.Contains(body, "退票申请") || strings.Contains(body, "退票失败") {
		if !refundConfirmRE.MatchString(subject+"\n"+refundText) || refundUncertain.MatchString(subject+"\n"+refundText) {
			return &TrainMailAction{Review: true, DedupeKey: dedupeKey}
		}
		return &TrainMailAction{Refund: true, DedupeKey: dedupeKey, Seats: seatList}
	}

	hour, minute := 23, 59
	timeText := ""
	if m := departTimeRE.FindStringSubmatch(combined); len(m) == 3 {
		h, _ := strconv.Atoi(m[1])
		mi, _ := strconv.Atoi(m[2])
		if h >= 0 && h <= 23 && mi >= 0 && mi <= 59 {
			hour, minute = h, mi
			timeText = fmt.Sprintf("%02d:%02d开", hour, minute)
		}
	}
	departAt := time.Date(year, time.Month(month), day, hour, minute, 0, 0, loc)
	expiresAt := departAt.Add(6 * time.Hour)
	if !expiresAt.After(now) {
		return nil
	}
	if expiresAt.Unix()-now.Unix() > store.MaxFlashCardTTLSec {
		expiresAt = now.Add(time.Duration(store.MaxFlashCardTTLSec) * time.Second)
	}

	title := trainNo
	if m := stationPairRE.FindStringSubmatch(combined); len(m) == 3 {
		fromSt := strings.TrimSuffix(m[1], "站")
		toSt := strings.TrimSuffix(m[2], "站")
		title = fmt.Sprintf("%s %s→%s", trainNo, fromSt, toSt)
	}

	primaryCode := trainNo
	if seatList != "" {
		primaryCode = seatList
	}

	detailParts := []string{fmt.Sprintf("%02d-%02d", month, day)}
	if timeText != "" {
		detailParts[0] = fmt.Sprintf("%02d-%02d %s", month, day, timeText)
	}
	if m := gateRE.FindStringSubmatch(combined); len(m) == 2 {
		detailParts = append(detailParts, "检票口"+m[1])
	}

	return &TrainMailAction{
		DedupeKey: dedupeKey,
		Card: &store.FlashCard{
			DedupeKey:   dedupeKey,
			Category:    "train",
			Title:       title,
			PrimaryCode: primaryCode,
			Detail:      strings.Join(detailParts, " · "),
			Source:      "mail_163",
			ExpiresAt:   expiresAt.Unix(),
		},
	}
}
