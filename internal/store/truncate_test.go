package store

import (
	"encoding/json"
	"strings"
	"testing"
	"unicode/utf8"

	"rymesh/internal/util"
)

func TestCapEventPayload(t *testing.T) {
	small := []byte(`{"id":"a","output":"ok"}`)
	if got := CapEventPayload("tool_result", small); string(got) != string(small) {
		t.Fatalf("small payload changed: %s", got)
	}
	big := strings.Repeat("字", MaxToolFieldBytes) // 3 bytes per rune
	raw, _ := json.Marshal(map[string]any{"id": "tu1", "output": big, "is_error": false})
	// Other kinds are never touched.
	if got := CapEventPayload("assistant", raw); string(got) != string(raw) {
		t.Fatal("assistant payload was truncated")
	}
	got := CapEventPayload("tool_result", raw)
	if len(got) >= len(raw)/2 {
		t.Fatalf("payload not shrunk: %d -> %d", len(raw), len(got))
	}
	var m map[string]any
	if err := json.Unmarshal(got, &m); err != nil {
		t.Fatal(err)
	}
	out := m["output"].(string)
	if !utf8.ValidString(out) || len(out) > ToolPreviewBytes || len(out) < ToolPreviewBytes-3 {
		t.Fatalf("bad preview: valid=%v len=%d", utf8.ValidString(out), len(out))
	}
	if !strings.HasPrefix(big, out) {
		t.Fatal("preview is not a head of the original")
	}
	if m["truncated"] != true || int(m["full_size"].(float64)) != len(raw) || m["id"] != "tu1" {
		t.Fatalf("metadata = %v", m)
	}
	if f, _ := m["truncated_fields"].([]any); len(f) != 1 || f[0] != "output" {
		t.Fatalf("truncated_fields = %v", m["truncated_fields"])
	}
	// Capping a capped payload is a no-op.
	if again := CapEventPayload("tool_result", got); string(again) != string(got) {
		t.Fatal("second cap changed the payload")
	}
	// Nested string inside a tool input keeps the structure.
	raw, _ = json.Marshal(map[string]any{"id": "x", "name": "Write",
		"input": map[string]any{"file_path": "/a", "content": big}})
	_ = json.Unmarshal(CapEventPayload("tool", raw), &m)
	in := m["input"].(map[string]any)
	if in["file_path"] != "/a" || len(in["content"].(string)) > ToolPreviewBytes {
		t.Fatalf("nested cap = %v", in)
	}
}

func TestInsertEventCapsAndCompactIsIdempotent(t *testing.T) {
	st, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	sess := &Session{Agent: "claude", Cwd: "/tmp", Title: "t", Source: "web"}
	if err := st.CreateSession(sess); err != nil {
		t.Fatal(err)
	}
	big, _ := json.Marshal(map[string]any{"id": "u", "output": strings.Repeat("x", 100000)})
	// Simulate rows written before the cap existed (bypass InsertEvent).
	for i := 1; i <= 250; i++ {
		if _, err := st.DB.Exec(`INSERT INTO events (session_id,task_id,task_seq,sub,ts,kind,payload)
			VALUES (?,?,?,?,?,?,?)`, sess.ID, "import-"+sess.ID, i, 0, util.NowRFC3339(), "tool_result", string(big)); err != nil {
			t.Fatal(err)
		}
	}
	// Live path is capped at write time.
	if _, err := st.InsertEvent(&Event{SessionID: sess.ID, TaskID: "t1", TaskSeq: 1, Kind: "tool_result", Payload: big}); err != nil {
		t.Fatal(err)
	}
	last, _ := st.LastEventSeq(sess.ID)
	e, _ := st.GetEvent(sess.ID, last)
	if len(e.Payload) > 20000 || !strings.Contains(string(e.Payload), `"truncated":true`) {
		t.Fatalf("live insert not capped: %d bytes", len(e.Payload))
	}
	var logs int
	logf := func(string, ...any) { logs++ }
	if err := st.CompactLargeEvents(logf); err != nil {
		t.Fatal(err)
	}
	if logs < 3 {
		t.Fatalf("expected progress logs, got %d", logs)
	}
	var maxLen int
	_ = st.DB.QueryRow(`SELECT MAX(length(payload)) FROM events`).Scan(&maxLen)
	if maxLen > 20000 {
		t.Fatalf("rows still large: %d", maxLen)
	}
	if st.GetMeta(compactMetaKey) != "done" {
		t.Fatal("migration key not set")
	}
	logs = 0
	if err := st.CompactLargeEvents(logf); err != nil || logs != 0 {
		t.Fatalf("second run should be a no-op: err=%v logs=%d", err, logs)
	}
	n, _ := st.CountImportedEvents(sess.ID, "import-"+sess.ID)
	if n != 250 {
		t.Fatalf("events lost: %d", n)
	}
}
