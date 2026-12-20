package importer

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"rymesh/internal/util"
)

var (
	// ErrNotFound: the tool call is not in the transcript (or it is gone).
	ErrNotFound = errors.New("original record not found")
	// ErrForbiddenPath: the recorded path is outside the native history dirs.
	ErrForbiddenPath = errors.New("path outside native history")
)

// nativeRoots are the only directories a transcript may be re-read from.
func (im *Importer) nativeRoots(agent string) []string {
	switch agent {
	case "claude":
		return []string{filepath.Join(im.home, ".claude", "projects")}
	case "codex":
		return []string{filepath.Join(im.home, ".codex", "sessions"), filepath.Join(im.home, ".codex", "archived_sessions")}
	}
	return nil
}

// ValidateNativePath resolves path and accepts it only when it is a .jsonl
// transcript inside the agent's native history directory. Symlinks are
// resolved first, so a link cannot lead out of it.
func (im *Importer) ValidateNativePath(agent, path string) (string, error) {
	if path == "" || filepath.Ext(path) != ".jsonl" {
		return "", ErrForbiddenPath
	}
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", err
	}
	real = filepath.Clean(real)
	low := strings.ToLower(filepath.Base(real))
	if strings.Contains(low, "auth") || strings.Contains(low, "credential") || strings.Contains(low, "token") {
		return "", ErrForbiddenPath
	}
	for _, root := range im.nativeRoots(agent) {
		rr, err := filepath.EvalSymlinks(root)
		if err != nil {
			continue
		}
		if rel, err := filepath.Rel(rr, real); err == nil && rel != "." && !strings.HasPrefix(rel, "..") {
			return real, nil
		}
	}
	return "", ErrForbiddenPath
}

// FullPayload returns the untruncated payload of the tool / tool_result event
// for tool call id, re-read from the session's native transcript. The path
// comes from the session's import state (written by the importer); it is
// validated again here and falls back to locating the transcript by native id.
func (im *Importer) FullPayload(agent, nativeID, recordedPath, kind, id string) (map[string]any, error) {
	if id == "" || (agent != "claude" && agent != "codex") {
		return nil, ErrNotFound
	}
	path := recordedPath
	if path != "" {
		if _, err := os.Stat(path); err != nil {
			path = ""
		}
	}
	if path == "" && nativeID != "" {
		path = im.findNativeFile(agent, nativeID)
	}
	if path == "" {
		return nil, ErrNotFound
	}
	real, err := im.ValidateNativePath(agent, path)
	if err != nil {
		return nil, err
	}
	f, err := os.Open(real)
	if err != nil {
		return nil, ErrNotFound
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 64<<20)
	needle := []byte(id)
	for sc.Scan() {
		line := sc.Bytes()
		if !bytes.Contains(line, needle) {
			continue
		}
		if agent == "claude" {
			var o map[string]any
			if json.Unmarshal(line, &o) != nil {
				continue
			}
			evs, _, _ := parseClaudeRecord(o, nil)
			for _, e := range evs {
				if e.Kind == kind && util.Str(e.Payload["id"]) == id {
					return e.Payload, nil
				}
			}
			continue
		}
		var o struct {
			Timestamp string          `json:"timestamp"`
			Type      string          `json:"type"`
			Payload   json.RawMessage `json:"payload"`
		}
		if json.Unmarshal(line, &o) != nil {
			continue
		}
		var p map[string]any
		_ = json.Unmarshal(o.Payload, &p)
		for _, e := range parseCodexRecord(o.Type, o.Timestamp, p, nil, nil) {
			if e.Kind == kind && util.Str(e.Payload["id"]) == id {
				return e.Payload, nil
			}
		}
	}
	return nil, ErrNotFound
}
