// Package sysstats reads live hardware numbers (CPU, memory, disks, GPU,
// uptime, temperature, power) of the machine it runs on, for the chat screen's
// status card. It reads hardware counters only: no model provider, no login
// file, no credential variable.
//
// The collection logic is adapted from herdr-powertools' machine-stats mod
// (Apache-2.0, Copyright 2026 Stefano Ginella), modified: ported from sh to Go,
// see NOTICE and third_party/licenses/.
package sysstats

import (
	"context"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

// Snapshot is one reading. A value the machine cannot tell is nil / absent,
// never a made-up zero.
type Snapshot struct {
	Time      int64  `json:"time"` // unix milliseconds
	OS        string `json:"os"`
	Hostname  string `json:"hostname,omitempty"`
	Supported bool   `json:"supported"`
	Error     string `json:"error,omitempty"`

	CPU    *CPU     `json:"cpu,omitempty"`
	Mem    *Mem     `json:"mem,omitempty"`
	Swap   *Mem     `json:"swap,omitempty"`
	Disks  []Disk   `json:"disks,omitempty"`
	GPUs   []GPU    `json:"gpus,omitempty"`
	Uptime *int64   `json:"uptime,omitempty"`  // seconds
	PowerW *float64 `json:"power_w,omitempty"` // whole machine / chip, when known
}

type CPU struct {
	Name    string    `json:"name,omitempty"`
	Percent *float64  `json:"percent,omitempty"`
	Cores   []float64 `json:"cores,omitempty"`
	TempC   *float64  `json:"temp_c,omitempty"`
	PowerW  *float64  `json:"power_w,omitempty"`
}

type Mem struct {
	Used    uint64  `json:"used"` // bytes
	Total   uint64  `json:"total"`
	Percent float64 `json:"percent"`
}

type Disk struct {
	Path    string  `json:"path"`
	Used    uint64  `json:"used"`
	Total   uint64  `json:"total"`
	Percent float64 `json:"percent"`
}

type GPU struct {
	Name      string   `json:"name,omitempty"`
	Percent   *float64 `json:"percent,omitempty"`
	TempC     *float64 `json:"temp_c,omitempty"`
	PowerW    *float64 `json:"power_w,omitempty"`
	MHz       *float64 `json:"mhz,omitempty"`
	VramUsed  *uint64  `json:"vram_used,omitempty"`
	VramTotal *uint64  `json:"vram_total,omitempty"`
}

func round1(v float64) float64 { return math.Round(v*10) / 10 }

func clampPct(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 100 {
		return 100
	}
	return round1(v)
}

func ptr[T any](v T) *T { return &v }

func memOf(used, total uint64) *Mem {
	if total == 0 {
		return nil
	}
	if used > total {
		used = total
	}
	return &Mem{Used: used, Total: total, Percent: clampPct(100 * float64(used) / float64(total))}
}

// extraDirs are searched after PATH: a console started from a launcher often
// lacks the Homebrew directories.
var extraDirs = []string{"/opt/homebrew/bin", "/usr/local/bin", "/usr/sbin", "/sbin", "/usr/bin", "/bin"}

func findBin(name string) string {
	if p, err := exec.LookPath(name); err == nil {
		return p
	}
	for _, d := range extraDirs {
		p := filepath.Join(d, name)
		if st, err := os.Stat(p); err == nil && !st.IsDir() && st.Mode()&0o111 != 0 {
			return p
		}
	}
	return ""
}

// run executes a program with a hard timeout. It returns "" when the program
// is missing, fails or times out.
func run(timeout time.Duration, name string, args ...string) string {
	bin := findBin(name)
	if bin == "" {
		return ""
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, bin, args...).Output()
	if err != nil && len(out) == 0 {
		return ""
	}
	return string(out)
}

// statfsTimeout asks the kernel for a mount's sizes, giving up after a short
// time so a hung mount never blocks a reading.
func statfsTimeout(path string, timeout time.Duration) (total, used, avail uint64, ok bool) {
	type res struct {
		t, u, a uint64
		ok      bool
	}
	ch := make(chan res, 1)
	go func() {
		t, u, a, ok := statfs(path)
		ch <- res{t, u, a, ok}
	}()
	select {
	case r := <-ch:
		return r.t, r.u, r.a, r.ok
	case <-time.After(timeout):
		return 0, 0, 0, false
	}
}

// mountPt is a folder a disk is mounted on; Show is the name given to the
// user (the macOS data volume is shown as "/").
type mountPt struct{ Path, Show string }

func disksFor(mounts []mountPt) []Disk {
	var out []Disk
	for _, m := range mounts {
		total, used, avail, ok := statfsTimeout(m.Path, 1500*time.Millisecond)
		if !ok || total == 0 || used+avail == 0 {
			continue
		}
		out = append(out, Disk{Path: m.Show, Used: used, Total: total, Percent: diskPercent(used, avail)})
	}
	return out
}

// diskPercent is df's "Use%": space in use out of what users can have, so a
// disk whose free space is all kept for root shows as full.
func diskPercent(used, avail uint64) float64 {
	if used+avail == 0 {
		return 0
	}
	return clampPct(100 * float64(used) / float64(used+avail))
}

// Collector produces snapshots. It keeps what a delta needs between readings.
type Collector struct {
	mu       sync.Mutex
	prevStat map[string]cpuTimes // Linux /proc/stat
	cpuName  string
	nameDone bool
}

// Collect takes one reading of this machine.
func (c *Collector) Collect() Snapshot {
	c.mu.Lock()
	defer c.mu.Unlock()
	s := Snapshot{Time: time.Now().UnixMilli(), OS: runtime.GOOS}
	s.Hostname, _ = os.Hostname()
	switch runtime.GOOS {
	case "linux":
		s.Supported = true
		c.collectLinux(&s)
	case "darwin":
		s.Supported = true
		c.collectMac(&s)
	default:
		s.Error = "unsupported"
	}
	return s
}

// Sampler samples in the background only while somebody asks: it starts on
// the first request and stops after idle time without one.
type Sampler struct {
	Interval time.Duration // between readings (default 2s)
	Idle     time.Duration // stop after this long without a request (default 20s)

	mu      sync.Mutex
	col     Collector
	latest  *Snapshot
	running bool
	lastReq time.Time
	ready   chan struct{} // closed when the first reading of a run is in
	collect func() Snapshot
}

func (s *Sampler) interval() time.Duration {
	if s.Interval > 0 {
		return s.Interval
	}
	return 2 * time.Second
}

func (s *Sampler) idle() time.Duration {
	if s.Idle > 0 {
		return s.Idle
	}
	return 20 * time.Second
}

// Running reports whether the background loop is active.
func (s *Sampler) Running() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.running
}

// Latest returns the newest reading, starting the background loop if it is
// not running, and waits (briefly) for the first reading of a run.
func (s *Sampler) Latest(ctx context.Context) Snapshot {
	s.mu.Lock()
	s.lastReq = time.Now()
	if !s.running {
		s.running = true
		s.latest = nil
		s.ready = make(chan struct{})
		go s.loop(s.ready)
	}
	ready := s.ready
	s.mu.Unlock()
	select {
	case <-ready:
	case <-ctx.Done():
	case <-time.After(8 * time.Second):
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.latest != nil {
		return *s.latest
	}
	return Snapshot{Time: time.Now().UnixMilli(), OS: runtime.GOOS, Error: "no reading yet"}
}

func (s *Sampler) loop(ready chan struct{}) {
	collect := s.collect
	if collect == nil {
		collect = s.col.Collect
	}
	first := true
	for {
		snap := collect()
		s.mu.Lock()
		s.latest = &snap
		s.mu.Unlock()
		if first {
			close(ready)
			first = false
		}
		time.Sleep(s.interval())
		s.mu.Lock()
		if time.Since(s.lastReq) > s.idle() {
			s.running = false
			s.mu.Unlock()
			return
		}
		s.mu.Unlock()
	}
}

func trimSpace(s string) string { return strings.TrimSpace(s) }
