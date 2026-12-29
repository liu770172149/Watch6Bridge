package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"
)

// Keep only a hash and ordering metadata after deletion. A retry must not
// restore an earlier gate or reinsert a ticket after a refund.
func advanceClock(ctx context.Context, tx *sql.Tx, key string, ms int64, id string, remove bool, now time.Time) error {
	if _, err := tx.ExecContext(ctx, "DELETE FROM flash_clock WHERE expires_at<=?", now.Unix()); err != nil {
		return err
	}
	digest := hash(key)
	var latest, barrier int64
	var previous string
	err := tx.QueryRowContext(ctx, "SELECT latest,barrier,event_id FROM flash_clock WHERE key_hash=?", digest).Scan(&latest, &barrier, &previous)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if remove && id == "" {
		// A local delete wins even when a paired phone's clock is slightly ahead.
		ms = max(ms, latest)
	} else if ms <= barrier || ms < latest || (id != "" && id == previous) {
		return ErrConflict
	}
	if remove {
		barrier = ms
	}
	_, err = tx.ExecContext(ctx, "INSERT OR REPLACE INTO flash_clock(key_hash,latest,barrier,event_id,expires_at) VALUES(?,?,?,?,?)", digest, ms, barrier, id, now.Unix()+MaxFlashCardTTLSec)
	return err
}

// MailAction contains structured fields only. No mail text or headers are persisted.
type MailAction struct {
	Refund    bool
	Review    bool
	Seats     string
	DedupeKey string
	Card      *FlashCard
	EventMS   int64
}

// EnqueueMail commits every leg with the UID. Capacity errors can then be
// retried independently, including after restart or outside IMAP's lookback.
func (s *Store) EnqueueMail(ctx context.Context, key, uid string, actions []MailAction, now time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, a := range actions {
		data, err := json.Marshal(a)
		if err != nil {
			return err
		}
		expiry := now.Unix() + MaxFlashCardTTLSec
		if a.Card != nil {
			expiry = a.Card.ExpiresAt
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO mail_queue(mailbox,uid,payload,expires_at) VALUES(?,?,?,?)", key, uid, string(data), expiry); err != nil {
			return err
		}
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM mail_fetch WHERE mailbox=? AND uid=?", key, uid); err != nil {
		return err
	}
	return commitCursor(ctx, tx, key, uid)
}

// A failed FETCH can leave the IMAP stream unusable. Record its UID before
// closing the connection and process new mail first on the next connection.
func (s *Store) DeferFetch(ctx context.Context, key, uid string, now time.Time) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, "INSERT INTO mail_fetch(mailbox,uid,first_seen,last_try) VALUES(?,?,?,?) ON CONFLICT(mailbox,uid) DO UPDATE SET last_try=excluded.last_try", key, uid, now.Unix(), now.Unix()); err != nil {
		return err
	}
	return commitCursor(ctx, tx, key, uid)
}

func commitCursor(ctx context.Context, tx *sql.Tx, key, uid string) error {
	if _, err := tx.ExecContext(ctx, "INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE CAST(excluded.value AS INTEGER)>CAST(meta.value AS INTEGER)", key, uid); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) RetryUID(ctx context.Context, key string) (uint64, time.Time, error) {
	var uid uint64
	var first int64
	err := s.db.QueryRowContext(ctx, "SELECT uid,first_seen FROM mail_fetch WHERE mailbox=? ORDER BY last_try,uid LIMIT 1", key).Scan(&uid, &first)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, time.Time{}, nil
	}
	return uid, time.Unix(first, 0), err
}

func (s *Store) DrainMail(ctx context.Context, key string, now time.Time) (int, string, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, "", err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, "DELETE FROM mail_queue WHERE expires_at<=?", now.Unix()); err != nil {
		return 0, "", err
	}
	rows, err := tx.QueryContext(ctx, "SELECT seq,uid,payload FROM mail_queue WHERE mailbox=? ORDER BY seq", key)
	if err != nil {
		return 0, "", err
	}
	defer rows.Close()
	type pending struct {
		seq  int64
		uid  string
		data string
	}
	var queue []pending
	for rows.Next() {
		var p pending
		if err = rows.Scan(&p.seq, &p.uid, &p.data); err != nil {
			return 0, "", err
		}
		queue = append(queue, p)
	}
	if err = rows.Err(); err != nil {
		return 0, "", err
	}
	count, reason := 0, ""
	blocked := make(map[string]bool)
	for _, p := range queue {
		var a MailAction
		if err = json.Unmarshal([]byte(p.data), &a); err != nil {
			return 0, "", err
		}
		if blocked[a.DedupeKey] {
			continue
		}
		if _, err = tx.ExecContext(ctx, "SAVEPOINT leg"); err != nil {
			return 0, "", err
		}
		id := hash(key + ":" + p.uid + ":" + p.data)
		changed, err := applyLeg(ctx, tx, a, id, now)
		if err != nil {
			if _, e := tx.ExecContext(ctx, "ROLLBACK TO leg"); e != nil {
				return 0, "", e
			}
			switch {
			case errors.Is(err, ErrCardLimit):
				blocked[a.DedupeKey] = true
				reason = "card_limit_pending"
			case errors.Is(err, ErrInvalidCard):
				reason = "invalid_card_skipped"
				if err := audit(ctx, tx, "mail_163", "flash_skip", "train", "invalid"); err != nil {
					return 0, "", err
				}
			case errors.Is(err, ErrConflict):
				// A newer event has already superseded this one.
			default:
				return 0, "", err
			}
		} else if changed {
			count++
		}
		if _, err = tx.ExecContext(ctx, "RELEASE leg"); err != nil {
			return 0, "", err
		}
		if !blocked[a.DedupeKey] {
			if _, err = tx.ExecContext(ctx, "DELETE FROM mail_queue WHERE seq=?", p.seq); err != nil {
				return 0, "", err
			}
		}
	}
	return count, reason, tx.Commit()
}

func applyLeg(ctx context.Context, tx *sql.Tx, a MailAction, id string, now time.Time) (bool, error) {
	if a.Card != nil {
		a.Card.EventMS, a.Card.EventID = a.EventMS, id
		_, err := upsertFlash(ctx, tx, *a.Card, "mail_163", now)
		return err == nil, err
	}
	if a.Review {
		c, err := scanFlashCard(tx.QueryRowContext(ctx, "SELECT "+flashCols+" FROM flash_cards WHERE dedupe_key=? AND category='train' AND expires_at>?", a.DedupeKey, now.Unix()))
		if errors.Is(err, ErrNotFound) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		_, err = tx.ExecContext(ctx, "UPDATE flash_cards SET detail=?,updated_at=? WHERE id=?", trainDetail(c.Detail, "退票待核对"), now.Unix(), c.ID)
		return err == nil, err
	}
	if !a.Refund {
		return false, ErrInvalidCard
	}
	if err := advanceClock(ctx, tx, a.DedupeKey, a.EventMS, id, true, now); err != nil {
		return false, err
	}
	return refundTrain(ctx, tx, a.DedupeKey, a.Seats, now.Unix())
}
