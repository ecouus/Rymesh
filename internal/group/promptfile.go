package group

import (
	_ "embed"
	"fmt"
	"strings"
)

//go:embed prompts.txt
var promptsRaw string

var promptTable = func() map[string]string {
	out := map[string]string{}
	key := ""
	var buf []string
	flush := func() {
		if key != "" {
			out[key] = strings.TrimRight(strings.Join(buf, "\n"), "\n")
		}
	}
	for _, ln := range strings.Split(promptsRaw, "\n") {
		switch {
		case strings.HasPrefix(ln, "=== "):
			flush()
			key, buf = strings.TrimSpace(ln[4:]), nil
		case key == "":
			// header comments before the first section
		default:
			buf = append(buf, ln)
		}
	}
	flush()
	return out
}()

// pr returns a prompt template, filled in with args when there are any.
func pr(key string, args ...any) string {
	s, ok := promptTable[key]
	if !ok {
		panic("group: missing prompt " + key)
	}
	if len(args) == 0 {
		return s
	}
	return fmt.Sprintf(s, args...)
}
