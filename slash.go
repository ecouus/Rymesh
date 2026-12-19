package console

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os/exec"
	"strings"
	"time"

	"rymesh/internal/agent"
	"rymesh/internal/store"
	"rymesh/internal/util"
)

// handleAgentCommands lists the commands the composer offers after "/".
func (s *Server) handleAgentCommands(w http.ResponseWriter, r *http.Request) {
	var out []agent.CommandInfo
	agentName := r.PathValue("name")
	switch agentName {
	case "codex":
		out = agent.CodexCommands
	case "claude":
		// The list the CLI itself reported in its last init message: built-ins,
		// skills and custom commands, as typing "/" in the CLI would show.
		var names []string
		_ = json.Unmarshal([]byte(s.store.GetMeta(agent.ClaudeCommandsMeta)), &names)
		if len(names) == 0 {
			for n := range agent.ClaudeCommandText {
				names = append(names, n)
			}
		}
		seen := map[string]bool{"new": true} // console-provided; added below
		for _, n := range names {
			if strings.HasPrefix(n, "_") || seen[n] {
				continue
			}
			seen[n] = true
			out = append(out, agent.CommandInfo{Name: n, Description: agent.ClaudeCommandText[n]})
		}
		out = append(out, agent.CommandInfo{Name: "new", Description: agent.ClaudeCommandText["new"]})
	case "hermes", "agy", "pi", "dsh":
		// What the ACP agent announced in its last session (available commands).
		var list []struct {
			Name        string `json:"name"`
			Description string `json:"description"`
		}
		metaKey := map[string]string{
			"hermes": agent.HermesCommandsMeta,
			"agy":    agent.AgyCommandsMeta,
			"pi":     agent.PiCommandsMeta,
			"dsh":    agent.DshCommandsMeta,
		}[agentName]
		_ = json.Unmarshal([]byte(s.store.GetMeta(metaKey)), &list)
		for _, c := range list {
			if c.Name != "" && c.Name != "steer" && c.Name != "queue" {
				out = append(out, agent.CommandInfo{Name: c.Name, Description: c.Description})
			}
		}
		out = append(out, agent.CommandInfo{Name: "new", Description: agent.ClaudeCommandText["new"]})
	default:
		writeErr(w, 404, "未知 Agent")
		return
	}
	writeJSON(w, 200, map[string]any{"commands": out})
}

// handleAgentModels feeds the composer's model picker.
func (s *Server) handleAgentModels(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	name := r.PathValue("name")
	if name != "claude" && name != "codex" && name != "hermes" && name != "agy" && name != "pi" && name != "dsh" {
		writeErr(w, 404, "未知 Agent")
		return
	}
	a, _ := s.agents.Get(name)
	var list []agent.ModelChoice
	var err error
	switch name {
	case "claude":
		list, err = agent.ClaudeModelList(r.Context(), a.Binary)
	case "codex":
		list, err = agent.CodexModelList(r.Context(), a.Binary)
	case "hermes":
		list, err = agent.HermesModelList(r.Context(), a.Binary)
	case "agy":
		list, err = agent.AgyModelList(r.Context(), a.Binary)
	case "pi":
		list, err = agent.PiModelList(r.Context(), a.Binary)
	case "dsh":
		list, err = agent.DshModelList(r.Context(), a.Binary)
	}
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"models": list})
}

// handleAgentDetails returns read-only default model, MCP servers, and Skills.
func (s *Server) handleAgentDetails(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	name := r.PathValue("name")
	info, ok := s.agents.Get(name)
	if !ok {
		writeErr(w, 404, "未知 Agent")
		return
	}
	writeJSON(w, 200, agent.InspectAgentDetails(r.Context(), "", info))
}

// handleLocalCommand answers the commands the console handles without
// starting the agent. handled is false when the message should run as usual.
func (s *Server) handleLocalCommand(w http.ResponseWriter, sess *store.Session, text string) (handled bool) {
	name, arg, ok := agent.SlashCommand(text)
	if !ok {
		return false
	}
	reply := func(msg string) {
		s.insertLocalExchange(sess, text, msg)
		writeJSON(w, 200, map[string]any{"ok": true, "local": true})
	}
	switch name {
	case "clear", "new":
		// The CLI starts a fresh conversation; so does the console. The old
		// one stays in the list, as it stays in the CLI's /resume.
		label := sess.Agent
		if a, ok := s.agents.Get(sess.Agent); ok && a.Label != "" {
			label = a.Label
		}
		next := &store.Session{Agent: sess.Agent, Cwd: sess.Cwd, Title: fmt.Sprintf("新会话 · %s", label), Source: "web"}
		if err := s.store.CreateSession(next); err != nil {
			writeErr(w, 500, err.Error())
			return true
		}
		settings := s.store.GetSessionSettings(sess.ID)
		_, _ = s.store.UpdateSessionSettings(next.ID, func(st *store.SessionSettings) { *st = settings })
		writeJSON(w, 200, map[string]any{"ok": true, "local": true, "session": next})
		return true
	case "rename":
		if arg == "" {
			reply("用法：/rename <名称>")
			return true
		}
		title := store.TruncateTitle(arg, 120)
		_ = s.store.UpdateSession(sess.ID, &title, nil)
		if sess.Agent == "claude" {
			return false // Claude renames its own session too
		}
		reply(fmt.Sprintf("对话已重命名为：%s", title))
		return true
	case "mcp":
		if sess.Agent == "claude" {
			return false
		}
		info, ok := s.agents.Get(sess.Agent)
		if !ok {
			return false
		}
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		details := agent.InspectAgentDetails(ctx, "", info)
		if len(details.MCP) == 0 {
			reply("未检测到 MCP 服务")
			return true
		}
		var lines []string
		for _, m := range details.MCP {
			if m.Detail != "" {
				lines = append(lines, fmt.Sprintf("- **%s**：%s", m.Name, m.Detail))
			} else {
				lines = append(lines, fmt.Sprintf("- **%s**", m.Name))
			}
		}
		reply(strings.Join(lines, "\n"))
		return true
	case "skills":
		info, ok := s.agents.Get(sess.Agent)
		if !ok {
			return false
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		details := agent.InspectAgentDetails(ctx, "", info)
		if len(details.Skills) == 0 {
			reply("未检测到已安装的 Skill")
			return true
		}
		var lines []string
		for _, sk := range details.Skills {
			if sk.Description != "" {
				lines = append(lines, fmt.Sprintf("- **%s**：%s", sk.Name, sk.Description))
			} else {
				lines = append(lines, fmt.Sprintf("- **%s**", sk.Name))
			}
		}
		reply(strings.Join(lines, "\n"))
		return true
	case "diff":
		cwd, err := s.config().AllowedCWD(sess.Cwd)
		if err != nil {
			reply(err.Error())
			return true
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, "git", "status", "-s")
		cmd.Dir = cwd
		stOut, err := cmd.CombinedOutput()
		if err != nil {
			reply("当前目录不是 Git 仓库或无法读取改动。")
			return true
		}
		diffCmd := exec.CommandContext(ctx, "git", "diff", "--stat")
		diffCmd.Dir = cwd
		diffOut, _ := diffCmd.CombinedOutput()
		combined := strings.TrimSpace(string(stOut))
		if d := strings.TrimSpace(string(diffOut)); d != "" {
			if combined != "" {
				combined += "\n\n" + d
			} else {
				combined = d
			}
		}
		if combined == "" {
			reply("当前工作区干净，没有未提交的改动。")
			return true
		}
		reply("```\n" + combined + "\n```")
		return true
	case "mode", "permissions", "plan":
		if sess.Agent == "codex" {
			reply("请在客户端中直接切换模式（可选：read-only、workspace-write、plan、danger-full-access）。")
			return true
		}
	}
	if sess.Agent == "codex" {
		for _, c := range agent.CodexCommands {
			if c.Name == name {
				return false // runs in the runner (internal/agent/codexrpc.go)
			}
		}
		var names []string
		for _, c := range agent.CodexCommands {
			names = append(names, "/"+c.Name)
		}
		reply(fmt.Sprintf("未知指令 /%s。可用：%s", name, strings.Join(names, " ")))
		return true
	}
	return false
}

// insertLocalExchange records a command and the console's answer in the
// transcript, as the CLI would print them.
func (s *Server) insertLocalExchange(sess *store.Session, text, answer string) {
	taskID := "local-" + util.RandomID(9)
	ts := util.NowRFC3339()
	u, _ := json.Marshal(map[string]any{"text": text})
	a, _ := json.Marshal(map[string]any{"text": answer, "console": true})
	_, _ = s.store.InsertEvent(&store.Event{SessionID: sess.ID, TaskID: taskID, TaskSeq: 1, TS: ts, Kind: "user", Payload: u})
	_, _ = s.store.InsertEvent(&store.Event{SessionID: sess.ID, TaskID: taskID, TaskSeq: 2, TS: ts, Kind: "assistant", Payload: a})
	_ = s.store.TouchSession(sess.ID)
}
