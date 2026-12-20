package ingest

import (
	"bufio"
	"encoding/json"
	"errors"
	"os"
	"strings"

	"rymesh/internal/util"
)

// ErrNotFound means the original record could not be located.
var ErrNotFound = errors.New("original record not found")

// FullPayloadFromLog re-reads a task's events.jsonl and returns the untruncated
// payload of the tool / tool_result event with the given tool call id. The
// caller must pass the path of a task log the program itself created.
func FullPayloadFromLog(path, agent, kind, id string) (map[string]any, error) {
	if id == "" {
		return nil, ErrNotFound
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	br := bufio.NewReaderSize(f, 256*1024)
	var found map[string]any
	for {
		line, n, ok := readEventLine(br, 64<<20)
		if !ok {
			break
		}
		_ = n
		if line == nil || !strings.Contains(string(line), id) {
			continue
		}
		var env struct {
			TS      string          `json:"ts"`
			Stream  string          `json:"stream"`
			Payload json.RawMessage `json:"payload"`
		}
		if json.Unmarshal(line, &env) != nil || env.Stream != "event" {
			continue
		}
		var raw any
		if json.Unmarshal(env.Payload, &raw) != nil {
			continue
		}
		for _, ev := range normalizeEvent(agent, raw, env.TS) {
			if ev.Kind != kind {
				continue
			}
			if p, ok := ev.Payload.(map[string]any); ok && util.Str(p["id"]) == id {
				found = p // later records of the same call are more complete
			}
		}
	}
	if found == nil {
		return nil, ErrNotFound
	}
	return found, nil
}
