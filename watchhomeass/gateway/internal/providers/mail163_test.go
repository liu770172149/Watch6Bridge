package providers

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/text/encoding/simplifiedchinese"

	"watchhomeass/gateway/internal/config"
	"watchhomeass/gateway/internal/store"
)

func selfSignedTLS(t *testing.T) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "127.0.0.1"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	parsed, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(parsed)
	return cert, pool
}

func TestParse12306Mail(t *testing.T) {
	now := time.Date(2026, 12, 29, 8, 0, 0, 0, time.FixedZone("CST", 8*3600))
	// Must NOT misclassify normal ticket email containing standard "如需退票或改签" disclaimer.
	body := "尊敬的旅客：您已成功购买2026年12月30日G1234次列车，上海虹桥站开往杭州东站，14:20开，05车08F号，检票口A3。温馨提示：如需办理退票或改签请在发车前操作。"
	act := Parse12306Mail("网上购票系统-用户支付通知", body, now, now)
	if act == nil || act.Refund || act.Card == nil {
		t.Fatalf("expected ticket action, got %+v", act)
	}
	if act.DedupeKey != "train:2026-12-30:G1234" {
		t.Fatalf("unexpected dedupe key: %s", act.DedupeKey)
	}
	if act.Card.Title != "G1234 上海虹桥→杭州东" {
		t.Fatalf("unexpected title: %s", act.Card.Title)
	}
	if act.Card.PrimaryCode != "05车08F" {
		t.Fatalf("unexpected primaryCode: %s", act.Card.PrimaryCode)
	}
	if !strings.Contains(act.Card.Detail, "14:20开") || !strings.Contains(act.Card.Detail, "检票口A3") {
		t.Fatalf("unexpected detail: %s", act.Card.Detail)
	}

	refund := Parse12306Mail("退票通知", "您购买的2026年12月30日G1234次列车已退票成功。", now, now)
	if refund == nil || !refund.Refund || refund.DedupeKey != "train:2026-12-30:G1234" {
		t.Fatalf("expected refund action, got %+v", refund)
	}

	officialRefund := Parse12306Mail("网上购票系统-用户退票通知", "您所购2026年12月30日G1234次列车05车08F号已为您成功办理了退票业务，应退票款将按原支付渠道退还。", now, now)
	if officialRefund == nil || !officialRefund.Refund || officialRefund.Review || officialRefund.DedupeKey != "train:2026-12-30:G1234" {
		t.Fatalf("expected official 12306 refund wording to match, got %+v", officialRefund)
	}
}

func TestMail163SyncerRequiresRFC2971IDAndAppliesGBKAndRefund(t *testing.T) {
	cert, pool := selfSignedTLS(t)
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	futureDate := time.Now().AddDate(0, 0, 2)
	dateCN := fmt.Sprintf("%04d年%02d月%02d日", futureDate.Year(), int(futureDate.Month()), futureDate.Day())
	gbkEnc := simplifiedchinese.GB18030.NewEncoder()
	gbkSubj, err := gbkEnc.Bytes([]byte("网上购票系统-用户支付通知"))
	if err != nil {
		t.Fatal(err)
	}
	gbkPlain, err := gbkEnc.Bytes([]byte("您已购买" + dateCN + "G5678次，北京南站至上海虹桥站，09:15开，03车12A号。如需退票请提前办理。"))
	if err != nil {
		t.Fatal(err)
	}
	ticketRaw := "From: 12306@rails.com.cn\r\nSubject: =?GBK?B?" + base64.StdEncoding.EncodeToString(gbkSubj) + "?=\r\nContent-Type: text/plain; charset=gb2312\r\nContent-Transfer-Encoding: base64\r\n\r\n" + base64.StdEncoding.EncodeToString(gbkPlain)
	refundRaw := "From: 12306@rails.com.cn\r\nSubject: 12306退票通知\r\nContent-Type: text/plain; charset=UTF-8\r\n\r\n" + dateCN + "G5678次列车已退票成功。"
	oversizedPromo := "From: promo@example.com\r\nSubject: Big Ad\r\n\r\n" + strings.Repeat("X", maxMailBytes+1024)

	type mockMail struct {
		raw  string
		hdr  string
		size int
	}
	makeMock := func(raw string) mockMail {
		idx := strings.Index(raw, "\r\n\r\n")
		hdr := raw
		if idx > 0 {
			hdr = raw[:idx+2]
		}
		return mockMail{raw: raw, hdr: hdr, size: len(raw)}
	}

	var mu sync.Mutex
	mails := map[string]mockMail{
		"100": makeMock(oversizedPromo),
		"130": makeMock(ticketRaw),
	}
	// Seed >maxMailsPerSync non-12306 notifications ahead of the 12306 ticket
	// to verify header scanning skips past noisy inboxes in one sync cycle.
	for i := 101; i <= 125; i++ {
		mails[fmt.Sprint(i)] = makeMock("From: notify@example.invalid\r\nSubject: Build Notice\r\n\r\nRoutine notice")
	}
	sawID := false

	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				_, _ = fmt.Fprint(c, "* OK Mock 163 IMAP Ready\r\n")
				idSent := false
				for {
					line, err := r.ReadString('\n')
					if err != nil {
						return
					}
					line = strings.TrimRight(line, "\r\n")
					parts := strings.SplitN(line, " ", 2)
					if len(parts) < 2 {
						continue
					}
					tag, rest := parts[0], parts[1]
					upper := strings.ToUpper(rest)
					switch {
					case strings.HasPrefix(upper, "LOGIN "):
						if strings.Contains(rest, `"user@163.com"`) && strings.Contains(rest, `"auth-code-123"`) {
							_, _ = fmt.Fprintf(c, "%s OK LOGIN completed\r\n", tag)
						} else {
							_, _ = fmt.Fprintf(c, "%s NO LOGIN failed\r\n", tag)
						}
					case strings.HasPrefix(upper, "ID "):
						idSent = true
						mu.Lock()
						sawID = true
						mu.Unlock()
						_, _ = fmt.Fprintf(c, "%s OK ID completed\r\n", tag)
					case strings.HasPrefix(upper, "EXAMINE INBOX"):
						if !idSent {
							_, _ = fmt.Fprintf(c, "%s NO EXAMINE Unsafe Login\r\n", tag)
							continue
						}
						_, _ = fmt.Fprintf(c, "* OK [UIDVALIDITY 7] valid\r\n%s OK [READ-ONLY] EXAMINE completed\r\n", tag)
					case strings.HasPrefix(upper, "UID SEARCH "):
						// Emulate real imap.163.com quirk: FROM filters silently return OK with 0 UIDs.
						if strings.Contains(upper, " FROM ") {
							_, _ = fmt.Fprintf(c, "* SEARCH\r\n%s OK SEARCH completed\r\n", tag)
							continue
						}
						mu.Lock()
						uids := make([]string, 0, len(mails))
						for u := range mails {
							uids = append(uids, u)
						}
						mu.Unlock()
						_, _ = fmt.Fprintf(c, "* SEARCH %s\r\n%s OK SEARCH completed\r\n", strings.Join(uids, " "), tag)
					case strings.HasPrefix(upper, "UID FETCH ") && strings.Contains(upper, "RFC822.SIZE"):
						f := strings.Fields(rest)
						uid := f[2]
						mu.Lock()
						m := mails[uid]
						mu.Unlock()
						_, _ = fmt.Fprintf(c, "* 1 FETCH (UID %s RFC822.SIZE %d BODY[HEADER.FIELDS (FROM SUBJECT)] {%d}\r\n%s)\r\n%s OK FETCH completed\r\n", uid, m.size, len(m.hdr), m.hdr, tag)
					case strings.HasPrefix(upper, "UID FETCH "):
						f := strings.Fields(rest)
						uid := f[2]
						mu.Lock()
						raw := mails[uid].raw
						mu.Unlock()
						_, _ = fmt.Fprintf(c, "* 1 FETCH (UID %s BODY[] {%d}\r\n%s)\r\n%s OK FETCH completed\r\n", uid, len(raw), raw, tag)
					case strings.HasPrefix(upper, "LOGOUT"):
						_, _ = fmt.Fprintf(c, "* BYE\r\n%s OK LOGOUT\r\n", tag)
						return
					default:
						_, _ = fmt.Fprintf(c, "%s BAD unknown\r\n", tag)
					}
				}
			}(conn)
		}
	}()

	tmp := t.TempDir()
	dataDir := filepath.Join(tmp, "data")
	if err := os.MkdirAll(dataDir, 0700); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()

	passFile := filepath.Join(tmp, "mail163-auth")
	if err := os.WriteFile(passFile, []byte("auth-code-123\n"), 0600); err != nil {
		t.Fatal(err)
	}

	syncer, err := NewMail163Syncer(config.Mail163{
		Enabled:      true,
		Username:     "user@163.com",
		PasswordFile: "mail163-auth",
		IMAPAddr:     ln.Addr().String(),
	}, tmp, st, &tls.Config{RootCAs: pool, ServerName: "127.0.0.1"})
	if err != nil {
		t.Fatal(err)
	}

	status, err := syncer.SyncNow(context.Background())
	if err != nil || status.LastResult != "ok" || status.SyncedCount != 1 {
		t.Fatalf("expected 1 synced GBK ticket after skipping oversized mail, got status=%+v err=%v", status, err)
	}
	mu.Lock()
	if !sawID {
		t.Fatal("RFC 2971 ID command was not sent")
	}
	mu.Unlock()

	cards, err := st.ListActiveFlashCards(context.Background(), time.Now())
	if err != nil || len(cards) != 1 || cards[0].PrimaryCode != "03车12A" || cards[0].Title != "G5678 北京南→上海虹桥" {
		t.Fatalf("unexpected cards after GBK ticket sync: %+v err=%v", cards, err)
	}

	// Second sync with refund email should remove the train card.
	mu.Lock()
	mails["131"] = makeMock(refundRaw)
	mu.Unlock()
	status, err = syncer.SyncNow(context.Background())
	if err != nil || status.LastResult != "ok" || status.SyncedCount != 1 {
		t.Fatalf("expected refund applied, got status=%+v err=%v", status, err)
	}
	cards, err = st.ListActiveFlashCards(context.Background(), time.Now())
	if err != nil || len(cards) != 0 {
		t.Fatalf("expected 0 cards after refund, got %+v err=%v", cards, err)
	}
}

func TestOrderedMailboxCursor(t *testing.T) {
	var ids []uint64
	for i := 21; i > 0; i-- {
		ids = append(ids, uint64(i))
	}
	first := pendingUIDs(ids, 0)
	second := pendingUIDs(ids, 20)
	if len(first) != 20 || first[0] != 1 || first[19] != 20 || len(second) != 1 || second[0] != 21 {
		t.Fatal("mail history must be processed oldest first")
	}
	m := &Mail163Syncer{}
	key := m.cursorKey("7")
	m.cfg.Username = "other@example.invalid"
	if key == m.cursorKey("7") || m.cursorKey("7") == m.cursorKey("8") {
		t.Fatal("mailbox cursor must be scoped")
	}
}

func TestTrainPartyAndGate(t *testing.T) {
	ctx := context.Background()
	dir := filepath.Join(t.TempDir(), "data")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	now := time.Date(2026, 12, 29, 8, 0, 0, 0, time.UTC)
	action := Parse12306Mail("购票", "2026年12月30日G88次 05车08A号、05车08B号 检票口A3", now, now)
	if action == nil || action.Card == nil || action.Card.PrimaryCode != "05车08A、05车08B" {
		t.Fatal("missing party")
	}
	card := action.Card
	apply := func(cursor string, c *store.FlashCard, seats string) {
		t.Helper()
		if _, err := st.ApplyMail(ctx, "test", cursor, c, action.DedupeKey, seats, now); err != nil {
			t.Fatal(err)
		}
	}
	apply("1", card, "")
	card.Detail = "检票口B6"
	apply("2", card, "")
	apply("3", nil, "")
	rows, err := st.ListActiveFlashCards(ctx, now)
	if err != nil || len(rows) != 1 || !strings.Contains(rows[0].Detail, "退票待核对") || strings.Contains(rows[0].Detail, "A3") || !strings.Contains(rows[0].Detail, "B6") {
		t.Fatalf("ambiguous refund or gate: %+v", rows)
	}
	apply("4", nil, "05车08A")
	rows, err = st.ListActiveFlashCards(ctx, now)
	if err != nil || len(rows) != 1 || rows[0].PrimaryCode != "05车08B" {
		t.Fatal("partial refund removed wrong seat")
	}
	card.Title = ""
	if _, err := st.ApplyMail(ctx, "test", "5", card, "", "", now); err == nil {
		t.Fatal("invalid card accepted")
	}
	if v, err := st.GetMeta(ctx, "test"); err != nil || v != "4" {
		t.Fatal("failed write advanced cursor")
	}
}

func TestMailCapacityRetry(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	now := time.Now()
	ctx := context.Background()
	card := store.FlashCard{Category: "note", Source: "phone_share", Title: "fixture", PrimaryCode: "sample", ExpiresAt: now.Unix() + 3600}
	var id string
	for i := 0; i < store.MaxActiveFlashCards; i++ {
		created, err := st.UpsertFlashCard(ctx, card, "fixture", now)
		if err != nil {
			t.Fatal(err)
		}
		id = created.ID
	}
	card.Category, card.Source = "train", "mail_163"
	if _, err := st.ApplyMail(ctx, "cursor", "1", &card, "", "", now); err != store.ErrCardLimit {
		t.Fatalf("expected capacity error, got %v", err)
	}
	if _, err := st.GetMeta(ctx, "cursor"); err != store.ErrNotFound {
		t.Fatal("cursor advanced at capacity")
	}
	if err := st.DeleteFlashCard(ctx, id, "fixture"); err != nil {
		t.Fatal(err)
	}
	if _, err := st.ApplyMail(ctx, "cursor", "1", &card, "", "", now); err != nil {
		t.Fatal(err)
	}
}

func TestMailLegIsolationAndRefundEvidence(t *testing.T) {
	now := time.Date(2026, 12, 28, 1, 0, 0, 0, time.UTC)
	for _, subject := range []string{"退票失败", "退票申请处理中", "退票异常", "退票通知", "未退票成功"} {
		a := Parse12306Mail(subject, "12月30日G88次 05车08A号", now, now)
		if a == nil || !a.Review || a.Refund || a.Card != nil {
			t.Fatalf("unverified refund accepted: %s", subject)
		}
	}
	trips := parseTrips("网上购票", "12月30日G88次 05车08A号 检票口D2，G89次 06车01B号，1月2日G90次 07车03C号", now, now)
	if len(trips) != 3 || trips[0].Card.PrimaryCode != "05车08A" || trips[1].Card.PrimaryCode != "06车01B" ||
		trips[2].DedupeKey != "train:2027-01-02:G90" || !strings.Contains(trips[0].Card.Detail, "D2") || strings.Contains(trips[1].Card.Detail, "D2") {
		t.Fatalf("mixed legs: %+v", trips)
	}
}

func TestMailQueueIsolationAndStaleRetry(t *testing.T) {
	ctx := context.Background()
	st, err := store.Open(filepath.Join(t.TempDir(), "data"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	now := time.Now()
	if err := st.DeferFetch(ctx, "fetch", "101", now); err != nil {
		t.Fatal(err)
	}
	if err := st.EnqueueMail(ctx, "fetch", "102", nil, now); err != nil {
		t.Fatal(err)
	}
	if uid, _, err := st.RetryUID(ctx, "fetch"); err != nil || uid != 101 {
		t.Fatal("failed UID lost")
	}
	if err := st.EnqueueMail(ctx, "fetch", "101", nil, now); err != nil {
		t.Fatal(err)
	}
	if cursor, err := st.GetMeta(ctx, "fetch"); err != nil || cursor != "102" {
		t.Fatal("retry rewound the cursor")
	}
	if uid, _, err := st.RetryUID(ctx, "fetch"); err != nil || uid != 0 {
		t.Fatal("successful retry left pending")
	}
	before := now.Add(-time.Minute).UnixMilli()
	card := store.FlashCard{Category: "train", DedupeKey: "train:test", Source: "phone_auto", Title: "G88", PrimaryCode: "05车08A", Detail: "检票口B6", ExpiresAt: now.Unix() + 3600, EventMS: before, EventID: "new"}
	if _, err := st.UpsertFlashCard(ctx, card, "fixture", now); err != nil {
		t.Fatal(err)
	}
	old := card
	old.EventMS, old.EventID, old.Detail = before-100, "old", "检票口A3"
	if _, err := st.UpsertFlashCard(ctx, old, "fixture", now); err != store.ErrConflict {
		t.Fatal("old gate accepted")
	}
	for i := 1; i < store.MaxActiveFlashCards; i++ {
		filler := store.FlashCard{Category: "note", Source: "phone_share", Title: "fixture", PrimaryCode: "sample", ExpiresAt: now.Unix() + 3600}
		if _, err := st.UpsertFlashCard(ctx, filler, "fixture", now); err != nil {
			t.Fatal(err)
		}
	}
	next := card
	next.DedupeKey, next.Source, next.Title = "train:next", "mail_163", "G89"
	bad := next
	bad.DedupeKey, bad.Title = "train:bad", ""
	for i, action := range []store.MailAction{
		{DedupeKey: bad.DedupeKey, Card: &bad, EventMS: before},
		{DedupeKey: next.DedupeKey, Card: &next, EventMS: before},
		{DedupeKey: card.DedupeKey, Refund: true, EventMS: before + 10},
	} {
		if err := st.EnqueueMail(ctx, "box", fmt.Sprint(i), []store.MailAction{action}, now); err != nil {
			t.Fatal(err)
		}
	}
	if n, reason, err := st.DrainMail(ctx, "box", now); err != nil || n != 1 || reason == "" {
		t.Fatalf("refund blocked: %d %s %v", n, reason, err)
	}
	if n, reason, err := st.DrainMail(ctx, "box", now); err != nil || n != 1 || reason != "" {
		t.Fatalf("queued ticket lost: %d %s %v", n, reason, err)
	}
	if _, err := st.UpsertFlashCard(ctx, card, "fixture", now); err != store.ErrConflict {
		t.Fatal("refund undone by retry")
	}
}
