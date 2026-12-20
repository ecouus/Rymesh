package console

import (
	"strings"
	"testing"
)

func TestCheckDirectURL(t *testing.T) {
	for u, ok := range map[string]bool{
		"http://10.0.0.2:8899":    true,
		"http://192.168.1.5:8899": true,
		"http://100.80.1.2:8899":  true,
		"http://127.0.0.1:8899":   true,
		"http://mac.lan:8899":     true,
		"https://8.8.8.8:8899":    true,
		"http://8.8.8.8:8899":     false,
		"ftp://10.0.0.1":          false,
		"10.0.0.1:8899":           false,
	} {
		if err := checkDirectURL(u); (err == nil) != ok {
			t.Errorf("%s: %v", u, err)
		}
	}
}

func TestDetachedPlistBody(t *testing.T) {
	l1 := detachedLabel("/Users/a/.rymesh")
	l2 := detachedLabel("/Users/b/.rymesh")
	if l1 == l2 || !strings.HasPrefix(l1, "com.rymesh.detached.") {
		t.Fatalf("unexpected labels: %q %q", l1, l2)
	}
	body := detachedPlistBody(
		l1,
		"/Users/a/.rymesh/bin/rymesh",
		"/Users/a/.rymesh/config.json",
		"/Users/a",
		"/usr/bin:/opt/homebrew/bin",
		"/Users/a/.rymesh/log/node.out",
		[]string{
			"SSH_CONNECTION=10.9.9.2 1234 10.9.9.1 22",
			"SSH_CLIENT=10.9.9.2 1234 22",
			"RYMESH_CLAUDE_BIN=/custom/claude",
		},
	)
	for _, want := range []string{
		"<key>KeepAlive</key><false/>",
		"<key>RunAtLoad</key><true/>",
		"<key>AbandonProcessGroup</key><true/>",
		"<key>RYMESH_CLAUDE_BIN</key><string>/custom/claude</string>",
	} {
		if !strings.Contains(body, want) {
			t.Errorf("plist missing %q:\n%s", want, body)
		}
	}
	for _, forbid := range []string{"SSH_CONNECTION", "SSH_CLIENT"} {
		if strings.Contains(body, forbid) {
			t.Errorf("plist must not include %q:\n%s", forbid, body)
		}
	}
}
