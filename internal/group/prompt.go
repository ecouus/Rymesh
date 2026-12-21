package group

import (
	"encoding/json"
	"strings"

	"rymesh/internal/store"
)

const maxBody = 6000

func phaseLabel(phase string) string { return pr("phase." + phase) }

func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + pr("truncated")
}

func metaMap(raw json.RawMessage) map[string]any {
	m := map[string]any{}
	_ = json.Unmarshal(raw, &m)
	return m
}

func mstr(m map[string]any, k string) string {
	s, _ := m[k].(string)
	return s
}

// historyLines renders group events the member has not seen (design §4): only
// what other people said, never its own words, and never the scheduler's
// internal records.
func historyLines(evs []*store.GroupEvent, self string) string {
	var lines []string
	for _, e := range evs {
		if e.Sender == self && e.Kind != "plan" {
			continue
		}
		meta := metaMap(e.Meta)
		body := Neutralize(clip(strings.TrimSpace(e.Body), maxBody))
		switch e.Kind {
		case "msg":
			if q, _ := meta["quiet"].(bool); q {
				continue
			}
			lines = append(lines, e.Sender+": "+body)
		case "plan":
			lines = append(lines, pr("hist.plan", e.Seq, body))
		case "approve":
			if ok, _ := meta["approved"].(bool); ok {
				if mstr(meta, "mode") == "adopt" {
					lines = append(lines, pr("hist.adopted", body))
				} else {
					lines = append(lines, pr("hist.approved", body))
				}
			} else {
				lines = append(lines, pr("hist.rejected", body))
			}
		case "assign":
			lines = append(lines, pr("hist.assign", e.Sender, e.Target, body))
		case "report":
			l := pr("hist.report", e.Sender, body)
			if ds := mstr(meta, "diff_stat"); ds != "" {
				l += "\n" + pr("hist.diff", Neutralize(clip(ds, 1500)))
			}
			lines = append(lines, l)
		case "review":
			lines = append(lines, pr("hist.review", e.Sender, mstr(meta, "verdict"), mstr(meta, "to"), body))
		}
	}
	return strings.Join(lines, "\n")
}

// groupMemberNote closes a group turn: who is in the group and how to hand over.
func groupMemberNote(names []string) string {
	at := make([]string, len(names))
	for i, n := range names {
		at[i] = "@" + n
	}
	return pr("note", strings.Join(at, " "))
}

// fixSuffix is appended when the member's last reply had a broken block.
func fixSuffix(note string) string {
	if note == "" {
		return ""
	}
	return "\n\n" + pr("fix", note)
}

func (c *gctx) memberLabel(m *store.GroupMember) string {
	if m.Role == "host" {
		return m.Name + pr("host.suffix")
	}
	return m.Name
}

func execPrompt(c *gctx, t *ExecTask, purpose, body string) string {
	var b strings.Builder
	b.WriteString(pr("exec.head", c.g.Title, t.Name) + "\n")
	switch purpose {
	case "assign":
		b.WriteString(pr("exec.assign", clip(c.st.PlanText, 8000), t.Name, strings.TrimSpace(body)) + "\n")
	case "rework":
		b.WriteString(pr("exec.rework", t.Name, strings.TrimSpace(body)) + "\n")
	case "subreport":
		b.WriteString(pr("exec.subreport", body) + "\n")
	case "continue":
		b.WriteString(pr("exec.continue", t.Name, strings.TrimSpace(t.Task)) + "\n")
	default:
		b.WriteString(strings.TrimSpace(body) + "\n")
	}
	if t.Path != "" {
		b.WriteString("\n" + pr("exec.worktree", t.Branch) + "\n")
	}
	b.WriteString("\n" + pr("exec.rules"))
	if t.Depth < c.set.MaxDepth && purpose != "rework" {
		b.WriteString("\n" + pr("exec.canassign", pr("fmt.assign")))
	}
	return b.String()
}

// wakePrompt is the incremental input of a group-session turn (design §4).
func (s *Scheduler) wakePrompt(c *gctx, m *store.GroupMember, since int64, hop int, instruction, fix string, first bool) (string, int64) {
	evs, _ := s.d.Store.GroupEventsAfter(c.g.ID, since, 400)
	maxSeq := since
	for _, e := range evs {
		if e.Seq > maxSeq {
			maxSeq = e.Seq
		}
	}
	var b strings.Builder
	if first {
		b.WriteString(pr("rules") + "\n\n")
		b.WriteString(pr("you.are", c.memberLabel(m)) + "\n\n")
	}
	head := pr("head", c.g.Title, phaseLabel(c.g.Phase))
	if c.st.Round > 0 {
		head += pr("head.round", c.st.Round)
	}
	if hop > 0 && c.g.Phase == PhaseDiscuss {
		head += pr("head.hop", hop)
	}
	b.WriteString(head + "]\n")
	if h := historyLines(evs, m.Name); h != "" {
		b.WriteString(pr("history.open") + "\n")
		b.WriteString(h + "\n" + pr("history.close") + "\n\n")
	}
	b.WriteString(instruction)
	b.WriteString(fixSuffix(fix))
	b.WriteString("\n\n" + groupMemberNote(c.names()))
	return b.String(), maxSeq
}
