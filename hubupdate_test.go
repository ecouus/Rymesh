package console

import (
	"bytes"
	"compress/gzip"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"

	"golang.org/x/crypto/ssh"

	"rymesh/internal/config"
	"rymesh/internal/update"
)

// fakeGitHub serves a signed release 9.9.9 whose node program is a shell
// script that records that it was installed with --from-self.
func fakeGitHub(t *testing.T, hits *atomic.Int64) {
	t.Helper()
	pub, priv, _ := ed25519.GenerateKey(nil)
	releasePublicKey = pub
	t.Cleanup(func() { releasePublicKey = nil })
	script := "#!/bin/sh\ncase \"$1\" in\nversion) echo 'rymesh 9.9.9';;\nupdate) echo '{\"stage\":\"done\",\"text\":\"installed\"}'; echo \"$@\" > \"$HOME/from-self\";;\nesac\n"
	var gz bytes.Buffer
	zw := gzip.NewWriter(&gz)
	zw.Write([]byte(script))
	zw.Close()
	files := map[string][]byte{update.VersionName: []byte("9.9.9\n"), update.AssetName(runtime.GOOS, runtime.GOARCH): gz.Bytes()}
	var sums strings.Builder
	for k, v := range files {
		h := sha256.Sum256(v)
		fmt.Fprintf(&sums, "%s  %s\n", hex.EncodeToString(h[:]), k)
	}
	files[update.SumsName] = []byte(sums.String())
	files[update.SigName] = update.Sign(priv, files[update.SumsName])
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name := r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
		b, ok := files[name]
		if !ok {
			http.NotFound(w, r)
			return
		}
		if strings.HasSuffix(name, ".gz") && r.Header.Get("Range") == "" { // not the speed probe
			hits.Add(1)
		}
		w.Write(b)
	}))
	t.Cleanup(srv.Close)
	t.Setenv("RYMESH_UPDATE_BASE", srv.URL)
	t.Setenv("RYMESH_UPDATE_ROUTES", "direct=")
}

func upgradeFixture(t *testing.T, nodeUpdateExit int) (hub *testHub, n config.NodeConfig, home string) {
	home = t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("SHELL", "/bin/sh")
	bin := filepath.Join(home, ".rymesh", "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	node := fmt.Sprintf("#!/bin/sh\ncase \"$1\" in\nupdate) echo '{\"stage\":\"failed\",\"text\":\"no route\"}'; exit %d;;\nesac\n", nodeUpdateExit)
	if err := os.WriteFile(filepath.Join(bin, "rymesh"), []byte(node), 0o755); err != nil {
		t.Fatal(err)
	}
	keyPath, pub := clientKey(t)
	sshd := newTestSSHServer(t, pub)
	n = sshNodeFor(t, sshd, keyPath, "http://127.0.0.1:1")
	n.HostKey = string(ssh.MarshalAuthorizedKey(sshd.hostKey.PublicKey()))
	hub = newTestHub(t, testConfig(t), "")
	return hub, n, home
}

// The node cannot reach GitHub (exit 3): the hub downloads the verified
// release itself and pushes it, and the pushed program installs itself.
func TestUpgradeFallsBackToHubDownload(t *testing.T) {
	var hits atomic.Int64
	fakeGitHub(t, &hits)
	hub, n, home := upgradeFixture(t, updateExitNoDownload)
	var steps []string
	managed, err := hub.srv.upgradeInstalled(t.Context(), n, runtime.GOOS, runtime.GOARCH, func(s string) { steps = append(steps, s) })
	if err != nil || managed {
		t.Fatalf("upgrade: %v managed=%v steps=%q", err, managed, steps)
	}
	if b, err := os.ReadFile(filepath.Join(home, "from-self")); err != nil || !strings.Contains(string(b), "--from-self") {
		t.Fatalf("pushed program did not run: %v %q (%q)", err, b, steps)
	}
	if _, err := os.Stat(filepath.Join(home, ".rymesh", "bin", "rymesh.upgrade")); err == nil {
		t.Fatal("staged program left behind")
	}
	if hits.Load() != 1 {
		t.Fatalf("downloads = %d", hits.Load())
	}
	// The download is cached per version: a second node reuses it.
	if _, err := hub.srv.upgradeInstalled(t.Context(), n, runtime.GOOS, runtime.GOARCH, func(string) {}); err != nil {
		t.Fatal(err)
	}
	if hits.Load() != 1 {
		t.Fatalf("cache not used: %d downloads", hits.Load())
	}
}

// When the node updates itself (exit 0) the hub downloads nothing.
func TestUpgradeLetsNodeUpdateItself(t *testing.T) {
	var hits atomic.Int64
	fakeGitHub(t, &hits)
	hub, n, home := upgradeFixture(t, 0)
	if _, err := hub.srv.upgradeInstalled(t.Context(), n, runtime.GOOS, runtime.GOARCH, func(string) {}); err != nil {
		t.Fatal(err)
	}
	if hits.Load() != 0 {
		t.Fatalf("hub downloaded %d times", hits.Load())
	}
	if _, err := os.Stat(filepath.Join(home, "from-self")); err == nil {
		t.Fatal("pushed although the node updated itself")
	}
}

// A node that rolled back (exit 4) is a failure, not a reason to push.
func TestUpgradeReportsRollback(t *testing.T) {
	var hits atomic.Int64
	fakeGitHub(t, &hits)
	hub, n, _ := upgradeFixture(t, updateExitRolledBack)
	_, err := hub.srv.upgradeInstalled(t.Context(), n, runtime.GOOS, runtime.GOARCH, func(string) {})
	if err == nil || !strings.Contains(err.Error(), "no route") || hits.Load() != 0 {
		t.Fatalf("err=%v hits=%d", err, hits.Load())
	}
}
