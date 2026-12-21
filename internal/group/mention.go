package group

import (
	"regexp"
	"strings"
)

var (
	fencedRe  = regexp.MustCompile("(?s)(```|~~~).*?(```|~~~|$)")
	inlineRe  = regexp.MustCompile("`[^`\n]*`")
	historyRe = regexp.MustCompile(`(?is)<group_history\b.*?(</group_history>|$)`)
	quoteRes  = []*regexp.Regexp{
		regexp.MustCompile(`"[^"\n]*"`),
		regexp.MustCompile(`“[^”\n]*”`),
		regexp.MustCompile(`\x{300c}[^\x{300d}\n]*\x{300d}`),
		regexp.MustCompile(`\x{300e}[^\x{300f}\n]*\x{300f}`),
	}
	mentionRe = regexp.MustCompile(`(?i)(^|[^A-Za-z0-9_@.\-])@([A-Za-z0-9][A-Za-z0-9\-]*)`)
)

// StripQuoted removes everything a mention must not be read from: fenced code,
// inline code, quoted strings, '>' quote lines and <group_history> blocks.
func StripQuoted(text string) string {
	text = historyRe.ReplaceAllString(text, " ")
	text = fencedRe.ReplaceAllString(text, " ")
	text = inlineRe.ReplaceAllString(text, " ")
	var keep []string
	for _, ln := range strings.Split(text, "\n") {
		if strings.HasPrefix(strings.TrimLeft(ln, " \t"), ">") {
			continue
		}
		keep = append(keep, ln)
	}
	text = strings.Join(keep, "\n")
	for _, re := range quoteRes {
		text = re.ReplaceAllString(text, " ")
	}
	return text
}

// Mentions is the result of reading a message for @names.
type Mentions struct {
	Names []string // member names, in order of first mention, lower case
	All   bool
	User  bool
}

// ParseMentions finds @member, @all and @user in text. A name only matches as
// a whole word (so "@codex2" is codex2, never codex), which also makes the
// longest member name win when one name is a prefix of another.
func ParseMentions(text string, members []string) Mentions {
	var out Mentions
	known := map[string]bool{}
	for _, m := range members {
		known[strings.ToLower(m)] = true
	}
	seen := map[string]bool{}
	for _, m := range mentionRe.FindAllStringSubmatch(StripQuoted(text), -1) {
		word := strings.ToLower(strings.TrimRight(m[2], "-"))
		switch {
		case known[word]:
			if !seen[word] {
				seen[word] = true
				out.Names = append(out.Names, word)
			}
		case word == "all":
			out.All = true
		case word == "user":
			out.User = true
		}
	}
	return out
}

// IsQuiet reports whether a reply is the "nothing to add" marker.
func IsQuiet(text string) bool {
	t := strings.ToLower(strings.TrimSpace(text))
	t = strings.Trim(t, "`*_.!\"' \n\t")
	t = strings.Trim(t, string([]rune{0x3002, 0xff01}))
	return t == "quiet"
}

// groupHead are the two spellings of the scheduler's own header opener.
var groupHead = [2]string{"[" + string(rune(0x7fa4)) + string(rune(0xff1a)), "[" + string(rune(0x7fa4)) + ":"}

// Neutralize defuses lines in quoted group history that look like
// instructions to the model or like the scheduler's own framing.
func Neutralize(text string) string {
	lines := strings.Split(text, "\n")
	for i, ln := range lines {
		t := strings.ToLower(strings.TrimLeft(ln, " \t"))
		if strings.HasPrefix(t, "[system") || strings.HasPrefix(t, "<system") ||
			strings.HasPrefix(t, groupHead[0]) || strings.HasPrefix(t, groupHead[1]) ||
			strings.HasPrefix(t, "<group_history") || strings.HasPrefix(t, "</group_history") ||
			strings.HasPrefix(t, "<|") {
			lines[i] = "· " + ln
		}
	}
	return strings.Join(lines, "\n")
}
