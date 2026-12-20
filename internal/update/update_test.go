package update

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type fakeRelease struct {
	pub   ed25519.PublicKey
	priv  ed25519.PrivateKey
	files map[string][]byte
}

func newRelease(t *testing.T, ver string, files map[string][]byte) *fakeRelease {
	pub, priv, _ := ed25519.GenerateKey(nil)
	f := &fakeRelease{pub: pub, priv: priv, files: map[string][]byte{}}
	for k, v := range files {
		f.files[k] = v
	}
	f.files[VersionName] = []byte(ver + "\n")
	var sums strings.Builder
	for k, v := range f.files {
		s := sha256.Sum256(v)
		fmt.Fprintf(&sums, "%s  %s\n", hex.EncodeToString(s[:]), k)
	}
	f.files[SumsName] = []byte(sums.String())
	f.files[SigName] = Sign(priv, f.files[SumsName])
	return f
}

// handler serves /releases/{latest/download|download/vX}/name.
func (f *fakeRelease) handler(tamper bool, slow time.Duration, hits *atomic.Int64) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hits != nil {
			hits.Add(1)
		}
		name := r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
		b, ok := f.files[name]
		if !ok {
			http.NotFound(w, r)
			return
		}
		if tamper && name != SumsName && name != SigName && name != VersionName {
			b = append([]byte{}, b...)
			b[0] ^= 0xff
		}
		if slow > 0 {
			time.Sleep(slow)
		}
		http.ServeContent(w, r, name, time.Time{}, bytes.NewReader(b))
	})
}

// mirror forwards /<full url> to the real server, like gh-proxy.com.
func mirror(inner http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.URL.Path = strings.TrimPrefix(r.URL.Path, "/")
		if i := strings.Index(r.URL.Path, "/releases/"); i >= 0 {
			r.URL.Path = r.URL.Path[i:]
		}
		inner.ServeHTTP(w, r)
	})
}

func payload() []byte {
	var b bytes.Buffer
	zw := gzip.NewWriter(&b)
	zw.Write(bytes.Repeat([]byte("rymesh-binary"), 40000))
	zw.Close()
	return b.Bytes()
}

func TestLatestAndFetchViaGithub(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"rymesh_linux_amd64.gz": payload()})
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	var events []Event
	c := New(Config{GitHubBase: gh.URL, Routes: []Route{{Name: "github"}}, PubKey: rel.pub,
		Progress: func(e Event) { events = append(events, e) }})
	r, err := c.Latest(context.Background(), "")
	if err != nil || r.Version != "1.2.3" {
		t.Fatalf("latest: %v %v", r, err)
	}
	dst := filepath.Join(t.TempDir(), "x.gz")
	if _, err := c.Fetch(context.Background(), r, "rymesh_linux_amd64.gz", dst, 1<<20); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(dst); !bytes.Equal(got, rel.files["rymesh_linux_amd64.gz"]) {
		t.Fatal("content differs")
	}
	if _, err := os.Stat(dst + ".part"); err == nil {
		t.Fatal("leftover .part")
	}
	out := filepath.Join(t.TempDir(), "bin")
	if err := Gunzip(dst, out, 1<<30); err != nil {
		t.Fatal(err)
	}
	if err := Gunzip(dst, out, 10); err == nil {
		t.Fatal("size cap not enforced")
	}
}

func TestBadSignatureRejected(t *testing.T) {
	rel := newRelease(t, "1.2.3", nil)
	other := newRelease(t, "1.2.3", nil) // different key
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	c := New(Config{GitHubBase: gh.URL, Routes: []Route{{Name: "github"}}, PubKey: other.pub})
	if _, err := c.Latest(context.Background(), ""); err == nil || !strings.Contains(err.Error(), "signature") {
		t.Fatalf("want signature error, got %v", err)
	}
}

func TestTamperedSumsRejected(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"a": []byte("x")})
	rel.files[SumsName] = append(rel.files[SumsName], []byte(strings.Repeat("0", 64)+"  evil\n")...)
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	c := New(Config{GitHubBase: gh.URL, Routes: []Route{{Name: "github"}}, PubKey: rel.pub})
	if _, err := c.Latest(context.Background(), ""); err == nil {
		t.Fatal("tampered sums accepted")
	}
}

func TestBadHashAllRoutes(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": []byte("0123456789")})
	gh := httptest.NewServer(rel.handler(true, 0, nil))
	defer gh.Close()
	c := New(Config{GitHubBase: gh.URL, Routes: []Route{{Name: "github"}}, PubKey: rel.pub})
	r, err := c.Latest(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(t.TempDir(), "f")
	if _, err := c.Fetch(context.Background(), r, "f", dst, 1<<20); err == nil {
		t.Fatal("bad hash accepted")
	}
	if _, err := os.Stat(dst); err == nil {
		t.Fatal("file left after bad hash")
	}
}

func TestTamperedMirrorFallsBackToGithub(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": bytes.Repeat([]byte("z"), 5000)})
	gh := httptest.NewServer(rel.handler(false, 20*time.Millisecond, nil)) // direct is slower
	defer gh.Close()
	evil := httptest.NewServer(mirror(rel.handler(true, 0, nil))) // fast but tampered
	defer evil.Close()
	c := New(Config{GitHubBase: gh.URL, PubKey: rel.pub,
		Routes: []Route{{Name: "github"}, {Name: "evil", Prefix: evil.URL + "/"}}})
	// The manifest comes through the (honest) signed files; the file does not.
	r, err := c.Latest(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(t.TempDir(), "f")
	route, err := c.Fetch(context.Background(), r, "f", dst, 1<<20)
	if err != nil || route != "github" {
		t.Fatalf("route=%q err=%v", route, err)
	}
}

func TestDeadRouteSkipped(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": []byte("hello")})
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	dead := httptest.NewServer(http.NotFoundHandler())
	dead.Close()
	c := New(Config{GitHubBase: gh.URL, PubKey: rel.pub, ProbeTimeout: time.Second,
		Routes: []Route{{Name: "dead", Prefix: dead.URL + "/"}, {Name: "github"}}})
	r, err := c.Latest(context.Background(), "")
	if err != nil {
		t.Fatal(err)
	}
	route, err := c.Fetch(context.Background(), r, "f", filepath.Join(t.TempDir(), "f"), 1<<20)
	if err != nil || route != "github" {
		t.Fatalf("route=%q err=%v", route, err)
	}
}

func TestRankPrefersFastMirrorButKeepsFastEnoughDirect(t *testing.T) {
	d, m := Route{Name: "github"}, Route{Name: "m", Prefix: "x/"}
	// direct 400 KB/s, mirror 1 MB/s (2.5x): mirror wins.
	if got := rank([]probeResult{{Route: d, Speed: 400 << 10}, {Route: m, Speed: 1000 << 10}}); got[0].Name != "m" {
		t.Fatalf("got %v", got)
	}
	// direct 400 KB/s, mirror 500 KB/s (<1.5x): direct stays.
	if got := rank([]probeResult{{Route: d, Speed: 400 << 10}, {Route: m, Speed: 500 << 10}}); got[0].Name != "github" {
		t.Fatalf("got %v", got)
	}
	// direct slower than threshold: mirror wins even if only a bit faster.
	if got := rank([]probeResult{{Route: d, Speed: 100 << 10}, {Route: m, Speed: 120 << 10}}); got[0].Name != "m" {
		t.Fatalf("got %v", got)
	}
	// failed routes go last.
	got := rank([]probeResult{{Route: d}, {Route: m, Speed: 1}})
	if got[0].Name != "m" || got[1].Name != "github" {
		t.Fatalf("got %v", got)
	}
}

func TestRouteCacheSkipsProbe(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": []byte("hello")})
	var hits atomic.Int64
	gh := httptest.NewServer(rel.handler(false, 0, &hits))
	defer gh.Close()
	cp := filepath.Join(t.TempDir(), "route.json")
	now := time.Now()
	mk := func() *Client {
		return New(Config{GitHubBase: gh.URL, PubKey: rel.pub, CachePath: cp, Routes: []Route{{Name: "github"}},
			Now: func() time.Time { return now }})
	}
	r, _ := mk().Latest(context.Background(), "")
	if _, err := mk().Fetch(context.Background(), r, "f", filepath.Join(t.TempDir(), "a"), 1<<20); err != nil {
		t.Fatal(err)
	}
	before := hits.Load()
	var events []Event
	c := mk()
	c.progress = func(e Event) { events = append(events, e) }
	if _, err := c.Fetch(context.Background(), r, "f", filepath.Join(t.TempDir(), "b"), 1<<20); err != nil {
		t.Fatal(err)
	}
	if hits.Load()-before != 1 { // only the download, no probe
		t.Fatalf("hits %d", hits.Load()-before)
	}
	now = now.Add(7 * time.Hour) // expired: probes again
	before = hits.Load()
	if _, err := mk().Fetch(context.Background(), r, "f", filepath.Join(t.TempDir(), "c"), 1<<20); err != nil {
		t.Fatal(err)
	}
	if hits.Load()-before != 2 {
		t.Fatalf("hits after expiry %d", hits.Load()-before)
	}
}

func TestSizeLimit(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": bytes.Repeat([]byte("a"), 10000)})
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	c := New(Config{GitHubBase: gh.URL, PubKey: rel.pub, Routes: []Route{{Name: "github"}}})
	r, _ := c.Latest(context.Background(), "")
	if _, err := c.Fetch(context.Background(), r, "f", filepath.Join(t.TempDir(), "f"), 100); err == nil {
		t.Fatal("limit ignored")
	}
}

func TestSpecificVersion(t *testing.T) {
	rel := newRelease(t, "1.2.3", nil)
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	c := New(Config{GitHubBase: gh.URL, PubKey: rel.pub, Routes: []Route{{Name: "github"}}})
	if _, err := c.Latest(context.Background(), "1.2.3"); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Latest(context.Background(), "9.9.9"); err == nil {
		t.Fatal("wrong version accepted")
	}
	if _, err := c.Latest(context.Background(), "../x"); err == nil {
		t.Fatal("bad version accepted")
	}
}

func TestKeyRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "k")
	pubHex, err := GenerateKey(p)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := GenerateKey(p); err == nil {
		t.Fatal("overwrote an existing key")
	}
	st, _ := os.Stat(p)
	if st.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v", st.Mode())
	}
	priv, err := LoadPrivateKey(p)
	if err != nil {
		t.Fatal(err)
	}
	pub, _ := hex.DecodeString(pubHex)
	if err := VerifySums(ed25519.PublicKey(pub), []byte("abc"), Sign(priv, []byte("abc"))); err != nil {
		t.Fatal(err)
	}
	if PublicKey() == nil {
		t.Fatal("embedded key invalid")
	}
}

func TestProbeRejectsHTMLAndShortAnswers(t *testing.T) {
	rel := newRelease(t, "1.2.3", map[string][]byte{"f": bytes.Repeat([]byte("q"), 600<<10)})
	gh := httptest.NewServer(rel.handler(false, 0, nil))
	defer gh.Close()
	html := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		w.Write([]byte("<html>blocked</html>"))
	}))
	defer html.Close()
	short := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Write(bytes.Repeat([]byte("x"), 1689))
	}))
	defer short.Close()
	c := New(Config{GitHubBase: gh.URL, PubKey: rel.pub, Routes: []Route{
		{Name: "html", Prefix: html.URL + "/"}, {Name: "short", Prefix: short.URL + "/"}, {Name: "github"}}})
	res := c.probe(context.Background(), "/releases/download/v1.2.3/f")
	for _, r := range res {
		if (r.Route.Name == "github") != (r.Speed > 0) {
			t.Fatalf("%s speed %v err %v", r.Route.Name, r.Speed, r.Err)
		}
	}
}

func TestMirrorList(t *testing.T) {
	r := MirrorRoutes([]string{"https://a.example", " https://b.example/ ", ""})
	if len(r) != 3 || r[0].Prefix != "" || r[1].Prefix != "https://a.example/" || r[2].Name != "b.example" {
		t.Fatalf("%v", r)
	}
	for _, d := range DefaultRoutes() {
		if strings.Contains(d.Prefix, "ghfast") {
			t.Fatal("dead mirror still listed")
		}
	}
}
