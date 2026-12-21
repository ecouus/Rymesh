package agent

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type AgentInfo struct {
	Name                string `json:"name"`
	Label               string `json:"label"`
	Binary              string `json:"binary,omitempty"`
	Version             string `json:"version,omitempty"`
	Available           bool   `json:"available"`
	Authenticated       bool   `json:"authenticated"`
	AuthDetail          string `json:"auth_detail"`
	SupportsResume      bool   `json:"supports_resume"`
	SupportsStream      bool   `json:"supports_stream"`
	SupportsPermissions bool   `json:"supports_permissions"`
	PermissionDetail    string `json:"permission_detail"`
	Model               string `json:"model,omitempty"`
	Error               string `json:"error,omitempty"`
}

type AgentSet struct {
	mu         sync.Mutex
	at         time.Time
	agents     []AgentInfo
	refreshing bool
	homeDir    string
}

func NewAgentSet() *AgentSet {
	h, _ := os.UserHomeDir()
	return &AgentSet{homeDir: h}
}

// FixedAgentSet reports the given agents without detecting anything (tests).
func FixedAgentSet(list ...AgentInfo) *AgentSet {
	return &AgentSet{at: time.Now(), agents: list}
}

// List returns the detected agents. Detection runs each CLI with --version
// (~160 ms of Node start-up), so once the cache is stale the old result is
// served and refreshed in the background; only the first call and an explicit
// force (after an update or restart) wait for it.
func (a *AgentSet) List(force bool) []AgentInfo {
	a.mu.Lock()
	if force || a.agents == nil {
		defer a.mu.Unlock()
		a.agents = a.detect()
		a.at = time.Now()
		return a.agents
	}
	if time.Since(a.at) >= 30*time.Second && !a.refreshing {
		a.refreshing = true
		go func() {
			fresh := a.detect()
			a.mu.Lock()
			a.agents, a.at, a.refreshing = fresh, time.Now(), false
			a.mu.Unlock()
		}()
	}
	out := a.agents
	a.mu.Unlock()
	return out
}

func (a *AgentSet) Get(name string) (AgentInfo, bool) {
	for _, x := range a.List(false) {
		if x.Name == name {
			return x, true
		}
	}
	return AgentInfo{}, false
}

func RunBrief(timeout time.Duration, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = nil
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

func isExecutableFile(path string) bool {
	if path == "" {
		return false
	}
	st, err := os.Stat(path)
	return err == nil && !st.IsDir() && st.Mode()&0o111 != 0
}

func (a *AgentSet) isCustomBinary(name string) bool {
	if envBin := strings.TrimSpace(os.Getenv("RYMESH_" + strings.ToUpper(name) + "_BIN")); isExecutableFile(envBin) {
		return true
	}
	if a.homeDir != "" {
		override := filepath.Join(a.homeDir, ".config", "rymesh", "agent-bins", name)
		if isExecutableFile(override) {
			return true
		}
	}
	return false
}

func (a *AgentSet) lookBinary(name string) (string, error) {
	// 1. Explicit per-agent environment override (e.g. RYMESH_CLAUDE_BIN).
	if envBin := strings.TrimSpace(os.Getenv("RYMESH_" + strings.ToUpper(name) + "_BIN")); isExecutableFile(envBin) {
		return envBin, nil
	}
	// 2. Per-user local wrapper override (~/.config/rymesh/agent-bins/<name>),
	//    works consistently across interactive shells, launchd, and systemd.
	if a.homeDir != "" {
		override := filepath.Join(a.homeDir, ".config", "rymesh", "agent-bins", name)
		if isExecutableFile(override) {
			return override, nil
		}
	}
	if p, err := exec.LookPath(name); err == nil {
		return p, nil
	}
	// Background services (systemd / launchd) often have a minimal PATH that
	// omits user-installed CLI directories. Probe common locations read-only.
	candidates := []string{
		filepath.Join(a.homeDir, ".local", "bin", name),
		filepath.Join(a.homeDir, ".npm-global", "bin", name),
		filepath.Join(a.homeDir, ".volta", "bin", name),
		filepath.Join(a.homeDir, ".cargo", "bin", name),
		filepath.Join(a.homeDir, ".hermes", "bin", name),
		filepath.Join(a.homeDir, ".bun", "bin", name),
		filepath.Join("/opt/homebrew/bin", name),
		filepath.Join("/usr/local/bin", name),
	}
	if nvm, err := filepath.Glob(filepath.Join(a.homeDir, ".nvm", "versions", "node", "*", "bin", name)); err == nil {
		candidates = append(candidates, nvm...)
	}
	for _, c := range candidates {
		if isExecutableFile(c) {
			return c, nil
		}
	}
	return "", exec.ErrNotFound
}

func (a *AgentSet) detectCodex() AgentInfo {
	info := AgentInfo{
		Name:                "codex",
		Label:               "Codex",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 app-server 控制协议在客户端审批命令、文件修改与回答提问，等待状态可跨断线与服务重启保留。",
	}
	bin, err := a.lookBinary("codex")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 codex）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(6*time.Second, bin, "--version"); err == nil {
		info.Version = FirstLine(out)
	} else {
		info.Available = false
		info.Error = "codex --version 失败"
	}
	auth := filepath.Join(a.homeDir, ".codex", "auth.json")
	if st, err := os.Stat(auth); err == nil && st.Size() > 0 {
		info.Authenticated = true
		info.AuthDetail = fmt.Sprintf("复用 %s 中的现有登录状态", shortenHome(auth, a.homeDir))
		if b, err := os.ReadFile(auth); err == nil {
			var m map[string]json.RawMessage
			_ = json.Unmarshal(b, &m)
			if _, ok := m["OPENAI_API_KEY"]; ok {
				info.AuthDetail = "复用 ~/.codex/auth.json（API key 或 OAuth）"
			}
		}
	}
	// Read model and custom provider/auth hints from config.toml; never expose the file.
	hasCustomAuthCfg := false
	if b, err := os.ReadFile(filepath.Join(a.homeDir, ".codex", "config.toml")); err == nil {
		sc := bufio.NewScanner(strings.NewReader(string(b)))
		for sc.Scan() {
			line := strings.TrimSpace(sc.Text())
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			if info.Model == "" && strings.HasPrefix(line, "model") && strings.Contains(line, "=") && !strings.HasPrefix(line, "model_") {
				info.Model = strings.Trim(strings.TrimSpace(strings.SplitN(line, "=", 2)[1]), `"'`)
			}
			if strings.HasPrefix(line, "http_headers") ||
				strings.HasPrefix(line, "model_provider") ||
				strings.HasPrefix(line, "bearer_token_env_var") ||
				strings.HasPrefix(line, "env_key") {
				hasCustomAuthCfg = true
			}
		}
	}
	if !info.Authenticated && strings.TrimSpace(os.Getenv("OPENAI_API_KEY")) != "" {
		info.Authenticated = true
		info.AuthDetail = "复用环境变量 OPENAI_API_KEY"
	}
	if !info.Authenticated && info.Available {
		if out, err := RunBrief(6*time.Second, bin, "login", "status"); err == nil {
			lo := strings.ToLower(out)
			if strings.Contains(lo, "logged") && !strings.Contains(lo, "not logged") {
				info.Authenticated = true
				info.AuthDetail = "codex login status: 已登录"
			}
		}
	}
	if !info.Authenticated && hasCustomAuthCfg {
		info.Authenticated = true
		info.AuthDetail = "复用 ~/.codex/config.toml 中的自定义模型/鉴权配置"
	}
	if !info.Authenticated {
		info.AuthDetail = "未检测到现有认证，请先在服务器上运行 codex login"
	}
	return info
}

func (a *AgentSet) detectClaude() AgentInfo {
	info := AgentInfo{
		Name:                "claude",
		Label:               "Claude Code",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 stdio 控制协议在客户端审批与回答提问，等待状态可跨断线与服务重启保留。",
	}
	bin, err := a.lookBinary("claude")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 claude）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(10*time.Second, bin, "--version"); err == nil {
		info.Version = FirstLine(out)
	} else {
		info.Available = false
		info.Error = "claude --version 失败"
	}
	settingsPath := filepath.Join(a.homeDir, ".claude", "settings.json")
	if b, err := os.ReadFile(settingsPath); err == nil {
		var m struct {
			Model string            `json:"model"`
			Env   map[string]string `json:"env"`
		}
		if json.Unmarshal(b, &m) == nil {
			info.Model = m.Model
			if m.Env["ANTHROPIC_AUTH_TOKEN"] != "" || m.Env["ANTHROPIC_API_KEY"] != "" || m.Env["ANTHROPIC_BASE_URL"] != "" {
				info.Authenticated = true
				info.AuthDetail = "复用 Claude Code 现有环境/登录配置（不读取、不向前端传输凭据）"
			}
		}
	}
	if !info.Authenticated {
		if st, err := os.Stat(filepath.Join(a.homeDir, ".claude", ".credentials.json")); err == nil && st.Size() > 0 {
			info.Authenticated = true
			info.AuthDetail = "复用 ~/.claude 中的现有登录状态"
		}
	}
	if !info.Authenticated {
		if out, err := RunBrief(10*time.Second, bin, "auth", "status"); err == nil &&
			(strings.Contains(strings.ToLower(out), "logged") || strings.Contains(out, "已登录")) {
			info.Authenticated = true
			info.AuthDetail = "claude auth status: 已登录"
		}
	}
	if !info.Authenticated {
		info.AuthDetail = "未检测到现有认证，请先在服务器上运行 claude 完成登录"
	}
	return info
}

func (a *AgentSet) detect() []AgentInfo {
	return []AgentInfo{
		a.detectCodex(),
		a.detectClaude(),
		a.detectHermes(),
		a.detectAgy(),
		a.detectPi(),
		a.detectDsh(),
	}
}

// detectHermes finds Hermes Agent (Nous Research), driven through its ACP
// server. Whether it is set up is told by its config file existing; the file
// is not read.
func (a *AgentSet) detectHermes() AgentInfo {
	info := AgentInfo{
		Name:                "hermes",
		Label:               "Hermes",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 ACP（hermes acp）在客户端审批文件编辑等操作。",
	}
	bin, err := a.lookBinary("hermes")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 hermes）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(10*time.Second, bin, "--version"); err == nil {
		info.Version = strings.TrimPrefix(FirstLine(out), "Hermes Agent ")
	} else {
		info.Available = false
		info.Error = "hermes --version 失败"
	}
	cfg := filepath.Join(a.homeDir, ".hermes", "config.yaml")
	if st, err := os.Stat(cfg); err == nil && st.Size() > 0 {
		info.Authenticated = true
		info.AuthDetail = fmt.Sprintf("复用 %s 中的现有模型配置", shortenHome(cfg, a.homeDir))
	} else {
		info.AuthDetail = "未检测到配置，请先在服务器上运行 hermes setup"
	}
	return info
}

// detectAgy finds Antigravity CLI (`agy`), driven through its ACP server
// (`agy acp --stdio`). Login state is checked only by whether its local app
// data directory exists; credentials are never read.
func (a *AgentSet) detectAgy() AgentInfo {
	info := AgentInfo{
		Name:                "agy",
		Label:               "Antigravity",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 ACP（agy acp）在客户端审批命令与文件编辑等操作。",
	}
	bin, err := a.lookBinary("agy")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 agy）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(10*time.Second, bin, "--version"); err == nil {
		info.Version = FirstLine(out)
	} else {
		info.Available = false
		info.Error = "agy --version 失败"
	}
	dataDir := filepath.Join(a.homeDir, ".gemini", "antigravity-cli")
	if st, err := os.Stat(dataDir); err == nil && st.IsDir() {
		info.Authenticated = true
		info.AuthDetail = fmt.Sprintf("复用 %s 中的现有登录状态", shortenHome(dataDir, a.homeDir))
	} else {
		info.AuthDetail = "未检测到现有登录，请先在服务器上运行 agy login"
	}
	return info
}

// detectPi finds Pi coding agent (`pi`).
func (a *AgentSet) detectPi() AgentInfo {
	info := AgentInfo{
		Name:                "pi",
		Label:               "Pi",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 ACP（pi acp）在客户端审批命令与文件编辑等操作。",
	}
	bin, err := a.lookBinary("pi")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 pi）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(10*time.Second, bin, "--version"); err == nil {
		info.Version = FirstLine(out)
	} else {
		info.Available = false
		info.Error = "pi --version 失败"
	}
	info.Authenticated = info.Available
	if info.Authenticated {
		info.AuthDetail = "复用本机 pi 现有配置"
	}
	return info
}

// detectDsh finds DeepSeek Harness (`dsh`), driven through `dsh --profile acp`.
func (a *AgentSet) detectDsh() AgentInfo {
	info := AgentInfo{
		Name:                "dsh",
		Label:               "DeepSeek Harness",
		SupportsResume:      true,
		SupportsStream:      true,
		SupportsPermissions: true,
		PermissionDetail:    "通过 ACP（dsh --profile acp）在客户端审批命令与文件编辑等操作。",
	}
	bin, err := a.lookBinary("dsh")
	if err != nil {
		info.Error = "未安装（PATH 中找不到 dsh）"
		return info
	}
	info.Binary = bin
	info.Available = true
	if out, err := RunBrief(10*time.Second, bin, "--version"); err == nil {
		info.Version = FirstLine(out)
	} else {
		info.Available = false
		info.Error = "dsh --version 失败"
	}
	info.Authenticated = info.Available
	if info.Authenticated {
		info.AuthDetail = "复用本机 dsh 现有配置"
	}
	return info
}

func FirstLine(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = s[:i]
	}
	return strings.TrimSpace(s)
}

func shortenHome(p, home string) string {
	if strings.HasPrefix(p, home+string(filepath.Separator)) {
		return "~/" + strings.TrimPrefix(p, home+string(filepath.Separator))
	}
	return p
}

var Agents *AgentSet
