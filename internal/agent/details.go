package agent

import (
	"bufio"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type MCPItem struct {
	Name   string `json:"name"`
	Detail string `json:"detail,omitempty"`
}

type SkillItem struct {
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
	Source      string `json:"source,omitempty"`
}

type AgentDetails struct {
	Agent        string      `json:"agent"`
	Label        string      `json:"label"`
	Version      string      `json:"version,omitempty"`
	Binary       string      `json:"binary,omitempty"`
	DefaultModel string      `json:"default_model,omitempty"`
	MCP          []MCPItem   `json:"mcp"`
	Skills       []SkillItem `json:"skills"`
}

// InspectAgentDetails returns read-only MCP and Skill inventory for an agent.
// MCP entries come only from the official CLI's own `mcp list` subcommand;
// skills are read from SKILL.md frontmatter. Credentials are never read.
func InspectAgentDetails(ctx context.Context, homeDir string, info AgentInfo) AgentDetails {
	out := AgentDetails{
		Agent:        info.Name,
		Label:        info.Label,
		Version:      info.Version,
		Binary:       info.Binary,
		DefaultModel: info.Model,
		MCP:          []MCPItem{},
		Skills:       []SkillItem{},
	}
	if homeDir == "" {
		homeDir, _ = os.UserHomeDir()
	}
	if info.Available && info.Binary != "" {
		out.MCP = listCLIMCP(ctx, info.Name, info.Binary)
	}
	out.Skills = listAgentSkills(homeDir, info.Name)
	return out
}

func listCLIMCP(ctx context.Context, agentName, bin string) []MCPItem {
	var args []string
	switch agentName {
	case "claude", "codex", "agy":
		args = []string{"mcp", "list"}
	default:
		return []MCPItem{}
	}
	qctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	cmd := exec.CommandContext(qctx, bin, args...)
	cmd.Stdin = nil
	raw, err := cmd.Output()
	if err != nil || len(raw) == 0 {
		return []MCPItem{}
	}
	items := []MCPItem{}
	sc := bufio.NewScanner(strings.NewReader(string(raw)))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "Checking") ||
			strings.HasPrefix(line, "No MCP") ||
			strings.HasPrefix(line, "Name") ||
			strings.HasPrefix(line, "---") ||
			strings.HasPrefix(line, "===") {
			continue
		}
		if name, detail, ok := strings.Cut(line, ":"); ok && !strings.Contains(name, " ") {
			items = append(items, MCPItem{
				Name:   strings.TrimSpace(name),
				Detail: strings.TrimSpace(detail),
			})
			continue
		}
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		name := strings.TrimRight(fields[0], ":")
		detail := ""
		if len(fields) > 1 {
			detail = strings.Join(fields[1:], " ")
		}
		items = append(items, MCPItem{Name: name, Detail: detail})
	}
	return items
}

func listAgentSkills(homeDir, agentName string) []SkillItem {
	if homeDir == "" {
		return []SkillItem{}
	}
	type dirSpec struct {
		path   string
		source string
	}
	dirs := []dirSpec{
		{filepath.Join(homeDir, ".agents", "skills"), "shared"},
	}
	switch agentName {
	case "claude":
		dirs = append(dirs, dirSpec{filepath.Join(homeDir, ".claude", "skills"), "claude"})
	case "codex":
		dirs = append(dirs, dirSpec{filepath.Join(homeDir, ".codex", "skills"), "codex"})
	case "agy":
		dirs = append(dirs,
			dirSpec{filepath.Join(homeDir, ".gemini", "antigravity-cli", "skills"), "agy"},
			dirSpec{filepath.Join(homeDir, ".gemini", "antigravity-cli", "builtin", "skills"), "builtin"},
		)
	case "hermes":
		dirs = append(dirs, dirSpec{filepath.Join(homeDir, ".hermes", "skills"), "hermes"})
	case "pi":
		dirs = append(dirs, dirSpec{filepath.Join(homeDir, ".pi", "skills"), "pi"})
	case "dsh":
		dirs = append(dirs, dirSpec{filepath.Join(homeDir, ".dsh", "skills"), "dsh"})
	}

	seen := map[string]bool{}
	out := []SkillItem{}
	for _, d := range dirs {
		entries, err := os.ReadDir(d.path)
		if err != nil {
			continue
		}
		for _, e := range entries {
			full := filepath.Join(d.path, e.Name())
			if !e.IsDir() {
				st, statErr := os.Stat(full)
				if statErr != nil || !st.IsDir() {
					continue
				}
			}
			mdPath := filepath.Join(full, "SKILL.md")
			name, desc, ok := parseSkillFrontmatter(mdPath, e.Name())
			if !ok || seen[name] {
				continue
			}
			seen[name] = true
			out = append(out, SkillItem{Name: name, Description: desc, Source: d.source})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

func parseSkillFrontmatter(path, fallbackName string) (name, desc string, ok bool) {
	f, err := os.Open(path)
	if err != nil {
		return "", "", false
	}
	defer f.Close()
	name = fallbackName
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 4096), 64*1024)
	inFM := false
	lineNo := 0
	for sc.Scan() && lineNo < 40 {
		lineNo++
		line := strings.TrimSpace(sc.Text())
		if lineNo == 1 && line == "---" {
			inFM = true
			continue
		}
		if inFM {
			if line == "---" {
				break
			}
			if k, v, found := strings.Cut(line, ":"); found {
				k = strings.TrimSpace(k)
				v = strings.Trim(strings.TrimSpace(v), `"'`)
				if k == "name" && v != "" {
					name = v
				} else if k == "description" && v != "" && v != ">-" && v != "|" {
					desc = v
				}
			}
		}
	}
	return name, desc, true
}
