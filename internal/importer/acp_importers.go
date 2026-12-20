package importer

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"rymesh/internal/store"
	"rymesh/internal/util"
)

func acpNormalizeTS(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if _, err := time.Parse(time.RFC3339Nano, raw); err == nil {
		return raw
	}
	if _, err := time.Parse(time.RFC3339, raw); err == nil {
		return raw
	}
	return ""
}

func acpTrimTitle(s string) string {
	s = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(s, "\r", " "), "\n", " "))
	r := []rune(s)
	if len(r) > 60 {
		return string(r[:60]) + "…"
	}
	return s
}

func acpRecordErr(rep *ImportReport, path string, err error) {
	rep.Errors++
	if len(rep.ErrorSamples) < 10 {
		rep.ErrorSamples = append(rep.ErrorSamples, fmt.Sprintf("%s: %v", path, err))
	}
}

var (
	agyUserReqRe = regexp.MustCompile(`(?s)<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>`)
	agyMetaTagRe = regexp.MustCompile(`(?s)<(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|CONTEXT_SUMMARY|SYSTEM_MESSAGE)>.*?</(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|CONTEXT_SUMMARY|SYSTEM_MESSAGE)>`)
)

func cleanAgyUserText(raw string) string {
	if m := agyUserReqRe.FindStringSubmatch(raw); len(m) == 2 {
		return strings.TrimSpace(m[1])
	}
	cleaned := agyMetaTagRe.ReplaceAllString(raw, "")
	return strings.TrimSpace(cleaned)
}

// importAgy imports Antigravity CLI conversations stored under
// ~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl.
func (im *Importer) importAgy(rep *ImportReport) {
	brainDir := filepath.Join(im.home, ".gemini", "antigravity-cli", "brain")
	entries, err := os.ReadDir(brainDir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		convID := entry.Name()
		logsDir := filepath.Join(brainDir, convID, ".system_generated", "logs")
		path := filepath.Join(logsDir, "transcript_full.jsonl")
		if _, err := os.Stat(path); err != nil {
			path = filepath.Join(logsDir, "transcript.jsonl")
			if _, err := os.Stat(path); err != nil {
				continue
			}
		}
		rep.AgyFiles++
		k, same := im.unchanged(path)
		if same {
			rep.Skipped++
			continue
		}
		sn, ok, err := im.parseAgyTranscript(convID, path, k)
		if err != nil {
			acpRecordErr(rep, path, err)
			continue
		}
		if !ok {
			im.remember(path, k)
			rep.Skipped++
			continue
		}
		if im.excluded(sn.cwd) {
			im.remember(path, k)
			rep.Excluded++
			continue
		}
		if err := im.storeSnapshot(sn, rep); err != nil {
			acpRecordErr(rep, path, err)
			continue
		}
		im.remember(path, k)
	}
}

func (im *Importer) parseAgyTranscript(convID, path string, k fileKey) (snapshot, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return snapshot{}, false, err
	}
	defer f.Close()

	var events []store.ImportedEvent
	var title, created, updated, cwd string
	hasExplicitUser := false

	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var rec struct {
			Source    string `json:"source"`
			Type      string `json:"type"`
			CreatedAt string `json:"created_at"`
			Content   string `json:"content"`
			Thinking  string `json:"thinking"`
			ToolCalls []struct {
				Name string `json:"name"`
				Args any    `json:"args"`
			} `json:"tool_calls"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil {
			continue
		}
		ts := acpNormalizeTS(rec.CreatedAt)
		if ts != "" {
			if created == "" {
				created = ts
			}
			updated = ts
		}
		switch rec.Type {
		case "USER_INPUT":
			if rec.Source != "USER_EXPLICIT" {
				continue
			}
			text := cleanAgyUserText(rec.Content)
			if text == "" {
				continue
			}
			hasExplicitUser = true
			if title == "" {
				title = acpTrimTitle(text)
			}
			events = append(events, store.ImportedEvent{
				TS:      ts,
				Kind:    "user",
				Payload: map[string]any{"text": text},
			})
		case "PLANNER_RESPONSE":
			if t := strings.TrimSpace(rec.Thinking); t != "" {
				events = append(events, store.ImportedEvent{
					TS:      ts,
					Kind:    "thinking",
					Payload: map[string]any{"text": t},
				})
			}
			for _, tc := range rec.ToolCalls {
				if tc.Name == "" {
					continue
				}
				if cwd == "" {
					cwd = inferCwdFromToolArgs(tc.Args, im.home)
				}
				events = append(events, store.ImportedEvent{
					TS:   ts,
					Kind: "tool_use",
					Payload: map[string]any{
						"name":  tc.Name,
						"input": tc.Args,
					},
				})
			}
			if c := strings.TrimSpace(rec.Content); c != "" {
				events = append(events, store.ImportedEvent{
					TS:      ts,
					Kind:    "assistant",
					Payload: map[string]any{"text": c},
				})
			}
		}
	}
	if err := sc.Err(); err != nil {
		return snapshot{}, false, err
	}
	if !hasExplicitUser || len(events) == 0 {
		return snapshot{}, false, nil
	}
	if created == "" {
		created = time.Unix(0, k.mtime).UTC().Format(time.RFC3339)
	}
	if updated == "" {
		updated = created
	}
	if cwd == "" {
		cwd = im.home
	}
	return snapshot{
		agent:    "agy",
		nativeID: convID,
		cwd:      cwd,
		title:    firstNonEmpty(title, "Antigravity"),
		created:  created,
		updated:  updated,
		stamp:    path + ":" + strconv.FormatInt(k.size, 10) + ":" + strconv.FormatInt(k.mtime, 10),
		events:   events,
	}, true, nil
}

func inferCwdFromToolArgs(args any, home string) string {
	m, ok := args.(map[string]any)
	if !ok {
		return ""
	}
	for _, key := range []string{"Path", "path", "Cwd", "cwd", "Directory", "SearchPath"} {
		v, ok := m[key].(string)
		if !ok {
			continue
		}
		v = strings.Trim(strings.TrimSpace(v), `"`)
		if !filepath.IsAbs(v) {
			continue
		}
		if home != "" && strings.HasPrefix(v, filepath.Join(home, ".gemini")) {
			continue
		}
		if st, err := os.Stat(v); err == nil {
			if st.IsDir() {
				return v
			}
			return filepath.Dir(v)
		}
	}
	return ""
}

// importPi imports Pi coding agent JSONL sessions stored under
// ~/.pi/agent/sessions/--<encoded-path>--/<timestamp>_<session-id>.jsonl
// (or PI_CODING_AGENT_SESSION_DIR / PI_CODING_AGENT_DIR).
func (im *Importer) importPi(rep *ImportReport) {
	sessionsDir := strings.TrimSpace(os.Getenv("PI_CODING_AGENT_SESSION_DIR"))
	if sessionsDir == "" {
		base := strings.TrimSpace(os.Getenv("PI_CODING_AGENT_DIR"))
		if base == "" {
			base = filepath.Join(im.home, ".pi", "agent")
		}
		sessionsDir = filepath.Join(base, "sessions")
	}
	if st, err := os.Stat(sessionsDir); err != nil || !st.IsDir() {
		return
	}
	_ = filepath.WalkDir(sessionsDir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".jsonl") {
			return nil
		}
		rep.PiFiles++
		k, same := im.unchanged(path)
		if same {
			rep.Skipped++
			return nil
		}
		sn, ok, err := im.parsePiOrDshJSONL("pi", path, k)
		if err != nil {
			acpRecordErr(rep, path, err)
			return nil
		}
		if !ok {
			im.remember(path, k)
			rep.Skipped++
			return nil
		}
		if im.excluded(sn.cwd) {
			im.remember(path, k)
			rep.Excluded++
			return nil
		}
		if err := im.storeSnapshot(sn, rep); err != nil {
			acpRecordErr(rep, path, err)
			return nil
		}
		im.remember(path, k)
		return nil
	})
}

// importDsh imports DeepSeek Harness (`dsh`) JSONL sessions stored under
// $DSH_HOME/sessions or $DSH_HOME/session-logs (default ~/.dsh).
func (im *Importer) importDsh(rep *ImportReport) {
	base := strings.TrimSpace(os.Getenv("DSH_HOME"))
	if base == "" {
		base = filepath.Join(im.home, ".dsh")
	}
	for _, sub := range []string{"sessions", "session-logs"} {
		dir := filepath.Join(base, sub)
		if st, err := os.Stat(dir); err != nil || !st.IsDir() {
			continue
		}
		_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".jsonl") {
				return nil
			}
			rep.DshFiles++
			k, same := im.unchanged(path)
			if same {
				rep.Skipped++
				return nil
			}
			sn, ok, err := im.parsePiOrDshJSONL("dsh", path, k)
			if err != nil {
				acpRecordErr(rep, path, err)
				return nil
			}
			if !ok {
				im.remember(path, k)
				rep.Skipped++
				return nil
			}
			if im.excluded(sn.cwd) {
				im.remember(path, k)
				rep.Excluded++
				return nil
			}
			if err := im.storeSnapshot(sn, rep); err != nil {
				acpRecordErr(rep, path, err)
				return nil
			}
			im.remember(path, k)
			return nil
		})
	}
}

func (im *Importer) parsePiOrDshJSONL(agentName, path string, k fileKey) (snapshot, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return snapshot{}, false, err
	}
	defer f.Close()

	var events []store.ImportedEvent
	var nativeID, cwd, title, created, updated string

	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var raw map[string]any
		if json.Unmarshal([]byte(line), &raw) != nil {
			continue
		}
		typ := util.Str(raw["type"])
		ts := acpNormalizeTS(firstNonEmpty(util.Str(raw["timestamp"]), util.Str(raw["created_at"]), util.Str(raw["ts"])))
		if ts != "" {
			if created == "" {
				created = ts
			}
			updated = ts
		}
		if typ == "session" || typ == "session_start" || typ == "session_created" {
			if id := firstNonEmpty(util.Str(raw["id"]), util.Str(raw["session_id"])); id != "" && nativeID == "" {
				nativeID = id
			}
			if c := firstNonEmpty(util.Str(raw["cwd"]), util.Str(raw["working_dir"])); c != "" && cwd == "" {
				cwd = c
			}
			if t := util.Str(raw["title"]); t != "" && title == "" {
				title = acpTrimTitle(t)
			}
			continue
		}
		if cwd == "" {
			if c := firstNonEmpty(util.Str(raw["cwd"]), util.Str(raw["working_dir"])); c != "" {
				cwd = c
			}
		}
		if nativeID == "" {
			if id := util.Str(raw["session_id"]); id != "" {
				nativeID = id
			}
		}

		// Extract message object: either nested under raw["message"] or top-level.
		msg := raw
		if nested, ok := raw["message"].(map[string]any); ok {
			msg = nested
		}
		role := util.Str(msg["role"])
		if role == "" {
			switch typ {
			case "user_message", "user":
				role = "user"
			case "assistant_message", "assistant":
				role = "assistant"
			}
		}
		if role != "user" && role != "assistant" {
			continue
		}
		content := msg["content"]
		if content == nil {
			content = msg["text"]
		}
		appendGenericContent(&events, role, content, ts, &title)
	}
	if err := sc.Err(); err != nil {
		return snapshot{}, false, err
	}
	if len(events) == 0 {
		return snapshot{}, false, nil
	}
	if nativeID == "" {
		base := strings.TrimSuffix(filepath.Base(path), ".jsonl")
		if _, after, ok := strings.Cut(base, "_"); ok && after != "" {
			nativeID = after
		} else {
			nativeID = base
		}
	}
	if created == "" {
		created = time.Unix(0, k.mtime).UTC().Format(time.RFC3339)
	}
	if updated == "" {
		updated = created
	}
	if cwd == "" {
		cwd = im.home
	}
	return snapshot{
		agent:    agentName,
		nativeID: nativeID,
		cwd:      cwd,
		title:    firstNonEmpty(title, agentName),
		created:  created,
		updated:  updated,
		stamp:    path + ":" + strconv.FormatInt(k.size, 10) + ":" + strconv.FormatInt(k.mtime, 10),
		events:   events,
	}, true, nil
}

func appendGenericContent(events *[]store.ImportedEvent, role string, content any, ts string, title *string) {
	switch v := content.(type) {
	case string:
		text := strings.TrimSpace(v)
		if text == "" {
			return
		}
		if role == "user" && *title == "" {
			*title = acpTrimTitle(text)
		}
		*events = append(*events, store.ImportedEvent{
			TS:      ts,
			Kind:    role,
			Payload: map[string]any{"text": text},
		})
	case []any:
		var textParts []string
		for _, item := range v {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			bt := util.Str(m["type"])
			switch bt {
			case "text", "input_text", "output_text":
				if s := strings.TrimSpace(util.Str(m["text"])); s != "" {
					textParts = append(textParts, s)
				}
			case "thinking", "reasoning":
				if s := strings.TrimSpace(firstNonEmpty(util.Str(m["thinking"]), util.Str(m["text"]))); s != "" {
					*events = append(*events, store.ImportedEvent{
						TS:      ts,
						Kind:    "thinking",
						Payload: map[string]any{"text": s},
					})
				}
			case "toolCall", "tool_use":
				name := util.Str(m["name"])
				if name != "" {
					in := m["arguments"]
					if in == nil {
						in = m["input"]
					}
					*events = append(*events, store.ImportedEvent{
						TS:      ts,
						Kind:    "tool_use",
						Payload: map[string]any{"name": name, "input": in},
					})
				}
			}
		}
		if joined := strings.TrimSpace(strings.Join(textParts, "\n")); joined != "" {
			if role == "user" && *title == "" {
				*title = acpTrimTitle(joined)
			}
			*events = append(*events, store.ImportedEvent{
				TS:      ts,
				Kind:    role,
				Payload: map[string]any{"text": joined},
			})
		}
	}
}
