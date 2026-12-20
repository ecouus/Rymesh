package console

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"

	"rymesh/internal/config"
	"rymesh/internal/sshconn"
	"rymesh/internal/update"
	"rymesh/internal/util"
)

// deviceView is a NodeConfig as the page sees it: never the token.
type deviceView struct {
	config.NodeConfig
	Token    string `json:"token,omitempty"`
	HasToken bool   `json:"has_token"`
	Trusted  bool   `json:"trusted"`
	Fprint   string `json:"fingerprint,omitempty"`
}

func viewDevice(n config.NodeConfig) deviceView {
	v := deviceView{NodeConfig: n, HasToken: n.Token != "", Trusted: n.HostKey != ""}
	v.NodeConfig.Token = ""
	if n.HostKey != "" {
		v.Fprint = fingerprintOf(n.HostKey)
	}
	return v
}

func (s *Server) handleListDevices(w http.ResponseWriter, r *http.Request) {
	out := []deviceView{}
	for _, n := range s.config().Nodes {
		out = append(out, viewDevice(n))
	}
	writeJSON(w, 200, map[string]any{"devices": out})
}

type deviceInput struct {
	Name      *string `json:"name"`
	Transport *string `json:"transport"`
	SSHHost   *string `json:"ssh_host"`
	SSHPort   *int    `json:"ssh_port"`
	SSHUser   *string `json:"ssh_user"`
	KeyPath   *string `json:"key_path"`
	KeyID     *string `json:"key_id"`
	UseAgent  *bool   `json:"use_agent"`
	// Password is write-only: stored sealed (store.SetDevicePassword) and
	// never sent back. PasswordAuth false stops using (and forgets) it.
	Password     *string `json:"password"`
	PasswordAuth *bool   `json:"password_auth"`
	RemotePort   *int    `json:"remote_port"`
	URL          *string `json:"url"`
	Token        *string `json:"token"`
}

// apply merges the input into n; changing where or how to connect forgets the
// pinned host key, which must then be confirmed again.
func (in deviceInput) apply(n *config.NodeConfig) error {
	set := func(dst *string, src *string) {
		if src != nil {
			*dst = strings.TrimSpace(*src)
		}
	}
	oldTarget := n.SSHAddr()
	set(&n.Name, in.Name)
	set(&n.Transport, in.Transport)
	set(&n.SSHHost, in.SSHHost)
	set(&n.SSHUser, in.SSHUser)
	set(&n.KeyPath, in.KeyPath)
	set(&n.KeyID, in.KeyID)
	set(&n.URL, in.URL)
	set(&n.Token, in.Token)
	if in.SSHPort != nil {
		n.SSHPort = *in.SSHPort
	}
	if in.UseAgent != nil {
		n.UseAgent = *in.UseAgent
	}
	if in.PasswordAuth != nil {
		n.PasswordAuth = *in.PasswordAuth
	}
	if in.Password != nil && *in.Password != "" {
		n.PasswordAuth = true
	}
	if in.RemotePort != nil {
		n.RemotePort = *in.RemotePort
	}
	if n.Name == "" {
		n.Name = n.SSHHost
	}
	switch n.Transport {
	case config.TransportSSH:
		if n.SSHHost == "" || n.SSHUser == "" {
			return errors.New("需要主机和用户名")
		}
		if n.KeyPath == "" && n.KeyID == "" && !n.UseAgent && !n.PasswordAuth {
			return errors.New("请选择密钥，或使用密码登录")
		}
		if n.SSHPort < 0 || n.SSHPort > 65535 || n.RemotePort < 0 || n.RemotePort > 65535 {
			return errors.New("端口无效")
		}
		if n.SSHAddr() != oldTarget {
			n.HostKey = ""
		}
	case "", "direct":
		n.Transport = ""
		n.PasswordAuth = false
		if n.URL == "" || n.Token == "" {
			return errors.New("直连设备需要地址和令牌")
		}
		if err := checkDirectURL(n.URL); err != nil {
			return err
		}
	default:
		return fmt.Errorf("未知的连接方式：%s", n.Transport)
	}
	return nil
}

// saveNodes publishes and persists a change to the device list.
func (s *Server) saveNodes(fn func(nodes []config.NodeConfig) ([]config.NodeConfig, error)) error {
	s.cfgWrite.Lock()
	defer s.cfgWrite.Unlock()
	next := s.config().Clone()
	nodes, err := fn(next.Nodes)
	if err != nil {
		return err
	}
	next.Nodes = nodes
	if err := s.store.SaveDevices(nodes); err != nil {
		return fmt.Errorf("保存设备失败：%w", err)
	}
	s.publishConfig(next)
	return nil
}

func (s *Server) device(id string) (config.NodeConfig, bool) { return s.config().FindNode(id) }

func (s *Server) updateDevice(id string, fn func(*config.NodeConfig)) (config.NodeConfig, error) {
	var out config.NodeConfig
	err := s.saveNodes(func(nodes []config.NodeConfig) ([]config.NodeConfig, error) {
		for i := range nodes {
			if nodes[i].ID == id {
				fn(&nodes[i])
				out = nodes[i]
				return nodes, nil
			}
		}
		return nil, errors.New("设备不存在")
	})
	return out, err
}

func (s *Server) handleCreateDevice(w http.ResponseWriter, r *http.Request) {
	var in deviceInput
	if err := decodeJSON(w, r, &in); err != nil {
		return
	}
	n := config.NodeConfig{ID: "d" + strings.ToLower(util.RandomID(7)), Transport: config.TransportSSH}
	if err := in.apply(&n); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if n.PasswordAuth && (in.Password == nil || *in.Password == "") {
		writeErr(w, 400, "请输入服务器登录密码")
		return
	}
	// The password first: a device that needs it must not exist without it.
	if err := s.storeDevicePassword(n, in.Password); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if err := s.saveNodes(func(nodes []config.NodeConfig) ([]config.NodeConfig, error) {
		return append(nodes, n), nil
	}); err != nil {
		_ = s.store.SetDevicePassword(n.ID, "")
		writeErr(w, 500, err.Error())
		return
	}
	writeJSON(w, 201, map[string]any{"device": viewDevice(n)})
}

func (s *Server) handlePatchDevice(w http.ResponseWriter, r *http.Request) {
	var in deviceInput
	if err := decodeJSON(w, r, &in); err != nil {
		return
	}
	id := r.PathValue("id")
	cur, ok := s.device(id)
	if !ok {
		writeErr(w, 404, "设备不存在")
		return
	}
	next := cur
	if err := in.apply(&next); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if next.PasswordAuth && !cur.PasswordAuth && (in.Password == nil || *in.Password == "") {
		writeErr(w, 400, "请输入服务器登录密码")
		return
	}
	if err := s.storeDevicePassword(next, in.Password); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	var applyErr error
	n, err := s.updateDevice(id, func(n *config.NodeConfig) { applyErr = in.apply(n) })
	if applyErr != nil {
		writeErr(w, 400, applyErr.Error())
		return
	}
	if err != nil {
		writeErr(w, 404, err.Error())
		return
	}
	if in.Password != nil && *in.Password != "" {
		s.ssh.Reconnect(n) // the old login used the old password
	} else {
		s.ssh.Retry(n) // new settings: do not wait out a failed attempt's backoff
	}
	writeJSON(w, 200, map[string]any{"device": viewDevice(n)})
}

// storeDevicePassword keeps the password given for a device, or forgets the
// stored one when the device no longer logs in with a password.
func (s *Server) storeDevicePassword(n config.NodeConfig, password *string) error {
	switch {
	case !n.PasswordAuth:
		return s.store.SetDevicePassword(n.ID, "")
	case password != nil && *password != "":
		return s.store.SetDevicePassword(n.ID, *password)
	}
	return nil
}

func (s *Server) handleDeleteDevice(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	err := s.saveNodes(func(nodes []config.NodeConfig) ([]config.NodeConfig, error) {
		kept := nodes[:0]
		for _, n := range nodes {
			if n.ID != id {
				kept = append(kept, n)
			}
		}
		if len(kept) == len(nodes) {
			return nil, errors.New("设备不存在")
		}
		return kept, nil
	})
	if err != nil {
		writeErr(w, 404, err.Error())
		return
	}
	_ = s.store.SetDevicePassword(id, "")
	writeJSON(w, 200, map[string]any{"ok": true})
}

func (s *Server) handleReorderDevices(w http.ResponseWriter, r *http.Request) {
	var in struct {
		IDs []string `json:"ids"`
	}
	if err := decodeJSON(w, r, &in); err != nil {
		return
	}
	if err := s.saveNodes(func(nodes []config.NodeConfig) ([]config.NodeConfig, error) {
		byID := make(map[string]config.NodeConfig, len(nodes))
		for _, n := range nodes {
			byID[n.ID] = n
		}
		reordered := make([]config.NodeConfig, 0, len(nodes))
		seen := make(map[string]bool, len(nodes))
		for _, id := range in.IDs {
			if n, ok := byID[id]; ok && !seen[id] {
				reordered = append(reordered, n)
				seen[id] = true
			}
		}
		for _, n := range nodes {
			if !seen[n.ID] {
				reordered = append(reordered, n)
			}
		}
		return reordered, nil
	}); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	out := []deviceView{}
	for _, n := range s.config().Nodes {
		out = append(out, viewDevice(n))
	}
	writeJSON(w, 200, map[string]any{"devices": out})
}

// handleDeviceTest walks the add-device flow one step at a time:
//
//	stage "hostkey" — first contact: show the fingerprint for confirmation
//	stage "auth"    — the server refused the key: offer to install it
//	stage "ready"   — connected; reports platform and any installed node
//	stage "error"   — with a message the page shows as is
func (s *Server) handleDeviceTest(w http.ResponseWriter, r *http.Request) {
	n, ok := s.device(r.PathValue("id"))
	if !ok {
		writeErr(w, 404, "设备不存在")
		return
	}
	if n.Transport != config.TransportSSH {
		v := probeNode(r.Context(), n, s.transportFor(n))
		writeJSON(w, 200, map[string]any{"stage": "ready", "node": v})
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	if n.HostKey == "" {
		p, err := sshconn.ProbeHostKey(ctx, n)
		if err != nil {
			writeJSON(w, 200, map[string]any{"stage": "error", "error": fmt.Sprintf("无法连接 %s：%v", n.SSHAddr(), err)})
			return
		}
		if !p.Known {
			writeJSON(w, 200, map[string]any{"stage": "hostkey", "hostkey": p})
			return
		}
		// Already in ~/.ssh/known_hosts: the user trusted it before.
		if n, err = s.updateDevice(n.ID, func(d *config.NodeConfig) { d.HostKey = p.Key }); err != nil {
			writeErr(w, 500, err.Error())
			return
		}
	}
	// No key and no stored password (e.g. imported without one): ask for the
	// password rather than failing on missing credentials.
	if n.KeyID == "" && n.KeyPath == "" && !n.UseAgent {
		if _, err := s.store.DevicePassword(n.ID); !n.PasswordAuth || err != nil {
			writeJSON(w, 200, map[string]any{"stage": "auth", "password_auth": true,
				"error": "还没有这台服务器的登录密码，请输入，或改用密钥"})
			return
		}
	}
	s.ssh.Retry(n) // an explicit test always tries again
	out, err := s.ssh.Run(ctx, n, `uname -s -m; B="$HOME/.rymesh/bin/rymesh"; [ -x "$B" ] && "$B" version`, nil)
	if err != nil && out == "" {
		if strings.Contains(err.Error(), "unable to authenticate") {
			res := map[string]any{"stage": "auth", "error": "服务器还不认识这把密钥", "password_auth": n.PasswordAuth}
			if n.PasswordAuth && n.KeyID == "" && n.KeyPath == "" && !n.UseAgent {
				res["error"] = "服务器拒绝了密码：密码不正确，或服务器不允许密码登录"
			} else if pub, err := s.publicKeyOf(n); err == nil {
				res["public"] = pub
			}
			writeJSON(w, 200, res)
			return
		}
		writeJSON(w, 200, map[string]any{"stage": "error", "error": sshErrorText(err)})
		return
	}
	lines := strings.Split(strings.TrimSpace(out), "\n")
	goos, goarch := parseUname(lines[0])
	installed := ""
	if len(lines) > 1 {
		installed = strings.TrimSpace(lines[len(lines)-1])
	}
	res := map[string]any{"stage": "ready", "platform": goos + "/" + goarch, "installed": installed,
		"device": viewDevice(n)}
	if installed != "" && n.Token != "" {
		res["node"] = probeNode(ctx, n, s.transportFor(n))
	}
	writeJSON(w, 200, res)
}

// handleDeviceTrust pins the host key the user confirmed. The key is fetched
// again and must still match, so a key swapped in between is not accepted.
func (s *Server) handleDeviceTrust(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Key string `json:"key"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		return
	}
	n, ok := s.device(r.PathValue("id"))
	if !ok {
		writeErr(w, 404, "设备不存在")
		return
	}
	p, err := sshconn.ProbeHostKey(r.Context(), n)
	if err != nil {
		writeErr(w, 502, fmt.Sprintf("无法连接：%v", err))
		return
	}
	if strings.TrimSpace(req.Key) != p.Key {
		writeErr(w, 409, "服务器的主机密钥已变化，请重新测试连接")
		return
	}
	n, err = s.updateDevice(n.ID, func(d *config.NodeConfig) { d.HostKey = p.Key })
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"device": viewDevice(n)})
}

// handleDeviceDeploy installs or upgrades the node, streaming progress as SSE.
func (s *Server) handleDeviceDeploy(w http.ResponseWriter, r *http.Request) {
	n, ok := s.device(r.PathValue("id"))
	if !ok {
		writeErr(w, 404, "设备不存在")
		return
	}
	fl, ok := w.(http.Flusher)
	if !ok {
		writeErr(w, 500, "streaming unsupported")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache, no-transform")
	w.WriteHeader(200)
	send := func(event string, v any) {
		b, _ := json.Marshal(v)
		fmt.Fprintf(w, "event: %s\ndata: %s\n\n", event, b)
		fl.Flush()
	}
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
	defer cancel()
	ctx = withDeployEvents(ctx, func(e update.Event) { send("progress", eventView(e)) })
	updated, err := s.deployNode(ctx, n, func(msg string) { send("progress", map[string]any{"text": msg}) })
	if err != nil {
		send("failed", map[string]any{"error": err.Error()})
		return
	}
	// Refresh the remembered status now, so the fast device list the app
	// reloads next already shows the new version.
	pctx, pcancel := context.WithTimeout(context.Background(), 15*time.Second)
	s.probe(pctx, updated)
	pcancel()
	send("done", map[string]any{"device": viewDevice(updated)})
}

// deployNode uploads the node binary for the device's platform and runs
// `node setup` there. An existing install keeps its token, so every client
// that manages the server (a Mac and a phone) can share it.
func (s *Server) deployNode(ctx context.Context, n config.NodeConfig, emit func(string)) (config.NodeConfig, error) {
	if n.Transport != config.TransportSSH {
		return n, errors.New("只有 SSH 设备可以自动部署")
	}
	if n.HostKey == "" {
		return n, errors.New("请先测试连接并确认主机指纹")
	}
	emit(fmt.Sprintf("连接 %s@%s", n.SSHUser, n.SSHAddr()))
	out, err := s.ssh.Run(ctx, n, "uname -s -m", nil)
	if err != nil {
		return n, errors.New(sshErrorText(err))
	}
	goos, goarch := parseUname(out)
	if goos == "darwin" {
		if n, ok, err := s.adoptClient(ctx, n, emit); ok {
			return n, err
		}
	}
	// An install that exists is upgraded in place (the node downloads the new
	// version itself, or the hub pushes it); only a bare server gets the
	// program uploaded and `node setup` run.
	kind := ""
	if out, _ := s.ssh.Run(ctx, n, `if [ -f /etc/rymesh/config.json ]; then echo system; elif [ -f "$HOME/.rymesh/config.json" ]; then echo user; fi`, nil); strings.TrimSpace(out) != "" {
		kind = strings.TrimSpace(out)
	}
	if kind != "" {
		if _, err := s.upgradeInstalled(ctx, n, goos, goarch, emit); err != nil {
			return n, err
		}
		return s.pairInstalled(ctx, n, kind, emit)
	}
	bin, gz, src, err := s.nodeProgramToPush(ctx, goos, goarch, emit)
	if err != nil {
		return n, err
	}
	if err := s.uploadProgram(ctx, n, bin, gz, src, goos, goarch, "rymesh", emit); err != nil {
		return n, err
	}
	token := ""
	if out, err := s.ssh.Run(ctx, n, `C="$HOME/.rymesh/config.json"; [ -f "$C" ] && "$HOME/.rymesh/bin/rymesh" node token --config "$C" 2>/dev/null`, nil); err == nil {
		token = strings.TrimSpace(out)
	}
	if token != "" {
		emit("检测到已安装的节点，沿用它的令牌并升级")
	} else if token, err = newNodeToken(); err != nil {
		return n, err
	}
	port := n.RemotePort
	if port == 0 {
		port = config.DefaultPort
	}
	emit("安装并启动节点服务")
	cmd := fmt.Sprintf(`"$HOME/.rymesh/bin/rymesh" node setup --token %s --port %d --name %s`,
		shellQuote(token), port, shellQuote(n.Name))
	out, err = s.ssh.Run(ctx, n, loginShell(cmd), nil)
	if err != nil {
		return n, fmt.Errorf("节点安装失败：%s", strings.TrimSpace(out))
	}
	var res setupResult
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.HasPrefix(strings.TrimSpace(line), "{") {
			_ = json.Unmarshal([]byte(line), &res)
		}
	}
	if !res.OK {
		return n, fmt.Errorf("节点安装失败：%s", strings.TrimSpace(out))
	}
	emit(fmt.Sprintf("节点已运行（%s，端口 %d）", res.Service, res.Port))
	if res.Warning != "" {
		emit(fmt.Sprintf("注意：%s", res.Warning))
	}
	n, err = s.updateDevice(n.ID, func(d *config.NodeConfig) { d.Token, d.RemotePort = token, res.Port })
	if err != nil {
		return n, err
	}
	emit("验证连接")
	for i := 0; i < 10; i++ {
		if v := probeNode(ctx, n, s.transportFor(n)); v.Online {
			emit(fmt.Sprintf("完成：节点版本 %s", v.Version))
			return n, nil
		}
		time.Sleep(time.Second)
	}
	return n, errors.New("节点已安装，但通过 SSH 隧道访问失败")
}

// adoptClient joins the console a Mac already runs for its own user (the Mac
// app, or `rymesh client`) instead of installing a second node next to it,
// which would fight it for ~/.rymesh and the port. Nothing is uploaded or
// installed: that console's own program hands out a node token, which the
// running console picks up without a restart (nodes.go reloadNodeToken).
// ok is false when the machine has no such console.
func (s *Server) adoptClient(ctx context.Context, n config.NodeConfig, emit func(string)) (config.NodeConfig, bool, error) {
	const find = `C="$HOME/.rymesh/config.json"
B=$(cat "$HOME/.rymesh/` + clientBinFile + `" 2>/dev/null)
[ -x "$B" ] || B=/Applications/Rymesh.app/Contents/Resources/rymesh
[ -f "$C" ] && [ -x "$B" ] || exit 0
"$B" node token --config "$C" 2>/dev/null || exit 1
sed -n 's/.*"port": *\([0-9]*\).*/\1/p' "$C" | head -1`
	out, err := s.ssh.Run(ctx, n, find, nil)
	f := strings.Fields(out)
	if err == nil && len(f) == 0 {
		return n, false, nil
	}
	if err != nil || len(f) != 2 {
		return n, true, fmt.Errorf("读取 Mac 上 Rymesh 的节点令牌失败：%s", strings.TrimSpace(out))
	}
	port, _ := strconv.Atoi(f[1])
	if port == 0 {
		port = config.DefaultPort
	}
	emit("检测到 Mac 上的 Rymesh，直接接入它（不安装任何程序）")
	n, err = s.updateDevice(n.ID, func(d *config.NodeConfig) { d.Token, d.RemotePort = f[0], port })
	if err != nil {
		return n, true, err
	}
	emit("验证连接")
	for i := 0; i < 5; i++ {
		v := probeNode(ctx, n, s.transportFor(n))
		if !v.Online {
			time.Sleep(time.Second)
			continue
		}
		target := s.upgradeTarget(ctx)
		if compareVersions(v.Version, target) >= 0 {
			emit(fmt.Sprintf("完成：Mac 上的 Rymesh 版本 %s", v.Version))
			return n, true, nil
		}
		emit(fmt.Sprintf("Mac 上的 Rymesh 是 %s，可升级到 %s", v.Version, target))
		un, _ := s.ssh.Run(ctx, n, "uname -s -m", nil)
		goos, goarch := parseUname(un)
		managed, err := s.upgradeInstalled(ctx, n, goos, goarch, emit)
		if err != nil {
			return n, true, err
		}
		if managed {
			return n, true, nil
		}
		emit("验证连接")
		for j := 0; j < 20; j++ {
			if v := probeNode(ctx, n, s.transportFor(n)); v.Online {
				emit(fmt.Sprintf("完成：Mac 上的 Rymesh 版本 %s", v.Version))
				return n, true, nil
			}
			time.Sleep(time.Second)
		}
		return n, true, errors.New("Mac 已升级，但通过 SSH 隧道访问失败")
	}
	return n, true, errors.New("已取得令牌，但连不上 Mac 上的 Rymesh：请确认 Mac 上的 Rymesh 应用正在运行")
}

// pairInstalled takes the token and port of an install that is already on the
// server (user-level, or `rymesh install` under /etc/rymesh), keeping its
// config. If the node does not answer after the upgrade (it was stopped), it
// is started again with `node setup`.
func (s *Server) pairInstalled(ctx context.Context, n config.NodeConfig, kind string, emit func(string)) (config.NodeConfig, error) {
	cfg := `"$HOME/.rymesh/config.json"`
	if kind == "system" {
		cfg = "/etc/rymesh/config.json"
		emit(fmt.Sprintf("检测到服务器上的系统级安装（%s），沿用它的配置", cfg))
	} else {
		emit("检测到已安装的节点，沿用它的令牌")
	}
	out, err := s.ssh.Run(ctx, n, findNodeBin+`[ -n "$B" ] || B="$HOME/.rymesh/bin/rymesh"; "$B" node token --config `+cfg+` 2>/dev/null`, nil)
	token := strings.TrimSpace(out)
	if err != nil || token == "" {
		return n, fmt.Errorf("读取节点令牌失败（需要能写 %s）：%s", cfg, strings.TrimSpace(out))
	}
	out, _ = s.ssh.Run(ctx, n, `sed -n 's/.*"port": *\([0-9]*\).*/\1/p' `+cfg+` | head -1`, nil)
	port, _ := strconv.Atoi(strings.TrimSpace(out))
	if port == 0 {
		port = config.DefaultPort
	}
	n, err = s.updateDevice(n.ID, func(d *config.NodeConfig) { d.Token, d.RemotePort = token, port })
	if err != nil {
		return n, err
	}
	emit("验证连接")
	for round := 0; round < 2; round++ {
		for i := 0; i < 8; i++ {
			if v := probeNode(ctx, n, s.transportFor(n)); v.Online {
				emit(fmt.Sprintf("完成：节点版本 %s", v.Version))
				return n, nil
			}
			time.Sleep(time.Second)
		}
		if round == 0 && kind == "user" {
			emit("节点没有响应，重新启动节点服务")
			cmd := fmt.Sprintf(`"$HOME/.rymesh/bin/rymesh" node setup --token %s --port %d --name %s`,
				shellQuote(token), port, shellQuote(n.Name))
			if out, err := s.ssh.Run(ctx, n, loginShell(cmd), nil); err != nil {
				return n, fmt.Errorf("节点启动失败：%s", strings.TrimSpace(out))
			}
		}
	}
	return n, errors.New("节点已升级，但通过 SSH 隧道访问失败")
}

func newNodeToken() (string, error) {
	b, err := util.RandomBytes(32)
	if err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// nodeBinary finds the node program for a platform: this binary when the
// platform matches, else a `make dist` build next to it or in the data dir.
func nodeBinary(goos, goarch, dataDir string) (bin []byte, gz bool, src string, err error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, false, "", err
	}
	exe, _ = filepath.EvalSymlinks(exe)
	if goos == runtime.GOOS && goarch == runtime.GOARCH {
		b, err := os.ReadFile(exe)
		return b, false, "本程序", err
	}
	name := "rymesh_" + goos + "_" + goarch
	wd, _ := os.Getwd()
	for _, dir := range []string{filepath.Join(filepath.Dir(exe), "dist"), filepath.Join(filepath.Dir(exe), "..", "dist"),
		filepath.Join(wd, "dist"), filepath.Join(dataDir, "dist")} {
		// The apps ship the programs gzipped (make dist writes both).
		if b, err := os.ReadFile(filepath.Join(dir, name+".gz")); err == nil {
			return b, true, filepath.Join(dir, name+".gz"), nil
		}
		if b, err := os.ReadFile(filepath.Join(dir, name)); err == nil {
			return b, false, filepath.Join(dir, name), nil
		}
	}
	return nil, false, "", fmt.Errorf("没有 %s/%s 平台的程序：请在源码目录运行 make dist，或把 %s 放到 %s",
		goos, goarch, name, filepath.Join(dataDir, "dist"))
}

func gunzip(b []byte) ([]byte, error) {
	zr, err := gzip.NewReader(bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	return io.ReadAll(zr)
}

func parseUname(s string) (goos, goarch string) {
	f := strings.Fields(strings.TrimSpace(s))
	if len(f) < 2 {
		return "unknown", "unknown"
	}
	goos = strings.ToLower(f[0])
	switch f[1] {
	case "x86_64", "amd64":
		goarch = "amd64"
	case "aarch64", "arm64":
		goarch = "arm64"
	default:
		goarch = f[1]
	}
	return goos, goarch
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// loginShell runs cmd in the user's login shell, so PATH includes where they
// installed codex and claude (nvm, ~/.local/bin, Homebrew...).
func loginShell(cmd string) string {
	return `exec "${SHELL:-/bin/sh}" -lc ` + shellQuote(cmd)
}

func sshErrorText(err error) string {
	var mm *sshconn.HostKeyMismatchError
	switch {
	case errors.As(err, &mm):
		return mm.Error()
	case errors.Is(err, sshconn.ErrHostKeyUnknown):
		return "尚未确认主机指纹"
	case strings.Contains(err.Error(), "unable to authenticate"):
		return "SSH 认证失败：服务器不接受这个密钥（请把公钥加入服务器的 ~/.ssh/authorized_keys）"
	}
	return err.Error()
}

func fingerprintOf(authorizedKey string) string {
	k, _, _, _, err := ssh.ParseAuthorizedKey([]byte(authorizedKey))
	if err != nil {
		return ""
	}
	return ssh.FingerprintSHA256(k)
}

// ---------------------------------------------------------------------------
// ~/.ssh/config import and keys
// ---------------------------------------------------------------------------

type sshHost struct {
	Alias        string `json:"alias"`
	HostName     string `json:"host"`
	User         string `json:"user"`
	Port         int    `json:"port"`
	IdentityFile string `json:"key_path"`
}

// handleSSHHosts lists concrete hosts from ~/.ssh/config for one-tap import.
func (s *Server) handleSSHHosts(w http.ResponseWriter, r *http.Request) {
	f, err := os.Open(util.ExpandHome("~/.ssh/config"))
	if err != nil {
		writeJSON(w, 200, map[string]any{"hosts": []sshHost{}})
		return
	}
	defer f.Close()
	var hosts []sshHost
	var cur []int // indices into hosts: a Host line can name several aliases
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, val, _ := strings.Cut(strings.Join(strings.Fields(strings.ReplaceAll(line, "=", " ")), " "), " ")
		switch strings.ToLower(key) {
		case "host":
			cur = nil
			for _, a := range strings.Fields(val) {
				if strings.ContainsAny(a, "*?!") {
					continue
				}
				hosts = append(hosts, sshHost{Alias: a, HostName: a, Port: 22})
				cur = append(cur, len(hosts)-1)
			}
		case "match":
			cur = nil
		case "hostname", "user", "port", "identityfile":
			for _, i := range cur {
				h := &hosts[i]
				switch strings.ToLower(key) {
				case "hostname":
					h.HostName = val
				case "user":
					h.User = val
				case "port":
					h.Port, _ = strconv.Atoi(val)
				case "identityfile":
					if h.IdentityFile == "" {
						h.IdentityFile = val
					}
				}
			}
		}
	}
	if hosts == nil {
		hosts = []sshHost{}
	}
	writeJSON(w, 200, map[string]any{"hosts": hosts})
}
