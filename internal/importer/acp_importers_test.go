package importer

import (
	"io"
	"log"
	"os"
	"path/filepath"
	"testing"

	"rymesh/internal/store"
)

func TestImportAgyPiDsh(t *testing.T) {
	home := t.TempDir()
	dbPath := filepath.Join(t.TempDir(), "rymesh.db")
	st, err := store.OpenStore(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()

	// 1. Antigravity transcript (should import main user conversation & skip subagent)
	agyMain := filepath.Join(home, ".gemini", "antigravity-cli", "brain", "conv-main-1", ".system_generated", "logs")
	if err := os.MkdirAll(agyMain, 0o755); err != nil {
		t.Fatal(err)
	}
	agyContent := `{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-12-18T06:34:17Z","content":"<USER_REQUEST>\n帮我检查代码\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nnow\n</ADDITIONAL_METADATA>"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-18T06:34:20Z","thinking":"先读文件","tool_calls":[{"name":"read_file","args":{"Path":"/tmp/a.go"}}],"content":"代码看起来没问题。"}
`
	if err := os.WriteFile(filepath.Join(agyMain, "transcript.jsonl"), []byte(agyContent), 0o644); err != nil {
		t.Fatal(err)
	}
	agySub := filepath.Join(home, ".gemini", "antigravity-cli", "brain", "conv-sub-1", ".system_generated", "logs")
	if err := os.MkdirAll(agySub, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(agySub, "transcript.jsonl"), []byte(`{"source":"SYSTEM","type":"USER_INPUT","content":"internal subagent"}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// 2. Pi session JSONL
	piDir := filepath.Join(home, ".pi", "agent", "sessions", "--tmp-proj--")
	if err := os.MkdirAll(piDir, 0o755); err != nil {
		t.Fatal(err)
	}
	piContent := `{"type":"session","id":"pi-sess-1","cwd":"/tmp/proj","timestamp":"2026-12-19T08:00:00Z"}
{"type":"message","timestamp":"2026-12-19T08:00:01Z","message":{"role":"user","content":[{"type":"text","text":"修复登录 bug"}]}}
{"type":"message","timestamp":"2026-12-19T08:00:05Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":"检查 token"},{"type":"text","text":"已修复。"}]}}
`
	if err := os.WriteFile(filepath.Join(piDir, "20261219_pi-sess-1.jsonl"), []byte(piContent), 0o644); err != nil {
		t.Fatal(err)
	}

	// 3. DeepSeek Harness (dsh) session JSONL
	dshDir := filepath.Join(home, ".dsh", "sessions")
	if err := os.MkdirAll(dshDir, 0o755); err != nil {
		t.Fatal(err)
	}
	dshContent := `{"type":"session_start","session_id":"dsh-sess-1","cwd":"/tmp/dsh-proj","created_at":"2026-12-20T09:00:00Z"}
{"type":"user_message","created_at":"2026-12-20T09:00:01Z","text":"解释一下这个架构"}
{"type":"assistant_message","created_at":"2026-12-20T09:00:04Z","text":"这是一个事件驱动架构。"}
`
	if err := os.WriteFile(filepath.Join(dshDir, "dsh-sess-1.jsonl"), []byte(dshContent), 0o644); err != nil {
		t.Fatal(err)
	}

	t.Setenv("PI_CODING_AGENT_SESSION_DIR", "")
	t.Setenv("PI_CODING_AGENT_DIR", "")
	t.Setenv("DSH_HOME", "")

	im := NewImporter(st, log.New(io.Discard, "", 0), nil, 0)
	im.home = home
	rep := im.ImportAll()
	if rep.AgyFiles != 2 || rep.PiFiles != 1 || rep.DshFiles != 1 {
		t.Fatalf("unexpected file counts: %+v", rep)
	}
	if rep.Imported != 3 {
		t.Fatalf("want 3 imported sessions, got %+v", rep)
	}

	for _, tc := range []struct {
		agent, nativeID, wantTitle string
	}{
		{"agy", "conv-main-1", "帮我检查代码"},
		{"pi", "pi-sess-1", "修复登录 bug"},
		{"dsh", "dsh-sess-1", "解释一下这个架构"},
	} {
		s, err := st.FindNativeSession(tc.agent, tc.nativeID)
		if err != nil {
			t.Fatalf("missing session %s/%s: %v", tc.agent, tc.nativeID, err)
		}
		if s.Title != tc.wantTitle {
			t.Fatalf("%s title = %q, want %q", tc.agent, s.Title, tc.wantTitle)
		}
	}
}
