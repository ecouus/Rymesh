package agent

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"time"
)

var proxyEnvKeys = []string{
	"HTTP_PROXY", "http_proxy",
	"HTTPS_PROXY", "https_proxy",
	"ALL_PROXY", "all_proxy",
	"NO_PROXY", "no_proxy",
}

const defaultNoProxy = "localhost,127.0.0.1,::1"

// applyProxyEnv resolves proxy settings for an agent subprocess.
//
// mode comes from node config.Proxy:
//   - "none" / "off" / "direct": strip proxy variables so the agent connects directly.
//   - a URL containing "://": force that proxy for HTTP/HTTPS (and ALL_PROXY for socks*).
//   - "" / "auto": respect existing proxy env vars; otherwise, unless the agent uses
//     a custom wrapper binary (which may manage its own proxy/egress), auto-detect from
//     OS system proxy settings (macOS scutil, Linux /etc/environment or GNOME gsettings)
//     and finally the user's shell config.
func applyProxyEnv(env []string, mode string, customBin bool) []string {
	mode = strings.TrimSpace(mode)
	switch strings.ToLower(mode) {
	case "none", "off", "direct":
		return stripEnvKeys(env, proxyEnvKeys...)
	case "", "auto":
		if hasAnyProxyEnv(env) {
			return ensureNoProxy(env)
		}
		if customBin {
			return env
		}
		detected := detectSystemProxy()
		if len(detected) == 0 {
			return env
		}
		return mergeProxyMap(env, detected)
	default:
		if !strings.Contains(mode, "://") {
			return env
		}
		m := map[string]string{
			"HTTP_PROXY":  mode,
			"http_proxy":  mode,
			"HTTPS_PROXY": mode,
			"https_proxy": mode,
			"NO_PROXY":    defaultNoProxy,
			"no_proxy":    defaultNoProxy,
		}
		if strings.HasPrefix(strings.ToLower(mode), "socks") {
			m["ALL_PROXY"] = mode
			m["all_proxy"] = mode
		}
		return mergeProxyMap(stripEnvKeys(env, proxyEnvKeys...), m)
	}
}

func hasAnyProxyEnv(env []string) bool {
	for _, kv := range env {
		k, v, ok := strings.Cut(kv, "=")
		if !ok || strings.TrimSpace(v) == "" {
			continue
		}
		switch k {
		case "HTTP_PROXY", "http_proxy", "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy":
			return true
		}
	}
	return false
}

func ensureNoProxy(env []string) []string {
	for _, kv := range env {
		k, v, ok := strings.Cut(kv, "=")
		if ok && (k == "NO_PROXY" || k == "no_proxy") && strings.TrimSpace(v) != "" {
			return env
		}
	}
	return mergeProxyMap(env, map[string]string{
		"NO_PROXY": defaultNoProxy,
		"no_proxy": defaultNoProxy,
	})
}

func stripEnvKeys(env []string, keys ...string) []string {
	drop := make(map[string]bool, len(keys))
	for _, k := range keys {
		drop[k] = true
	}
	out := make([]string, 0, len(env))
	for _, kv := range env {
		if k, _, ok := strings.Cut(kv, "="); ok && drop[k] {
			continue
		}
		out = append(out, kv)
	}
	return out
}

func mergeProxyMap(env []string, vals map[string]string) []string {
	out := stripEnvKeys(env, mapKeys(vals)...)
	for _, k := range proxyEnvKeys {
		if v, ok := vals[k]; ok && v != "" {
			out = append(out, k+"="+v)
		}
	}
	return out
}

func mapKeys(m map[string]string) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

func detectSystemProxy() map[string]string {
	switch runtime.GOOS {
	case "darwin":
		if m := detectDarwinProxy(); len(m) > 0 {
			return m
		}
	case "linux":
		if m := parseEtcEnvironment("/etc/environment"); len(m) > 0 {
			return m
		}
		if m := detectGnomeProxy(); len(m) > 0 {
			return m
		}
	}
	return detectShellProxy()
}

func detectDarwinProxy() map[string]string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--proxy").Output()
	if err != nil {
		return nil
	}
	return parseScutilProxy(string(out))
}

// parseScutilProxy parses `scutil --proxy` output into standard proxy env vars.
func parseScutilProxy(dump string) map[string]string {
	fields := map[string]string{}
	depth := 0
	found := false
	for _, raw := range strings.Split(dump, "\n") {
		line := strings.TrimSpace(raw)
		if strings.HasSuffix(line, "{") {
			depth++
			found = true
			continue
		}
		if line == "}" {
			depth--
			continue
		}
		if depth == 1 {
			if k, v, ok := strings.Cut(line, ":"); ok {
				fields[strings.TrimSpace(k)] = strings.TrimSpace(v)
			}
		}
	}
	if !found || depth != 0 {
		return nil
	}
	// PAC or WPAD cannot be translated reliably to static proxy env vars.
	if fields["ProxyAutoConfigEnable"] == "1" || fields["ProxyAutoDiscoveryEnable"] == "1" {
		return nil
	}
	res := map[string]string{}
	add := func(prefix, scheme string, envKeys ...string) {
		if fields[prefix+"Enable"] != "1" {
			return
		}
		endpoint, ok := formatProxyEndpoint(scheme, fields[prefix+"Proxy"], fields[prefix+"Port"])
		if !ok {
			return
		}
		for _, ek := range envKeys {
			res[ek] = endpoint
		}
	}
	add("HTTP", "http", "HTTP_PROXY", "http_proxy")
	add("HTTPS", "http", "HTTPS_PROXY", "https_proxy")
	add("SOCKS", "socks5h", "ALL_PROXY", "all_proxy")
	if len(res) == 0 {
		return nil
	}
	res["NO_PROXY"] = defaultNoProxy
	res["no_proxy"] = defaultNoProxy
	return res
}

func formatProxyEndpoint(scheme, host, portStr string) (string, bool) {
	host = strings.TrimSpace(host)
	portStr = strings.TrimSpace(portStr)
	if host == "" || strings.ContainsAny(host, " \t/@?#") {
		return "", false
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return "", false
	}
	if strings.Contains(host, ":") && !strings.HasPrefix(host, "[") {
		host = "[" + host + "]"
	}
	return fmt.Sprintf("%s://%s:%d", scheme, host, port), true
}

func parseEtcEnvironment(path string) map[string]string {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	return parseKeyValueProxyLines(string(b))
}

func parseKeyValueProxyLines(text string) map[string]string {
	res := map[string]string{}
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		v = strings.Trim(strings.TrimSpace(v), `"'`)
		if v == "" {
			continue
		}
		switch strings.ToUpper(k) {
		case "HTTP_PROXY":
			res["HTTP_PROXY"], res["http_proxy"] = v, v
		case "HTTPS_PROXY":
			res["HTTPS_PROXY"], res["https_proxy"] = v, v
		case "ALL_PROXY":
			res["ALL_PROXY"], res["all_proxy"] = v, v
		case "NO_PROXY":
			res["NO_PROXY"], res["no_proxy"] = v, v
		}
	}
	if res["HTTP_PROXY"] == "" && res["HTTPS_PROXY"] == "" && res["ALL_PROXY"] == "" {
		return nil
	}
	if res["NO_PROXY"] == "" {
		res["NO_PROXY"] = defaultNoProxy
		res["no_proxy"] = defaultNoProxy
	}
	return res
}

func detectGnomeProxy() map[string]string {
	if _, err := exec.LookPath("gsettings"); err != nil {
		return nil
	}
	gget := func(schema, key string) string {
		ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
		defer cancel()
		out, err := exec.CommandContext(ctx, "gsettings", "get", schema, key).Output()
		if err != nil {
			return ""
		}
		return strings.Trim(strings.TrimSpace(string(out)), `"'`)
	}
	if gget("org.gnome.system.proxy", "mode") != "manual" {
		return nil
	}
	res := map[string]string{}
	if ep, ok := formatProxyEndpoint("http", gget("org.gnome.system.proxy.http", "host"), gget("org.gnome.system.proxy.http", "port")); ok {
		res["HTTP_PROXY"], res["http_proxy"] = ep, ep
	}
	if ep, ok := formatProxyEndpoint("http", gget("org.gnome.system.proxy.https", "host"), gget("org.gnome.system.proxy.https", "port")); ok {
		res["HTTPS_PROXY"], res["https_proxy"] = ep, ep
	}
	if ep, ok := formatProxyEndpoint("socks5h", gget("org.gnome.system.proxy.socks", "host"), gget("org.gnome.system.proxy.socks", "port")); ok {
		res["ALL_PROXY"], res["all_proxy"] = ep, ep
	}
	if len(res) == 0 {
		return nil
	}
	res["NO_PROXY"] = defaultNoProxy
	res["no_proxy"] = defaultNoProxy
	return res
}

func detectShellProxy() map[string]string {
	sh := userLoginShell()
	if sh == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	script := `printf '\n__RYPROXY__\nHTTP_PROXY=%s\nHTTPS_PROXY=%s\nALL_PROXY=%s\nNO_PROXY=%s\n' "${HTTP_PROXY:-$http_proxy}" "${HTTPS_PROXY:-$https_proxy}" "${ALL_PROXY:-$all_proxy}" "${NO_PROXY:-$no_proxy}"`
	out, err := exec.CommandContext(ctx, sh, "-ilc", script).Output()
	if err != nil {
		return nil
	}
	_, after, ok := strings.Cut(string(out), "__RYPROXY__\n")
	if !ok {
		return nil
	}
	return parseKeyValueProxyLines(after)
}

// userLoginShell returns the user's interactive shell. Background services
// (systemd / launchd) often omit SHELL, so fall back to /etc/passwd and then
// common shells whose rc file exists in HOME.
func userLoginShell() string {
	if sh := strings.TrimSpace(os.Getenv("SHELL")); sh != "" {
		return sh
	}
	if sh := passwdShell("/etc/passwd", os.Getuid()); sh != "" {
		return sh
	}
	home, _ := os.UserHomeDir()
	if home != "" {
		if _, err := os.Stat(home + "/.zshrc"); err == nil {
			if p, err := exec.LookPath("zsh"); err == nil {
				return p
			}
		}
		if _, err := os.Stat(home + "/.bashrc"); err == nil {
			if p, err := exec.LookPath("bash"); err == nil {
				return p
			}
		}
	}
	return ""
}

func passwdShell(path string, uid int) string {
	b, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	want := strconv.Itoa(uid)
	for _, line := range strings.Split(string(b), "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.Split(line, ":")
		if len(parts) >= 7 && parts[2] == want {
			sh := strings.TrimSpace(parts[6])
			if sh != "" && !strings.HasSuffix(sh, "nologin") && !strings.HasSuffix(sh, "/false") {
				return sh
			}
		}
	}
	return ""
}
