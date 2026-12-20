package update

import (
	"compress/gzip"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

// Event is one progress step: Stage is probe, route, manifest, download,
// verify or done.
type Event struct {
	Stage   string `json:"stage"`
	Route   string `json:"route,omitempty"`
	Version string `json:"version,omitempty"`
	Done    int64  `json:"done,omitempty"`
	Total   int64  `json:"total,omitempty"`
	Text    string `json:"text,omitempty"`
}

// Config tunes a Client; the zero value talks to the real GitHub.
type Config struct {
	GitHubBase   string // https://github.com/ecouus/Rymesh
	Routes       []Route
	PubKey       ed25519.PublicKey
	CachePath    string // remembers the winning route for 6 hours
	HTTP         *http.Client
	ProbeTimeout time.Duration
	Progress     func(Event)
	Now          func() time.Time
}

// Client downloads verified release files.
type Client struct {
	base         string
	routes       []Route
	pub          ed25519.PublicKey
	cachePath    string
	http         *http.Client
	probeTimeout time.Duration
	progress     func(Event)
	now          func() time.Time

	mu    sync.Mutex
	cache routeCache
}

// New builds a Client, filling in defaults.
func New(cfg Config) *Client {
	c := &Client{base: strings.TrimRight(cfg.GitHubBase, "/"), routes: cfg.Routes, pub: cfg.PubKey,
		cachePath: cfg.CachePath, http: cfg.HTTP, probeTimeout: cfg.ProbeTimeout, progress: cfg.Progress, now: cfg.Now}
	if c.base == "" {
		c.base = "https://github.com/ecouus/Rymesh"
	}
	if len(c.routes) == 0 {
		c.routes = DefaultRoutes()
	}
	if c.pub == nil {
		c.pub = PublicKey()
	}
	if c.http == nil {
		c.http = &http.Client{}
	}
	if c.probeTimeout == 0 {
		c.probeTimeout = probeTimeout
	}
	if c.now == nil {
		c.now = time.Now
	}
	return c
}

func (c *Client) emit(e Event) {
	if c.progress != nil {
		c.progress(e)
	}
}

// Release is a verified release manifest.
type Release struct {
	Version string
	Sums    map[string]string // file name -> SHA-256 hex, signed
	Route   string            // the route the manifest came through
}

func (c *Client) getSmall(ctx context.Context, r Route, path string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", c.url(r, path), nil)
	if err != nil {
		return nil, err
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, maxManifestBytes+1))
	if err != nil {
		return nil, err
	}
	if len(b) > maxManifestBytes {
		return nil, errors.New("manifest too large")
	}
	return b, nil
}

// manifestVia fetches and verifies SHA256SUMS, its signature and the version
// file through one route. path is the release URL directory, e.g.
// "/releases/latest/download/".
func (c *Client) manifestVia(ctx context.Context, r Route, dir string) (*Release, error) {
	sums, err := c.getSmall(ctx, r, dir+SumsName)
	if err != nil {
		return nil, err
	}
	sig, err := c.getSmall(ctx, r, dir+SigName)
	if err != nil {
		return nil, err
	}
	if err := VerifySums(c.pub, sums, sig); err != nil {
		return nil, err
	}
	m, err := ParseSums(sums)
	if err != nil {
		return nil, err
	}
	ver, err := c.getSmall(ctx, r, dir+VersionName)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(ver)
	if m[VersionName] != hex.EncodeToString(sum[:]) {
		return nil, errors.New("version file does not match the signed checksums")
	}
	v := strings.TrimSpace(string(ver))
	if !ValidVersion(v) {
		return nil, fmt.Errorf("bad version %q", v)
	}
	return &Release{Version: v, Sums: m, Route: r.Name}, nil
}

// Latest finds the newest release. All routes are asked at once and the first
// answer whose signature verifies wins, so one dead mirror costs nothing.
// version "" means the latest release, otherwise that exact one.
func (c *Client) Latest(ctx context.Context, version string) (*Release, error) {
	dir := "/releases/latest/download/"
	if version != "" {
		if !ValidVersion(version) {
			return nil, fmt.Errorf("bad version %q", version)
		}
		dir = "/releases/download/v" + version + "/"
	}
	c.emit(Event{Stage: "manifest"})
	ctx, cancel := context.WithTimeout(ctx, manifestTimeout)
	defer cancel()
	type out struct {
		rel *Release
		err error
		r   Route
	}
	ch := make(chan out, len(c.routes))
	for _, r := range c.routes {
		go func() {
			rel, err := c.manifestVia(ctx, r, dir)
			ch <- out{rel, err, r}
		}()
	}
	var errs []string
	for range c.routes {
		o := <-ch
		if o.err == nil {
			if version != "" && o.rel.Version != version {
				errs = append(errs, o.r.Name+": wrong version")
				continue
			}
			c.emit(Event{Stage: "manifest", Version: o.rel.Version, Route: o.r.Name, Text: "ok"})
			return o.rel, nil
		}
		errs = append(errs, o.r.Name+": "+trimErr(o.err))
	}
	return nil, fmt.Errorf("cannot reach any release route (%s)", strings.Join(errs, "; "))
}

// Fetch downloads one release file to dst, verified against the signed sums.
// It tries the best route first and falls back to the next on any failure,
// including a hash mismatch. maxSize bounds the download.
func (c *Client) Fetch(ctx context.Context, rel *Release, name, dst string, maxSize int64) (route string, err error) {
	want, ok := rel.Sums[name]
	if !ok {
		return "", fmt.Errorf("%s is not part of release %s", name, rel.Version)
	}
	path := "/releases/download/v" + rel.Version + "/" + name
	order := c.plan(ctx, path)
	var errs []string
	for i, r := range order {
		if ctx.Err() != nil {
			break
		}
		c.emit(Event{Stage: "download", Route: r.Name, Version: rel.Version})
		err := c.fetchVia(ctx, r, path, dst, want, maxSize)
		if err == nil {
			c.rememberRoute(r.Name)
			c.emit(Event{Stage: "verify", Route: r.Name, Text: "ok"})
			return r.Name, nil
		}
		errs = append(errs, r.Name+": "+trimErr(err))
		if i == 0 {
			c.forgetRoute() // the remembered / best route just failed
		}
		c.emit(Event{Stage: "retry", Route: r.Name, Text: trimErr(err)})
	}
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	return "", fmt.Errorf("download failed on every route (%s)", strings.Join(errs, "; "))
}

type stallReader struct {
	r      io.Reader
	cancel context.CancelFunc
	t      *time.Timer
}

func (s *stallReader) Read(p []byte) (int, error) {
	n, err := s.r.Read(p)
	if n > 0 {
		s.t.Reset(stallTimeout)
	}
	return n, err
}

func (c *Client) fetchVia(ctx context.Context, r Route, path, dst, wantHex string, maxSize int64) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	timer := time.AfterFunc(stallTimeout, cancel) // no progress for a while
	defer timer.Stop()
	req, err := http.NewRequestWithContext(ctx, "GET", c.url(r, path), nil)
	if err != nil {
		return err
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	if resp.ContentLength > maxSize {
		return errors.New("file is larger than allowed")
	}
	tmp := dst + ".part"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	h := sha256.New()
	var done int64
	last := time.Now()
	src := &stallReader{r: resp.Body, cancel: cancel, t: timer}
	buf := make([]byte, 64<<10)
	for {
		n, rerr := src.Read(buf)
		if n > 0 {
			done += int64(n)
			if done > maxSize {
				f.Close()
				os.Remove(tmp)
				return errors.New("file is larger than allowed")
			}
			h.Write(buf[:n])
			if _, err := f.Write(buf[:n]); err != nil {
				f.Close()
				os.Remove(tmp)
				return err
			}
			if time.Since(last) > 250*time.Millisecond {
				last = time.Now()
				c.emit(Event{Stage: "download", Route: r.Name, Done: done, Total: resp.ContentLength})
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			f.Close()
			os.Remove(tmp)
			return rerr
		}
	}
	if err := f.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	c.emit(Event{Stage: "download", Route: r.Name, Done: done, Total: done})
	if hex.EncodeToString(h.Sum(nil)) != wantHex {
		os.Remove(tmp)
		return errors.New("checksum mismatch")
	}
	return os.Rename(tmp, dst)
}

// Gunzip unpacks src into dst, refusing more than max bytes.
func Gunzip(src, dst string, max int64) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	zr, err := gzip.NewReader(in)
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o755)
	if err != nil {
		return err
	}
	n, err := io.Copy(out, io.LimitReader(zr, max+1))
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err == nil && n > max {
		err = errors.New("unpacked file is larger than allowed")
	}
	if err != nil {
		os.Remove(dst)
	}
	return err
}
