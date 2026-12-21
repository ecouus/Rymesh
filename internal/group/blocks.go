package group

import (
	"fmt"
	"regexp"
	"strings"
)

// Structured blocks (design §6): Agents write ```rymesh-plan / rymesh-assign /
// rymesh-review fenced blocks in their final reply and the scheduler parses
// them. Nothing is ever executed from a block; it is data.

type Assign struct {
	To       string
	Worktree string // new | same
	Name     string
	Task     string
}

type Review struct {
	Verdict string // pass | rework
	To      string
	Note    string
}

type Plan struct {
	Title string
	Body  string
}

type Blocks struct {
	Plans   []Plan
	Assigns []Assign
	Reviews []Review
	Errors  []string
}

var blockTags = map[string]bool{"rymesh-plan": true, "rymesh-assign": true, "rymesh-review": true}

var titlePrefixes = strings.Split(pr("title.prefixes"), "\n")

var nameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,39}$`)

type rawBlock struct {
	tag  string
	body string
}

// extractBlocks returns the rymesh-* fenced blocks that sit at the top level
// of text (a block shown inside another code fence is an example, not a block).
func extractBlocks(text string) (blocks []rawBlock, errs []string) {
	lines := strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	for i := 0; i < len(lines); i++ {
		t := strings.TrimSpace(lines[i])
		if !strings.HasPrefix(t, "```") && !strings.HasPrefix(t, "~~~") {
			continue
		}
		fence := t[:3]
		for len(t) > len(fence) && t[len(fence)] == fence[0] {
			fence += string(fence[0])
		}
		info := strings.TrimSpace(t[len(fence):])
		tag := ""
		if f := strings.Fields(info); len(f) > 0 {
			tag = strings.ToLower(f[0])
		}
		var body []string
		closed := false
		j := i + 1
		for ; j < len(lines); j++ {
			ct := strings.TrimSpace(lines[j])
			if strings.HasPrefix(ct, fence) && strings.Trim(ct, string(fence[0])) == "" {
				closed = true
				break
			}
			body = append(body, lines[j])
		}
		if blockTags[tag] {
			if !closed {
				errs = append(errs, fmt.Sprintf("%s 块没有结束的 ```", tag))
			} else {
				blocks = append(blocks, rawBlock{tag: tag, body: strings.Join(body, "\n")})
			}
		}
		i = j // skip the fence body, whatever it is
	}
	return
}

// ParseBlocks reads every structured block in a final reply. members is the
// set of valid member names (lower case).
func ParseBlocks(text string, members []string) Blocks {
	var out Blocks
	raw, errs := extractBlocks(text)
	out.Errors = append(out.Errors, errs...)
	known := map[string]bool{}
	for _, m := range members {
		known[m] = true
	}
	for _, b := range raw {
		switch b.tag {
		case "rymesh-plan":
			p, err := parsePlan(b.body)
			if err != nil {
				out.Errors = append(out.Errors, err.Error())
				continue
			}
			out.Plans = append(out.Plans, p)
		case "rymesh-assign":
			as, err := parseAssigns(b.body, known)
			if err != nil {
				out.Errors = append(out.Errors, err.Error())
				continue
			}
			out.Assigns = append(out.Assigns, as...)
		case "rymesh-review":
			rv, err := parseReview(b.body, known)
			if err != nil {
				out.Errors = append(out.Errors, err.Error())
				continue
			}
			out.Reviews = append(out.Reviews, rv)
		}
	}
	return out
}

func parsePlan(body string) (Plan, error) {
	body = strings.TrimSpace(body)
	if len([]rune(body)) < 8 {
		return Plan{}, fmt.Errorf("rymesh-plan 块内容太短，需要写出标题、步骤和验收标准")
	}
	p := Plan{Body: body}
	for _, ln := range strings.Split(body, "\n") {
		t := strings.TrimSpace(ln)
		for _, pre := range titlePrefixes {
			if strings.HasPrefix(t, pre) {
				p.Title = strings.TrimSpace(strings.TrimPrefix(t, pre))
			}
		}
		if p.Title != "" {
			break
		}
	}
	if p.Title == "" {
		p.Title = strings.TrimSpace(strings.SplitN(body, "\n", 2)[0])
		if r := []rune(p.Title); len(r) > 60 {
			p.Title = string(r[:60])
		}
	}
	return p, nil
}

// kv is one "key: value" pair of the tiny YAML subset the blocks use.
type kv struct {
	key, val string
}

// parseItems reads a list of flat maps:
//
//   - to: codex
//     task: |
//     multi-line text
//
// Values are plain strings; "|" starts an indented block; "#" comments after a
// plain value are dropped.
func parseItems(body string) ([][]kv, error) {
	lines := strings.Split(strings.ReplaceAll(body, "\t", "  "), "\n")
	var items [][]kv
	var cur []kv
	flush := func() {
		if cur != nil {
			items = append(items, cur)
			cur = nil
		}
	}
	for i := 0; i < len(lines); i++ {
		ln := lines[i]
		if strings.TrimSpace(ln) == "" || strings.HasPrefix(strings.TrimSpace(ln), "#") {
			continue
		}
		indent := len(ln) - len(strings.TrimLeft(ln, " "))
		t := strings.TrimSpace(ln)
		if strings.HasPrefix(t, "- ") || t == "-" {
			flush()
			cur = []kv{}
			t = strings.TrimSpace(strings.TrimPrefix(t, "-"))
			if t == "" {
				continue
			}
			indent += 2
		} else if cur == nil {
			cur = []kv{}
		}
		k, v, ok := strings.Cut(t, ":")
		if !ok {
			return nil, fmt.Errorf("第 %d 行不是 键: 值 的格式：%q", i+1, t)
		}
		k = strings.ToLower(strings.TrimSpace(k))
		v = strings.TrimSpace(v)
		if v == "|" || v == ">" || v == "|-" {
			var buf []string
			blockIndent := -1
			for i+1 < len(lines) {
				nx := lines[i+1]
				if strings.TrimSpace(nx) == "" {
					buf = append(buf, "")
					i++
					continue
				}
				ni := len(nx) - len(strings.TrimLeft(nx, " "))
				if ni <= indent {
					break
				}
				if blockIndent < 0 {
					blockIndent = ni
				}
				if ni < blockIndent {
					break
				}
				buf = append(buf, nx[blockIndent:])
				i++
			}
			v = strings.TrimSpace(strings.Join(buf, "\n"))
		} else {
			if idx := strings.Index(v, " #"); idx >= 0 {
				v = strings.TrimSpace(v[:idx])
			}
			v = strings.Trim(v, `"'`)
		}
		cur = append(cur, kv{k, v})
	}
	flush()
	return items, nil
}

func get(item []kv, key string) string {
	for _, p := range item {
		if p.key == key {
			return p.val
		}
	}
	return ""
}

func parseAssigns(body string, known map[string]bool) ([]Assign, error) {
	items, err := parseItems(body)
	if err != nil {
		return nil, fmt.Errorf("rymesh-assign 格式错误：%v", err)
	}
	if len(items) == 0 {
		return nil, fmt.Errorf("rymesh-assign 块是空的，至少要有一项 - to: ... task: ...")
	}
	var out []Assign
	for n, it := range items {
		a := Assign{
			To: strings.ToLower(strings.TrimPrefix(get(it, "to"), "@")), Worktree: strings.ToLower(get(it, "worktree")),
			Name: strings.ToLower(get(it, "name")), Task: get(it, "task"),
		}
		if a.To == "" {
			return nil, fmt.Errorf("rymesh-assign 第 %d 项缺少 to", n+1)
		}
		if !known[a.To] {
			return nil, fmt.Errorf("rymesh-assign 第 %d 项的 to: %s 不是群成员", n+1, a.To)
		}
		if strings.TrimSpace(a.Task) == "" {
			return nil, fmt.Errorf("rymesh-assign 第 %d 项缺少 task", n+1)
		}
		switch a.Worktree {
		case "", "new", "same":
		default:
			return nil, fmt.Errorf("rymesh-assign 第 %d 项的 worktree 只能是 new 或 same", n+1)
		}
		if a.Worktree == "" {
			a.Worktree = "new"
		}
		if a.Name != "" && !nameRe.MatchString(a.Name) {
			return nil, fmt.Errorf("rymesh-assign 第 %d 项的 name 只能用小写字母、数字和 -（最长 40）", n+1)
		}
		out = append(out, a)
	}
	return out, nil
}

func parseReview(body string, known map[string]bool) (Review, error) {
	items, err := parseItems(body)
	if err != nil || len(items) != 1 {
		if err == nil {
			err = fmt.Errorf("一个 rymesh-review 块只写一项")
		}
		return Review{}, fmt.Errorf("rymesh-review 格式错误：%v", err)
	}
	it := items[0]
	r := Review{Verdict: strings.ToLower(get(it, "verdict")), To: strings.ToLower(strings.TrimPrefix(get(it, "to"), "@")),
		Note: get(it, "note")}
	if r.Verdict != "pass" && r.Verdict != "rework" {
		return Review{}, fmt.Errorf("rymesh-review 的 verdict 只能是 pass 或 rework")
	}
	if r.Verdict == "rework" && r.To == "" {
		return Review{}, fmt.Errorf("rymesh-review 选 rework 时必须写 to（打回给谁）")
	}
	return r, nil
}
