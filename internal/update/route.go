package update

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

// Route is one way to reach GitHub: Prefix is put in front of the GitHub URL
// ("" for GitHub itself, "https://gh-proxy.com/" for a mirror).
type Route struct {
	Name   string `json:"name"`
	Prefix string `json:"prefix"`
}

// DefaultMirrors are the public GitHub mirrors, tried after GitHub itself.
// A dead one is swapped here, or at run time with RYMESH_UPDATE_MIRRORS
// (comma-separated prefixes). ghfast.top was dropped: its TLS is broken.
var DefaultMirrors = []string{"https://gh-proxy.com/", "https://gh-proxy.org/"}

// MirrorRoutes turns mirror prefixes into routes, GitHub first.
func MirrorRoutes(prefixes []string) []Route {
	out := []Route{{Name: "github", Prefix: ""}}
	for _, p := range prefixes {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		if !strings.HasSuffix(p, "/") {
			p += "/"
		}
		name := strings.TrimSuffix(strings.TrimPrefix(strings.TrimPrefix(p, "https://"), "http://"), "/")
		out = append(out, Route{Name: name, Prefix: p})
	}
	return out
}

// DefaultRoutes: GitHub first, then the mirrors.
func DefaultRoutes() []Route { return MirrorRoutes(DefaultMirrors) }

const (
	probeBytes       = 256 << 10
	probeTimeout     = 4 * time.Second
	directMinSpeed   = 300 << 10 // bytes/s: direct is fast enough to just use
	mirrorMustBeX    = 1.5       // ...unless a mirror is this much faster
	routeCacheTTL    = 6 * time.Hour
	manifestTimeout  = 20 * time.Second
	stallTimeout     = 20 * time.Second
	maxManifestBytes = 1 << 20
)

type probeResult struct {
	Route Route
	Speed float64 // bytes per second; 0 = failed
	Err   error
}

// probe fetches the first 256 KB of url through every route at once.
func (c *Client) probe(ctx context.Context, path string) []probeResult {
	res := make([]probeResult, len(c.routes))
	var wg sync.WaitGroup
	for i, r := range c.routes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res[i] = probeResult{Route: r}
			pctx, cancel := context.WithTimeout(ctx, c.probeTimeout)
			defer cancel()
			req, err := http.NewRequestWithContext(pctx, "GET", c.url(r, path), nil)
			if err != nil {
				res[i].Err = err
				return
			}
			req.Header.Set("Range", fmt.Sprintf("bytes=0-%d", probeBytes-1))
			start := time.Now()
			resp, err := c.http.Do(req)
			if err != nil {
				res[i].Err = err
				return
			}
			defer resp.Body.Close()
			if resp.StatusCode != 200 && resp.StatusCode != 206 {
				res[i].Err = fmt.Errorf("HTTP %d", resp.StatusCode)
				return
			}
			// Some mirrors answer 200 with a small HTML page instead of the file.
			if ct := strings.ToLower(resp.Header.Get("Content-Type")); strings.Contains(ct, "text/html") {
				res[i].Err = errors.New("got a web page, not the file")
				return
			}
			n, _ := io.Copy(io.Discard, io.LimitReader(resp.Body, probeBytes))
			el := time.Since(start).Seconds()
			need := int64(probeBytes)
			if total := fileSize(resp); resp.StatusCode == 206 && total > 0 && total < need {
				need = total
			}
			if n < need || n <= 0 || el <= 0 {
				res[i].Err = fmt.Errorf("short answer (%d of %d bytes)", n, need)
				return
			}
			res[i].Speed = float64(n) / el
		}()
	}
	wg.Wait()
	return res
}

// rank orders routes best first. GitHub itself wins when it is fast enough
// unless a mirror is clearly faster; routes that failed the probe go last.
func rank(res []probeResult) []Route {
	ok := []probeResult{}
	var bad []Route
	for _, r := range res {
		if r.Speed > 0 {
			ok = append(ok, r)
		} else {
			bad = append(bad, r.Route)
		}
	}
	sort.SliceStable(ok, func(i, j int) bool { return ok[i].Speed > ok[j].Speed })
	if len(ok) > 1 {
		for i, r := range ok {
			if r.Route.Prefix == "" && i > 0 && r.Speed >= directMinSpeed && ok[0].Speed < r.Speed*mirrorMustBeX {
				ok[0], ok[i] = ok[i], ok[0]
				// keep the rest ordered by speed
				rest := ok[1:]
				sort.SliceStable(rest, func(a, b int) bool { return rest[a].Speed > rest[b].Speed })
				break
			}
		}
	}
	var out []Route
	for _, r := range ok {
		out = append(out, r.Route)
	}
	return append(out, bad...)
}

// fileSize is the size of the whole file per Content-Range, 0 if unknown. A
// 200 answer must carry a full probe's worth of bytes: the release files
// are megabytes, so a tiny 200 is an error page whatever its type says.
func fileSize(resp *http.Response) int64 {
	if cr := resp.Header.Get("Content-Range"); cr != "" {
		if i := strings.LastIndex(cr, "/"); i >= 0 {
			var t int64
			if _, err := fmt.Sscan(cr[i+1:], &t); err == nil {
				return t
			}
		}
		return 0
	}
	return 0
}

type routeCache struct {
	Route string    `json:"route"`
	At    time.Time `json:"at"`
}

func (c *Client) cachedRoute() (string, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	rc := c.cache
	if rc.Route == "" && c.cachePath != "" {
		if b, err := os.ReadFile(c.cachePath); err == nil {
			_ = json.Unmarshal(b, &rc)
		}
	}
	if rc.Route == "" || c.now().Sub(rc.At) > routeCacheTTL {
		return "", false
	}
	return rc.Route, true
}

func (c *Client) rememberRoute(name string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.cache = routeCache{Route: name, At: c.now()}
	if c.cachePath != "" {
		b, _ := json.Marshal(c.cache)
		_ = os.WriteFile(c.cachePath, b, 0o600)
	}
}

func (c *Client) forgetRoute() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.cache = routeCache{}
	if c.cachePath != "" {
		_ = os.Remove(c.cachePath)
	}
}

// plan returns the routes to try for path, best first. A route that won in
// the last six hours is tried first without probing; the rest follow in
// their default order. Otherwise all routes are probed.
func (c *Client) plan(ctx context.Context, path string) []Route {
	if name, ok := c.cachedRoute(); ok {
		var out []Route
		for _, r := range c.routes {
			if r.Name == name {
				out = append(out, r)
			}
		}
		if len(out) == 1 {
			for _, r := range c.routes {
				if r.Name != name {
					out = append(out, r)
				}
			}
			c.emit(Event{Stage: "route", Route: name, Text: "cached"})
			return out
		}
	}
	c.emit(Event{Stage: "probe"})
	order := rank(c.probe(ctx, path))
	if len(order) > 0 {
		c.emit(Event{Stage: "route", Route: order[0].Name})
	}
	return order
}

func (c *Client) url(r Route, path string) string {
	return r.Prefix + c.base + path
}

func trimErr(err error) string {
	s := err.Error()
	if i := strings.Index(s, "\":"); i > 0 && strings.HasPrefix(s, "Get \"") {
		return strings.TrimSpace(s[i+2:])
	}
	return s
}
