package console

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"rymesh/internal/config"
	"rymesh/internal/update"
	"rymesh/internal/util"
)

// Exit codes of `rymesh update`, which the hub reads over SSH.
const (
	updateExitFailed     = 1 // nothing was changed
	updateExitNoDownload = 3 // no route worked, or the files did not verify: the hub can push instead
	updateExitRolledBack = 4 // the new program did not come up; the old one was put back
	updateExitManaged    = 6 // run by an app bundle: not ours to replace
)

const (
	maxAssetBytes  = 96 << 20  // a gzipped node program is about 6 MB
	maxBinaryBytes = 256 << 20 // ...and 14 MB unpacked
	maxAPKBytes    = 512 << 20
)

// newUpdateClient makes the release downloader. RYMESH_UPDATE_BASE and
// RYMESH_UPDATE_ROUTES ("name=prefix;name=prefix", empty prefix = direct)
// point it somewhere else for tests; the signature check stays on.
// releasePublicKey replaces the compiled-in release key; tests only.
var releasePublicKey ed25519.PublicKey

func newUpdateClient(cachePath string, progress func(update.Event)) *update.Client {
	cfg := update.Config{CachePath: cachePath, Progress: progress, GitHubBase: os.Getenv("RYMESH_UPDATE_BASE"), PubKey: releasePublicKey}
	if m := os.Getenv("RYMESH_UPDATE_MIRRORS"); m != "" {
		cfg.Routes = update.MirrorRoutes(strings.Split(m, ","))
	}
	if r := os.Getenv("RYMESH_UPDATE_ROUTES"); r != "" {
		cfg.Routes = nil
		for _, kv := range strings.Split(r, ";") {
			if name, prefix, ok := strings.Cut(kv, "="); ok && name != "" {
				cfg.Routes = append(cfg.Routes, update.Route{Name: name, Prefix: prefix})
			}
		}
	}
	return update.New(cfg)
}

// installPlan says where this machine's node program lives and how it runs.
type installPlan struct {
	Mode string // system, root-node, user-systemd, launchd, detached
	Bin  string // the program to replace
	Cfg  string // config file of the console it runs
	Base string // directory holding pid files and logs
	Unit string // systemd unit name (system, root-node)
}

func unitExec(unitFile string) string {
	b, err := os.ReadFile(unitFile)
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(b), "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimSpace(line), "ExecStart="); ok {
			rest = strings.TrimLeft(rest, "@-+!")
			if f := strings.Fields(rest); len(f) > 0 {
				return f[0]
			}
		}
	}
	return ""
}

// detectInstall works out how the console on this machine was installed.
func detectInstall() (installPlan, error) {
	base, err := agentHome()
	if err != nil {
		return installPlan{}, err
	}
	home, _ := os.UserHomeDir()
	own := filepath.Join(base, "bin", "rymesh")
	userCfg := filepath.Join(base, "config.json")
	p := installPlan{Cfg: userCfg, Base: base, Bin: own}
	if runtime.GOOS == "linux" {
		sys := "/etc/systemd/system/" + nodeServiceName + ".service"
		if util.FileExists("/etc/rymesh/config.json") && util.FileExists("/etc/systemd/system/rymesh.service") {
			p.Mode, p.Unit, p.Cfg, p.Base = "system", "rymesh", "/etc/rymesh/config.json", "/etc/rymesh"
			if b := unitExec("/etc/systemd/system/rymesh.service"); b != "" {
				p.Bin = b
			}
			return p, nil
		}
		if util.FileExists(sys) {
			p.Mode, p.Unit = "root-node", nodeServiceName
			if b := unitExec(sys); b != "" {
				p.Bin = b
			}
			return p, nil
		}
		if u := filepath.Join(home, ".config", "systemd", "user", nodeServiceName+".service"); util.FileExists(u) {
			p.Mode = "user-systemd"
			if b := unitExec(u); b != "" {
				p.Bin = b
			}
			return p, nil
		}
	}
	if runtime.GOOS == "darwin" && util.FileExists(filepath.Join(home, "Library", "LaunchAgents", launchdLabel+".plist")) {
		p.Mode = "launchd"
		return p, nil
	}
	if !util.FileExists(userCfg) {
		return p, errors.New("这台机器上没有 Rymesh 控制台或节点（找不到配置）")
	}
	p.Mode = "detached"
	if recorded, _ := os.ReadFile(filepath.Join(base, clientBinFile)); strings.Contains(string(recorded), ".app/Contents/") {
		return p, errManagedByApp
	}
	return p, nil
}

var errManagedByApp = errors.New("这台 Mac 的 Rymesh 由应用包管理，请更新应用本身")

type updateReporter struct {
	json bool
	last string
}

func (r *updateReporter) event(e update.Event) {
	if r.json {
		b, _ := json.Marshal(e)
		fmt.Println(string(b))
		return
	}
	switch e.Stage {
	case "probe":
		fmt.Println(T("正在测速，挑选最快的下载线路…"))
	case "route":
		fmt.Println(T("使用线路：%s", e.Route))
	case "manifest":
		if e.Text == "ok" {
			fmt.Println(T("最新版本：%s（签名已验证）", e.Version))
		}
	case "download":
		if e.Total > 0 && e.Done == e.Total {
			fmt.Println(T("下载完成：%s MB（线路 %s）", fmt.Sprintf("%.1f", float64(e.Done)/(1<<20)), e.Route))
		}
	case "retry":
		fmt.Println(T("线路 %s 失败（%s），换下一条", e.Route, e.Text))
	case "verify":
		fmt.Println(T("校验通过"))
	}
}

// say reports a step of our own. In JSON mode the text stays the Chinese
// message id, which the app translates.
func (r *updateReporter) say(stage, format string, args ...any) {
	if r.json {
		b, _ := json.Marshal(update.Event{Stage: stage, Text: fmt.Sprintf(format, args...)})
		fmt.Println(string(b))
		return
	}
	fmt.Println(T(format, args...))
}

func (r *updateReporter) fail(format string, args ...any) {
	if r.json {
		b, _ := json.Marshal(update.Event{Stage: "failed", Text: fmt.Sprintf(format, args...)})
		fmt.Println(string(b))
		return
	}
	fmt.Fprintln(os.Stderr, Tr(T(format, args...)))
}

func updateMain(args []string) int {
	fset := flag.NewFlagSet("update", flag.ContinueOnError)
	version := fset.String("version", "", "install this exact version instead of the latest")
	jsonProgress := fset.Bool("json-progress", false, "print progress as JSON lines")
	force := fset.Bool("force", false, "reinstall even if already up to date")
	check := fset.Bool("check", false, "only report the latest version")
	fromSelf := fset.Bool("from-self", false, "install this very program as the node program (the hub uploaded it)")
	if err := fset.Parse(args); err != nil {
		return 2
	}
	rep := &updateReporter{json: *jsonProgress}
	plan, err := detectInstall()
	if err != nil {
		rep.fail("%s", err.Error())
		if errors.Is(err, errManagedByApp) {
			return updateExitManaged
		}
		return updateExitFailed
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	if *fromSelf {
		// The hub pushed this program over SSH after the download route failed;
		// it is trusted because the hub's own SSH login put it there.
		exe, err := os.Executable()
		if err == nil {
			exe, err = filepath.EvalSymlinks(exe)
		}
		if err != nil || exe == plan.Bin {
			rep.fail("无法安装：程序已经在目标位置")
			return updateExitFailed
		}
		if err := swapAndRestart(ctx, plan, exe, util.Version, rep); err != nil {
			var re *rolledBackError
			rep.fail("%s", err.Error())
			if errors.As(err, &re) {
				return updateExitRolledBack
			}
			return updateExitFailed
		}
		rep.say("done", "已升级到 %s", util.Version)
		return 0
	}
	cl := newUpdateClient(filepath.Join(plan.Base, "update-route.json"), rep.event)
	rel, err := cl.Latest(ctx, *version)
	if err != nil {
		rep.fail("无法获取新版本信息：%s", err.Error())
		return updateExitNoDownload
	}
	if *check {
		b, _ := json.Marshal(map[string]string{"current": util.Version, "latest": rel.Version})
		fmt.Println(string(b))
		return 0
	}
	cmp := compareVersions(rel.Version, util.Version)
	// This program on disk may already be current while the service still runs
	// an older build (rebuilt but never restarted): then install and restart.
	running := runningVersion(plan)
	stale := running != "" && running != rel.Version
	switch {
	case cmp == 0 && !*force && *version == "" && !stale:
		rep.say("done", "已经是最新版本（%s）", util.Version)
		return 0
	case cmp < 0 && *version == "":
		rep.say("done", "发布的版本（%s）比当前（%s）旧，不降级", rel.Version, util.Version)
		return 0
	}
	asset := update.AssetName(runtime.GOOS, runtime.GOARCH)
	if _, ok := rel.Sums[asset]; !ok {
		rep.fail("这个版本没有 %s 平台的程序", runtime.GOOS+"/"+runtime.GOARCH)
		return updateExitNoDownload
	}
	if err := applyUpdate(ctx, plan, cl, rel, asset, rep); err != nil {
		var re *rolledBackError
		if errors.As(err, &re) {
			rep.fail("%s", err.Error())
			return updateExitRolledBack
		}
		var de *downloadError
		if errors.As(err, &de) {
			rep.fail("下载失败：%s", err.Error())
			return updateExitNoDownload
		}
		rep.fail("%s", err.Error())
		return updateExitFailed
	}
	rep.say("done", "已升级到 %s", rel.Version)
	return 0
}

type rolledBackError struct{ msg string }

func (e *rolledBackError) Error() string { return e.msg }

type downloadError struct{ err error }

func (e *downloadError) Error() string { return e.err.Error() }

func compareVersions(a, b string) int {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < 3; i++ {
		var x, y int
		if i < len(pa) {
			x, _ = strconv.Atoi(pa[i])
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(pb[i])
		}
		if x != y {
			if x < y {
				return -1
			}
			return 1
		}
	}
	return 0
}

// applyUpdate downloads the release program, swaps it in keeping exactly one
// <bin>.prev, restarts the console and checks it answers with the new
// version; if not, the old program is put back.
func applyUpdate(ctx context.Context, plan installPlan, cl *update.Client, rel *update.Release, asset string, rep *updateReporter) error {
	binDir := filepath.Dir(plan.Bin)
	if err := os.MkdirAll(binDir, 0o755); err != nil {
		return fmt.Errorf("无法写入 %s：%v", binDir, err)
	}
	tmp, err := os.MkdirTemp(binDir, ".rymesh-update-")
	if err != nil {
		return fmt.Errorf("无法写入 %s：%v（可能需要 root）", binDir, err)
	}
	defer os.RemoveAll(tmp)
	gz := filepath.Join(tmp, asset)
	if _, err := cl.Fetch(ctx, rel, asset, gz, maxAssetBytes); err != nil {
		return &downloadError{err}
	}
	newBin := plan.Bin + ".new"
	if err := update.Gunzip(gz, newBin, maxBinaryBytes); err != nil {
		return &downloadError{fmt.Errorf("解压失败：%v", err)}
	}
	defer os.Remove(newBin)
	return swapAndRestart(ctx, plan, newBin, rel.Version, rep)
}

// swapAndRestart installs the staged program newBin (verified to be
// `version`), restarts the console on it and rolls back if it does not come up.
func swapAndRestart(ctx context.Context, plan installPlan, newBin, version string, rep *updateReporter) error {
	if err := os.MkdirAll(filepath.Dir(plan.Bin), 0o755); err != nil {
		return fmt.Errorf("无法写入 %s：%v", filepath.Dir(plan.Bin), err)
	}
	if err := os.Chmod(newBin, 0o755); err != nil {
		return err
	}
	vctx, vcancel := context.WithTimeout(ctx, 15*time.Second)
	out, err := exec.CommandContext(vctx, newBin, "version").Output()
	vcancel()
	if err != nil || strings.TrimSpace(string(out)) != "rymesh "+version {
		return fmt.Errorf("新程序无法运行或版本不符（%s %v）", strings.TrimSpace(string(out)), err)
	}

	rep.say("install", "安装新程序")
	hadOld := util.FileExists(plan.Bin)
	prev := plan.Bin + ".prev"
	if hadOld {
		// rename replaces an older .prev: there is never more than one.
		if err := os.Rename(plan.Bin, prev); err != nil {
			return fmt.Errorf("无法保留旧程序：%v", err)
		}
	}
	if err := moveFile(newBin, plan.Bin); err != nil {
		if hadOld {
			_ = os.Rename(prev, plan.Bin)
		}
		return fmt.Errorf("无法安装新程序：%v", err)
	}
	oldClient, _ := os.ReadFile(filepath.Join(plan.Base, clientBinFile))
	rep.say("restart", "重启节点服务（运行中的任务不受影响）")
	cfg, _ := config.LoadConfig(plan.Cfg)
	port := config.DefaultPort
	if cfg != nil {
		port = cfg.Port
	}
	restartErr := restartInstall(plan, port, plan.Bin)
	healthy := restartErr == nil && waitHealthyVersion(port, version, 45*time.Second)
	if healthy {
		if plan.Mode == "detached" || plan.Mode == "launchd" {
			// A Mac console started from a build in a source tree now runs the
			// installed copy; `rymesh client` and pairing follow it.
			if runtime.GOOS == "darwin" {
				_ = os.WriteFile(filepath.Join(plan.Base, clientBinFile), []byte(plan.Bin+"\n"), 0o600)
			}
		}
		return nil
	}
	rep.say("rollback", "新版本没有正常启动，正在恢复旧版本")
	if hadOld {
		_ = os.Rename(prev, plan.Bin)
		_ = restartInstall(plan, port, plan.Bin)
	} else {
		_ = os.Remove(plan.Bin)
		if len(oldClient) > 0 {
			_ = os.WriteFile(filepath.Join(plan.Base, clientBinFile), oldClient, 0o600)
			if old := strings.TrimSpace(string(oldClient)); util.FileExists(old) {
				_ = restartInstall(plan, port, old)
			}
		}
	}
	waitHealthyVersion(port, "", 30*time.Second)
	why := "没有在 45 秒内响应"
	if restartErr != nil {
		why = restartErr.Error()
	}
	return &rolledBackError{fmt.Sprintf("新版本启动失败（%s），已恢复旧版本", why)}
}

// restartInstall (re)starts the console with exe in the way it was installed.
func restartInstall(plan installPlan, port int, exe string) error {
	switch plan.Mode {
	case "system", "root-node":
		if err := systemctl(false, "restart", plan.Unit); err != nil {
			return err
		}
	case "user-systemd", "launchd":
		svc, warn := startNodeService(exe, plan.Cfg, plan.Base)
		if svc == "none" || svc == "nohup" {
			return fmt.Errorf("服务管理器不可用：%s", warn)
		}
	default:
		stopLocalConsole(plan.Base, port)
		return startDetached(exe, plan.Cfg, plan.Base)
	}
	return nil
}

// runningVersion is the version the installed console reports on its port,
// or "" when nothing answers.
func runningVersion(plan installPlan) string {
	port := config.DefaultPort
	if cfg, _ := config.LoadConfig(plan.Cfg); cfg != nil && cfg.Port != 0 {
		port = cfg.Port
	}
	c := &http.Client{Timeout: 2 * time.Second, Transport: nodeTransport}
	resp, err := c.Get(fmt.Sprintf("http://127.0.0.1:%d/api/health", port))
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	var h struct {
		Version string `json:"version"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(resp.Body).Decode(&h) != nil {
		return ""
	}
	return h.Version
}

// waitHealthyVersion waits for the console on port to answer; with a
// version, only that version counts.
func waitHealthyVersion(port int, version string, timeout time.Duration) bool {
	c := &http.Client{Timeout: 2 * time.Second, Transport: nodeTransport}
	for deadline := time.Now().Add(timeout); time.Now().Before(deadline); time.Sleep(500 * time.Millisecond) {
		resp, err := c.Get(fmt.Sprintf("http://127.0.0.1:%d/api/health", port))
		if err != nil {
			continue
		}
		var h struct {
			Version string `json:"version"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&h)
		resp.Body.Close()
		if resp.StatusCode == 200 && (version == "" || h.Version == version) {
			return true
		}
	}
	return false
}

// moveFile renames src to dst, copying through a temporary file beside dst
// when they are on different file systems.
func moveFile(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".tmp"
	out, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o755)
	if err != nil {
		return err
	}
	if _, err = io.Copy(out, in); err == nil {
		err = out.Close()
	} else {
		out.Close()
	}
	if err == nil {
		err = os.Rename(tmp, dst)
	}
	if err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Remove(src)
}
