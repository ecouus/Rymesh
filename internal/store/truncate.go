package store

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"unicode/utf8"
)

// Tool output can be huge (one file read or build log is routinely hundreds of
// KB), and it dominated the database. The console only needs a preview in the
// timeline: the full text is re-read from the original (native transcript or
// the task's events.jsonl) when the user asks for it.
const (
	// MaxToolFieldBytes is the size above which a string in a tool payload is cut.
	MaxToolFieldBytes = 16 * 1024
	// ToolPreviewBytes is how much of a cut string is kept.
	ToolPreviewBytes = 8 * 1024
)

// truncatableKind reports whether events of this kind carry raw tool data.
func truncatableKind(kind string) bool { return kind == "tool" || kind == "tool_result" }

// cutUTF8 returns at most n bytes of s without splitting a multi-byte rune.
func cutUTF8(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// CapEventPayload shrinks an oversized tool / tool_result payload to a preview.
// Small payloads, other kinds, already-truncated payloads and unparsable JSON
// are returned unchanged. A capped payload gets:
//
//	truncated: true            the payload is a preview
//	full_size: <bytes>         size of the original payload JSON
//	truncated_fields: [names]  top-level fields that were cut
//
// The original is found again through the event's own task / session (see the
// /events/{seq}/full endpoint) using the payload's "id" (the tool call id), so
// no file path is ever stored in the payload.
func CapEventPayload(kind string, payload []byte) []byte {
	if !truncatableKind(kind) || len(payload) <= MaxToolFieldBytes {
		return payload
	}
	var m map[string]any
	if json.Unmarshal(payload, &m) != nil || m == nil {
		return payload
	}
	if t, _ := m["truncated"].(bool); t {
		return payload
	}
	var fields []string
	for k, v := range m {
		nv, cut := capValue(v)
		if !cut {
			// A big structure made of many small strings: fall back to a
			// text preview of its JSON.
			if _, isStr := v.(string); !isStr {
				if b, err := json.Marshal(v); err == nil && len(b) > MaxToolFieldBytes {
					nv, cut = cutUTF8(string(b), ToolPreviewBytes), true
				}
			}
		}
		if cut {
			m[k] = nv
			fields = append(fields, k)
		}
	}
	if len(fields) == 0 {
		return payload
	}
	sort.Strings(fields)
	m["truncated"] = true
	m["full_size"] = len(payload)
	m["truncated_fields"] = fields
	out, err := json.Marshal(m)
	if err != nil {
		return payload
	}
	return out
}

// capValue cuts every string longer than MaxToolFieldBytes inside v.
func capValue(v any) (any, bool) {
	switch x := v.(type) {
	case string:
		if len(x) > MaxToolFieldBytes {
			return cutUTF8(x, ToolPreviewBytes), true
		}
	case map[string]any:
		any_ := false
		for k, e := range x {
			if nv, cut := capValue(e); cut {
				x[k], any_ = nv, true
			}
		}
		return x, any_
	case []any:
		any_ := false
		for i, e := range x {
			if nv, cut := capValue(e); cut {
				x[i], any_ = nv, true
			}
		}
		return x, any_
	}
	return v, false
}

const compactMetaKey = "compact_tool_events_v1"

// CompactLargeEvents is the one-time migration that applies CapEventPayload to
// rows written before the cap existed. It works in small batches, each its own
// short transaction, so the (single) database connection stays available to
// the running console, and it logs progress. When it finishes it sets a meta
// key and runs VACUUM so the file actually shrinks. Safe to run repeatedly:
// finished -> no-op; interrupted -> resumes (capped rows no longer match).
func (s *Store) CompactLargeEvents(logf func(string, ...any)) error {
	if s.GetMeta(compactMetaKey) == "done" {
		return nil
	}
	const batch = 100
	total, saved := 0, int64(0)
	for {
		rows, err := s.DB.Query(`SELECT seq,kind,payload FROM events
			WHERE kind IN ('tool','tool_result') AND length(payload)>?
			AND payload NOT LIKE '%"truncated":true%' LIMIT ?`, MaxToolFieldBytes, batch)
		if err != nil {
			return err
		}
		type upd struct {
			seq int64
			p   string
		}
		var ups []upd
		skipped := 0
		for rows.Next() {
			var seq int64
			var kind, payload string
			if err := rows.Scan(&seq, &kind, &payload); err != nil {
				rows.Close()
				return err
			}
			np := CapEventPayload(kind, []byte(payload))
			if len(np) >= len(payload) {
				skipped++
				np = []byte(payload)
			}
			ups = append(ups, upd{seq, string(np)})
			saved += int64(len(payload) - len(np))
		}
		rows.Close()
		if len(ups) == 0 {
			break
		}
		tx, err := s.DB.Begin()
		if err != nil {
			return err
		}
		changed := 0
		for _, u := range ups {
			// Rows that cannot shrink are marked so the scan does not loop.
			p := u.p
			if !strings.Contains(p, `"truncated":true`) {
				var m map[string]any
				if json.Unmarshal([]byte(p), &m) == nil && m != nil {
					m["truncated"], m["full_size"] = true, len(p)
					if b, err := json.Marshal(m); err == nil {
						p = string(b)
					}
				} else {
					continue
				}
			}
			if _, err := tx.Exec(`UPDATE events SET payload=? WHERE seq=?`, p, u.seq); err != nil {
				tx.Rollback()
				return err
			}
			changed++
		}
		if err := tx.Commit(); err != nil {
			return err
		}
		total += changed
		if logf != nil {
			logf("compacting tool events: %d rows done, %d MB saved so far", total, saved>>20)
		}
		if changed == 0 {
			break
		}
	}
	if total > 0 {
		if logf != nil {
			logf("compacting tool events: running VACUUM to reclaim space")
		}
		if _, err := s.DB.Exec(`VACUUM`); err != nil {
			return fmt.Errorf("vacuum: %w", err)
		}
		// VACUUM in WAL mode leaves a full-size -wal file behind until checkpointed.
		_, _ = s.DB.Exec(`PRAGMA wal_checkpoint(TRUNCATE)`)
		if logf != nil {
			logf("compacting tool events: finished, %d rows, about %d MB of payload removed", total, saved>>20)
		}
	}
	return s.SetMeta(compactMetaKey, "done")
}
