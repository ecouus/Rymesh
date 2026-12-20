package console

import (
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"rymesh/internal/store"
)

func TestEventFullEndpoint(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	data := t.TempDir()
	st, err := store.OpenStore(data)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	cfg := testConfig(t)
	cfg.DataDir = data
	srv := newServer(cfg, "", st, log.New(io.Discard, "", 0), nil)
	w := httptest.NewRecorder()
	csrf := srv.auth.setCookie(w)
	ck := w.Result().Cookies()[0]
	get := func(sid string, seq int64) *httptest.ResponseRecorder {
		r := httptest.NewRequest("GET", "/api/sessions/"+sid+"/events/"+itoa(seq)+"/full", nil)
		r.AddCookie(ck)
		r.Header.Set("X-CSRF-Token", csrf)
		rec := httptest.NewRecorder()
		srv.mux.ServeHTTP(rec, r)
		return rec
	}
	big := strings.Repeat("日志行\n", 20000) // ~240 KB
	uuid := "11111111-2222-4333-8444-555555555555"

	// --- imported Claude transcript ---
	dir := filepath.Join(home, ".claude", "projects", "proj")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	rec, _ := json.Marshal(map[string]any{"type": "user", "timestamp": "2026-01-01T00:00:00Z",
		"message": map[string]any{"content": []any{map[string]any{
			"type": "tool_result", "tool_use_id": "toolu_big", "content": big}}}})
	file := filepath.Join(dir, uuid+".jsonl")
	if err := os.WriteFile(file, append(rec, '\n'), 0o600); err != nil {
		t.Fatal(err)
	}
	sess := &store.Session{Agent: "claude", NativeID: uuid, Cwd: data, Title: "imp", Source: "imported"}
	if err := st.CreateSession(sess); err != nil {
		t.Fatal(err)
	}
	if err := st.SetImportState(sess.ID, store.ImportState{Path: file}); err != nil {
		t.Fatal(err)
	}
	pl, _ := json.Marshal(map[string]any{"id": "toolu_big", "output": big})
	if _, err := st.InsertEvent(&store.Event{SessionID: sess.ID, TaskID: "import-" + sess.ID, TaskSeq: 1, Kind: "tool_result", Payload: pl}); err != nil {
		t.Fatal(err)
	}
	seq, _ := st.LastEventSeq(sess.ID)
	stored, _ := st.GetEvent(sess.ID, seq)
	if len(stored.Payload) > 20000 {
		t.Fatalf("stored payload not capped: %d", len(stored.Payload))
	}
	rr := get(sess.ID, seq)
	var out struct{ Payload map[string]any }
	if rr.Code != 200 || json.Unmarshal(rr.Body.Bytes(), &out) != nil || out.Payload["output"] != big {
		t.Fatalf("imported full = %d (%d bytes)", rr.Code, rr.Body.Len())
	}

	// A recorded path outside the native history dir is refused, never read.
	secret := filepath.Join(t.TempDir(), "secret.jsonl")
	_ = os.WriteFile(secret, append(rec, '\n'), 0o600)
	if err := st.SetImportState(sess.ID, store.ImportState{Path: secret}); err != nil {
		t.Fatal(err)
	}
	if rr := get(sess.ID, seq); rr.Code != 403 || strings.Contains(rr.Body.String(), "日志行") {
		t.Fatalf("outside path = %d", rr.Code)
	}
	// A symlink inside the dir pointing out is refused too.
	link := filepath.Join(dir, "link.jsonl")
	if err := os.Symlink(secret, link); err == nil {
		_ = st.SetImportState(sess.ID, store.ImportState{Path: link})
		if rr := get(sess.ID, seq); rr.Code != 403 {
			t.Fatalf("symlink escape = %d", rr.Code)
		}
	}
	// Original gone: a clear 404.
	_ = st.SetImportState(sess.ID, store.ImportState{Path: file})
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if rr := get(sess.ID, seq); rr.Code != 404 {
		t.Fatalf("missing original = %d", rr.Code)
	}

	// --- live task: events.jsonl under the data dir ---
	live := &store.Session{Agent: "claude", Cwd: data, Title: "live", Source: "web"}
	if err := st.CreateSession(live); err != nil {
		t.Fatal(err)
	}
	task := &store.Task{SessionID: live.ID, Agent: "claude", Cwd: data, Prompt: "p", Status: store.StatusCompleted}
	if err := st.CreateTask(task); err != nil {
		t.Fatal(err)
	}
	tdir := filepath.Join(data, "tasks", task.ID)
	_ = os.MkdirAll(tdir, 0o700)
	env, _ := json.Marshal(map[string]any{"seq": 5, "ts": "2026-01-01T00:00:00Z", "stream": "event",
		"payload": map[string]any{"type": "user", "message": map[string]any{"content": []any{map[string]any{
			"type": "tool_result", "tool_use_id": "toolu_live", "content": big}}}}})
	if err := os.WriteFile(filepath.Join(tdir, "events.jsonl"), append(env, '\n'), 0o600); err != nil {
		t.Fatal(err)
	}
	pl, _ = json.Marshal(map[string]any{"id": "toolu_live", "output": big})
	if _, err := st.InsertEvent(&store.Event{SessionID: live.ID, TaskID: task.ID, TaskSeq: 5, Kind: "tool_result", Payload: pl}); err != nil {
		t.Fatal(err)
	}
	lseq, _ := st.LastEventSeq(live.ID)
	rr = get(live.ID, lseq)
	out.Payload = nil
	if rr.Code != 200 || json.Unmarshal(rr.Body.Bytes(), &out) != nil || out.Payload["output"] != big {
		t.Fatalf("live full = %d", rr.Code)
	}
	// An event of another session cannot be read through this one.
	if rr := get(sess.ID, lseq); rr.Code != 404 {
		t.Fatalf("cross-session = %d", rr.Code)
	}
	// Events that were never truncated are not served.
	small, _ := json.Marshal(map[string]any{"id": "s", "output": "ok"})
	_, _ = st.InsertEvent(&store.Event{SessionID: live.ID, TaskID: task.ID, TaskSeq: 6, Kind: "tool_result", Payload: small})
	sseq, _ := st.LastEventSeq(live.ID)
	if rr := get(live.ID, sseq); rr.Code != http.StatusBadRequest {
		t.Fatalf("untruncated = %d", rr.Code)
	}
}

func itoa(n int64) string { b, _ := json.Marshal(n); return string(b) }
