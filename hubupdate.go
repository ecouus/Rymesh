package console

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"rymesh/internal/config"
	"rymesh/internal/update"
	"rymesh/internal/util"
)

// What the hub knows about GitHub releases: the newest one (shown next to
// every node), the node programs it downloads when a node cannot reach
// GitHub itself, and the Android app's own update.

type updateState struct {
	mu  sync.Mutex
	rel *update.Release
	at  time.Time
	err error
}

const (
	latestTTL    = 10 * time.Minute
	latestErrTTL = 2 * time.Minute
)

func (s *Server) updateClient(progress func(update.Event)) *update.Client {
	return newUpdateClient(filepath.Join(s.config().DataDir, "update-route.json"), progress)
}

// latestRelease is the newest signed release, cached for a few minutes.
func (s *Server) latestRelease(ctx context.Context, force bool) (*update.Release, error) {
	st := &s.upd
	st.mu.Lock()
	defer st.mu.Unlock()
	ttl := latestTTL
	if st.err != nil {
		ttl = latestErrTTL
	}
	if !force && !st.at.IsZero() && time.Since(st.at) < ttl {
		return st.rel, st.err
	}
	rel, err := s.updateClient(nil).Latest(ctx, "")
	st.rel, st.err, st.at = rel, err, time.Now()
	return rel, err
}

// upgradeTarget is the version a node should be on: the newest release, or
// this console's own when that is newer (a build from source).
func (s *Server) upgradeTarget(ctx context.Context) string {
	if rel, err := s.latestRelease(ctx, false); err == nil && compareVersions(rel.Version, util.Version) > 0 {
		return rel.Version
	}
	return util.Version
}

// GET /api/update/latest
func (s *Server) handleUpdateLatest(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 25*time.Second)
	defer cancel()
	rel, err := s.latestRelease(ctx, r.URL.Query().Get("refresh") == "1")
	out := map[string]any{"current": util.Version}
	if err != nil {
		out["latest"], out["error"] = "", err.Error()
	} else {
		out["latest"] = rel.Version
	}
	writeJSON(w, 200, out)
}

// POST /api/update/app downloads the newest Android app, verified against
// the signed checksums, and answers with where it is stored; the app then
// hands it to the system installer. Progress streams as SSE like a deploy.
func (s *Server) handleAppUpdate(w http.ResponseWriter, r *http.Request) {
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
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Minute)
	defer cancel()
	cl := s.updateClient(func(e update.Event) { send("progress", eventView(e)) })
	rel, err := cl.Latest(ctx, "")
	if err != nil {
		send("failed", map[string]any{"error": "无法获取新版本信息：" + err.Error()})
		return
	}
	if compareVersions(rel.Version, util.Version) <= 0 {
		send("done", map[string]any{"up_to_date": true, "version": util.Version})
		return
	}
	dir := filepath.Join(s.config().DataDir, "update", "app")
	// Only the file being downloaded stays: old downloads would pile up.
	_ = os.RemoveAll(dir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		send("failed", map[string]any{"error": err.Error()})
		return
	}
	dst := filepath.Join(dir, "Rymesh-"+rel.Version+".apk")
	if _, err := cl.Fetch(ctx, rel, "Rymesh-Android.apk", dst, maxAPKBytes); err != nil {
		send("failed", map[string]any{"error": "下载失败：" + err.Error()})
		return
	}
	send("done", map[string]any{"path": dst, "version": rel.Version})
}

// eventView is an update event as the page receives it.
func eventView(e update.Event) map[string]any {
	m := map[string]any{"stage": e.Stage}
	if t := describeEvent(e); t != "" {
		m["text"] = t
	}
	if e.Route != "" {
		m["route"] = e.Route
	}
	if e.Version != "" {
		m["version"] = e.Version
	}
	if e.Total > 0 {
		m["done"], m["total"] = e.Done, e.Total
	}
	return m
}

// describeEvent is the line shown for a downloader step; "" for steps that
// only move the progress bar.
func describeEvent(e update.Event) string {
	switch e.Stage {
	case "probe":
		return "测速，挑选最快的下载线路"
	case "route":
		return fmt.Sprintf("使用下载线路：%s", e.Route)
	case "manifest":
		if e.Text == "ok" {
			return fmt.Sprintf("最新版本 %s（签名已验证）", e.Version)
		}
	case "download":
		if e.Total > 0 && e.Done == e.Total {
			return fmt.Sprintf("下载完成：%s MB（线路 %s）", fmt.Sprintf("%.1f", float64(e.Done)/(1<<20)), e.Route)
		}
	case "retry":
		return fmt.Sprintf("线路 %s 失败（%s），换下一条", e.Route, e.Text)
	case "verify":
		return "校验通过"
	case "install", "restart", "rollback", "done", "failed":
		return e.Text
	}
	return ""
}

type deployEventKey struct{}

// withDeployEvents lets deepest steps report structured progress (the route,
// a percentage) next to the plain text lines.
func withDeployEvents(ctx context.Context, fn func(update.Event)) context.Context {
	return context.WithValue(ctx, deployEventKey{}, fn)
}

func deployEvent(ctx context.Context) func(update.Event) {
	if fn, ok := ctx.Value(deployEventKey{}).(func(update.Event)); ok {
		return fn
	}
	return func(update.Event) {}
}

// downloadNodeProgram returns the gzipped node program of the target release
// for a platform, verified, from the hub's cache when it is already there.
func (s *Server) downloadNodeProgram(ctx context.Context, rel *update.Release, goos, goarch string) ([]byte, error) {
	asset := update.AssetName(goos, goarch)
	want, ok := rel.Sums[asset]
	if !ok {
		return nil, fmt.Errorf("版本 %s 没有 %s/%s 平台的程序", rel.Version, goos, goarch)
	}
	root := filepath.Join(s.config().DataDir, "update", "node")
	dir := filepath.Join(root, rel.Version)
	dst := filepath.Join(dir, asset)
	if got, err := update.HashFile(dst); err == nil && got == want {
		return os.ReadFile(dst)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	ev := deployEvent(ctx)
	cl := s.updateClient(ev)
	if _, err := cl.Fetch(ctx, rel, asset, dst, maxAssetBytes); err != nil {
		return nil, err
	}
	// Programs of older versions are not needed any more.
	if ents, err := os.ReadDir(root); err == nil {
		for _, e := range ents {
			if e.Name() != rel.Version {
				_ = os.RemoveAll(filepath.Join(root, e.Name()))
			}
		}
	}
	return os.ReadFile(dst)
}

// nodeProgramToPush picks what the hub uploads: a newer release is downloaded
// (verified); otherwise this build, or a `make dist` build, as before.
func (s *Server) nodeProgramToPush(ctx context.Context, goos, goarch string, emit func(string)) (bin []byte, gz bool, src string, err error) {
	rel, relErr := s.latestRelease(ctx, false)
	if relErr == nil && compareVersions(rel.Version, util.Version) > 0 {
		emit(fmt.Sprintf("从 GitHub 下载 %s 版节点程序（%s/%s）", rel.Version, goos, goarch))
		b, derr := s.downloadNodeProgram(ctx, rel, goos, goarch)
		if derr == nil {
			return b, true, "GitHub " + rel.Version, nil
		}
		emit(fmt.Sprintf("下载失败：%s", derr.Error()))
		if bin, gz, src, err = nodeBinary(goos, goarch, s.config().DataDir); err == nil {
			return bin, gz, src, nil
		}
		return nil, false, "", derr
	}
	bin, gz, src, err = nodeBinary(goos, goarch, s.config().DataDir)
	if err == nil {
		return bin, gz, src, nil
	}
	if relErr == nil {
		emit(fmt.Sprintf("从 GitHub 下载 %s 版节点程序（%s/%s）", rel.Version, goos, goarch))
		if b, derr := s.downloadNodeProgram(ctx, rel, goos, goarch); derr == nil {
			return b, true, "GitHub " + rel.Version, nil
		} else {
			return nil, false, "", fmt.Errorf("%w；从 GitHub 下载也失败：%v", err, derr)
		}
	}
	return nil, false, "", fmt.Errorf("%w；也无法从 GitHub 获取：%v", err, relErr)
}

// uploadProgram sends a node program to the server as dest and checks that it runs.
func (s *Server) uploadProgram(ctx context.Context, n config.NodeConfig, bin []byte, gz bool, src, goos, goarch, dest string, emit func(string)) error {
	// A compressed program goes over the wire as it is and is unpacked on the
	// server; only a server without gzip gets it unpacked here.
	unpack := "cat"
	if gz {
		if out, _ := s.ssh.Run(ctx, n, `command -v gzip >/dev/null && echo yes`, nil); strings.TrimSpace(out) == "yes" {
			unpack = "gzip -dc"
		} else {
			var err error
			if bin, err = gunzip(bin); err != nil {
				return fmt.Errorf("解压 %s 失败：%w", src, err)
			}
		}
	}
	emit(fmt.Sprintf("上传程序：%s/%s，%.1f MB（%s）", goos, goarch, float64(len(bin))/(1<<20), src))
	up := `set -e; D="$HOME/.rymesh/bin"; mkdir -p "$D"; ` + unpack + ` > "$D/` + dest + `.new"; ` +
		`chmod 755 "$D/` + dest + `.new"; mv -f "$D/` + dest + `.new" "$D/` + dest + `"; "$D/` + dest + `" version`
	if out, err := s.ssh.Run(ctx, n, up, bin); err != nil {
		return fmt.Errorf("上传失败：%s", strings.TrimSpace(out+" "+err.Error()))
	}
	return nil
}

// runNodeUpdate runs `rymesh update`-style commands on the node and relays its
// JSON progress lines. It returns the exit status and the last failure text.
func (s *Server) runNodeUpdate(ctx context.Context, n config.NodeConfig, cmd string, emit func(string)) (code int, failure string, err error) {
	ev := deployEvent(ctx)
	out, code, err := s.ssh.RunStream(ctx, n, loginShell(cmd), nil, func(line string) {
		if !strings.HasPrefix(line, "{") {
			return
		}
		var e update.Event
		if json.Unmarshal([]byte(line), &e) != nil || e.Stage == "" {
			return
		}
		if e.Stage == "failed" {
			failure = e.Text
		}
		if t := describeEvent(e); t != "" {
			emit(t)
		} else {
			ev(e) // download progress: moves the bar only
		}
	})
	if failure == "" {
		failure = lastLines(out, 3)
	}
	return code, failure, err
}

func lastLines(s string, n int) string {
	lines := strings.Split(strings.TrimSpace(s), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.TrimSpace(strings.Join(lines, "\n"))
}

// findNodeBin is a shell prefix that sets B to the program installed on the
// server: the system service's, else this user's copy, else one on PATH.
const findNodeBin = `B=$(systemctl show -p ExecStart --value rymesh 2>/dev/null | sed -n 's/.*path=\([^ ;]*\).*/\1/p')
for c in "$B" "$(cat "$HOME/.rymesh/client-binary" 2>/dev/null)" "$HOME/.rymesh/bin/rymesh" "$(command -v rymesh 2>/dev/null)"; do
  [ -n "$c" ] && [ -x "$c" ] && B="$c" && break; B=""
done
`

// upgradeInstalled brings an existing install to the target version: the
// node downloads the release itself (nearest route, signature checked); if it
// cannot, the hub downloads (or uses its own build) and uploads it. managed
// is true when the machine's program belongs to an app bundle, which is not
// replaced.
func (s *Server) upgradeInstalled(ctx context.Context, n config.NodeConfig, goos, goarch string, emit func(string)) (managed bool, err error) {
	rel, relErr := s.latestRelease(ctx, false)
	hubIsNewer := relErr == nil && compareVersions(util.Version, rel.Version) > 0
	if !hubIsNewer {
		emit("让节点自己从 GitHub 下载新版并升级")
		code, failure, err := s.runNodeUpdate(ctx, n, findNodeBin+`[ -n "$B" ] || exit 10; exec "$B" update --json-progress`, emit)
		switch {
		case err != nil && code == -1:
			return false, fmt.Errorf("%s", sshErrorText(err))
		case code == 0:
			return false, nil
		case code == updateExitManaged:
			emit("这台 Mac 的 Rymesh 由应用包管理，请更新应用本身；已只做接入")
			return true, nil
		case code == updateExitRolledBack:
			return false, fmt.Errorf("%s", failure)
		}
		if code == 2 {
			emit("节点上的版本太旧，没有自更新功能，改由本机上传")
		} else {
			emit("节点自己下载失败，改由本机下载后上传")
		}
	}
	bin, gz, src, err := s.nodeProgramToPush(ctx, goos, goarch, emit)
	if err != nil {
		return false, err
	}
	if err := s.uploadProgram(ctx, n, bin, gz, src, goos, goarch, "rymesh.upgrade", emit); err != nil {
		return false, err
	}
	code, failure, err := s.runNodeUpdate(ctx, n, loginShell(`"$HOME/.rymesh/bin/rymesh.upgrade" update --from-self --json-progress; rc=$?; rm -f "$HOME/.rymesh/bin/rymesh.upgrade"; exit $rc`), emit)
	if err != nil || code != 0 {
		if failure == "" && err != nil {
			failure = err.Error()
		}
		return false, fmt.Errorf("升级失败：%s", failure)
	}
	return false, nil
}
