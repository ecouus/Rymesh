package agent

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func envToMap(env []string) map[string]string {
	m := map[string]string{}
	for _, kv := range env {
		if k, v, ok := strings.Cut(kv, "="); ok {
			m[k] = v
		}
	}
	return m
}

func TestParseScutilProxy(t *testing.T) {
	dump := `<dictionary> {
  ExceptionsList : <array> {
    0 : 127.0.0.1
    1 : localhost
  }
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 1
  SOCKSPort : 7891
  SOCKSProxy : ::1
}
`
	m := parseScutilProxy(dump)
	if m["HTTP_PROXY"] != "http://127.0.0.1:7890" {
		t.Fatalf("HTTP_PROXY=%q", m["HTTP_PROXY"])
	}
	if m["HTTPS_PROXY"] != "http://127.0.0.1:7890" {
		t.Fatalf("HTTPS_PROXY=%q", m["HTTPS_PROXY"])
	}
	if m["ALL_PROXY"] != "socks5h://[::1]:7891" {
		t.Fatalf("ALL_PROXY=%q", m["ALL_PROXY"])
	}
	if m["NO_PROXY"] != defaultNoProxy {
		t.Fatalf("NO_PROXY=%q", m["NO_PROXY"])
	}

	pac := `<dictionary> {
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  ProxyAutoConfigEnable : 1
}
`
	if got := parseScutilProxy(pac); len(got) != 0 {
		t.Fatalf("expected nil for PAC, got %v", got)
	}
}

func TestParseKeyValueProxyLines(t *testing.T) {
	raw := `
# comment
export http_proxy="http://127.0.0.1:8080"
HTTPS_PROXY='http://127.0.0.1:8080'
`
	m := parseKeyValueProxyLines(raw)
	if m["HTTP_PROXY"] != "http://127.0.0.1:8080" || m["https_proxy"] != "http://127.0.0.1:8080" {
		t.Fatalf("unexpected parsed map: %v", m)
	}
	if m["NO_PROXY"] != defaultNoProxy {
		t.Fatalf("expected default NO_PROXY, got %q", m["NO_PROXY"])
	}
}

func TestApplyProxyEnvModes(t *testing.T) {
	base := []string{"PATH=/usr/bin", "HTTP_PROXY=http://old:1234", "https_proxy=http://old:1234"}

	none := envToMap(applyProxyEnv(base, "none", false))
	if none["HTTP_PROXY"] != "" || none["https_proxy"] != "" {
		t.Fatalf("none mode should strip proxy vars: %v", none)
	}

	explicit := envToMap(applyProxyEnv(base, "socks5h://127.0.0.1:1080", false))
	if explicit["HTTPS_PROXY"] != "socks5h://127.0.0.1:1080" || explicit["ALL_PROXY"] != "socks5h://127.0.0.1:1080" {
		t.Fatalf("explicit socks mode failed: %v", explicit)
	}

	keepExisting := envToMap(applyProxyEnv(base, "auto", false))
	if keepExisting["HTTP_PROXY"] != "http://old:1234" || keepExisting["NO_PROXY"] != defaultNoProxy {
		t.Fatalf("auto mode should preserve existing proxy and ensure NO_PROXY: %v", keepExisting)
	}

	custom := envToMap(applyProxyEnv([]string{"PATH=/usr/bin"}, "auto", true))
	if custom["HTTP_PROXY"] != "" || custom["HTTPS_PROXY"] != "" {
		t.Fatalf("auto mode should not inject proxy for custom wrapper binary: %v", custom)
	}
}

func TestPasswdShellAndAuthProxy(t *testing.T) {
	p := filepath.Join(t.TempDir(), "passwd")
	content := "root:x:0:0:root:/root:/bin/bash\nuser:x:1000:1000::/home/user:/usr/bin/zsh\nnobody:x:65534:65534::/:/usr/sbin/nologin\n"
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := passwdShell(p, 1000); got != "/usr/bin/zsh" {
		t.Fatalf("got %q, want /usr/bin/zsh", got)
	}
	if got := passwdShell(p, 65534); got != "" {
		t.Fatalf("expected empty for nologin, got %q", got)
	}
	parsed := parseKeyValueProxyLines("HTTP_PROXY=http://u:p@10.0.0.1:7890\nALL_PROXY=socks5h://u:p@10.0.0.1:7890\nNO_PROXY=localhost,.lan\n")
	if parsed["HTTP_PROXY"] != "http://u:p@10.0.0.1:7890" || parsed["ALL_PROXY"] != "socks5h://u:p@10.0.0.1:7890" || parsed["NO_PROXY"] != "localhost,.lan" {
		t.Fatalf("unexpected auth proxy parse: %v", parsed)
	}
}
