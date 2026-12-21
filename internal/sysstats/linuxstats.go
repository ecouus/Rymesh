// Adapted from herdr-powertools machine-stats (Apache-2.0), modified.
// See NOTICE and third_party/licenses/herdr-powertools-APACHE-2.0.txt.

package sysstats

import (
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

type cpuTimes struct{ total, idle uint64 }

// parseProcStat reads the "cpu" and "cpuN" lines of /proc/stat.
func parseProcStat(text string) map[string]cpuTimes {
	out := map[string]cpuTimes{}
	for _, line := range strings.Split(text, "\n") {
		f := strings.Fields(line)
		if len(f) < 5 || !strings.HasPrefix(f[0], "cpu") {
			continue
		}
		var total, idle uint64
		for i, v := range f[1:] {
			n, err := strconv.ParseUint(v, 10, 64)
			if err != nil {
				continue
			}
			if i < 8 { // user nice system idle iowait irq softirq steal
				total += n
			}
			if i == 3 || i == 4 {
				idle += n
			}
		}
		out[f[0]] = cpuTimes{total: total, idle: idle}
	}
	return out
}

func busyPercent(prev, cur cpuTimes) (float64, bool) {
	if cur.total <= prev.total || cur.idle < prev.idle {
		return 0, false
	}
	dt := float64(cur.total - prev.total)
	di := float64(cur.idle - prev.idle)
	return clampPct(100 * (dt - di) / dt), true
}

// cpuPercents turns two /proc/stat readings into the whole-CPU load and each
// core's load (ordered by core number).
func cpuPercents(prev, cur map[string]cpuTimes) (total *float64, cores []float64) {
	if p, ok := prev["cpu"]; ok {
		if v, ok := busyPercent(p, cur["cpu"]); ok {
			total = ptr(v)
		}
	}
	var names []string
	for k := range cur {
		if k != "cpu" {
			names = append(names, k)
		}
	}
	sort.Slice(names, func(i, j int) bool {
		a, _ := strconv.Atoi(strings.TrimPrefix(names[i], "cpu"))
		b, _ := strconv.Atoi(strings.TrimPrefix(names[j], "cpu"))
		return a < b
	})
	for _, k := range names {
		p, ok := prev[k]
		if !ok {
			continue
		}
		v, ok := busyPercent(p, cur[k])
		if !ok {
			v = 0
		}
		cores = append(cores, v)
	}
	return
}

// parseMeminfo: memory is MemTotal-MemAvailable (what programs cannot get
// back without swapping), not "free".
func parseMeminfo(text string) (mem, swap *Mem) {
	kv := map[string]uint64{}
	for _, line := range strings.Split(text, "\n") {
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		f := strings.Fields(v)
		if len(f) == 0 {
			continue
		}
		n, err := strconv.ParseUint(f[0], 10, 64)
		if err != nil {
			continue
		}
		kv[k] = n * 1024
	}
	if t, ok := kv["MemTotal"]; ok && t > 0 {
		if a, ok := kv["MemAvailable"]; ok && a <= t {
			mem = memOf(t-a, t)
		}
	}
	if t := kv["SwapTotal"]; t > 0 {
		f := kv["SwapFree"]
		if f > t {
			f = t
		}
		swap = memOf(t-f, t)
	}
	return
}

func parseUptime(text string) *int64 {
	f := strings.Fields(text)
	if len(f) == 0 {
		return nil
	}
	v, err := strconv.ParseFloat(f[0], 64)
	if err != nil || v < 0 {
		return nil
	}
	return ptr(int64(v))
}

func parseCPUName(text string) string {
	for _, line := range strings.Split(text, "\n") {
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		if k == "model name" || k == "Model" || k == "Hardware" {
			return strings.Join(strings.Fields(v), " ")
		}
	}
	return ""
}

var mountEscapes = strings.NewReplacer(`\040`, " ", `\011`, "\t", `\012`, "\n", `\134`, `\`)

// parseMounts picks the local disks of /proc/mounts: block devices only (no
// network or pseudo file system, which could hang), no loop devices (snaps),
// nothing under /boot, each device once. The last mount on a path wins. Asked
// for sizes one by one, with a timeout, never with a plain `df`.
func parseMounts(text string) []mountPt {
	type ent struct{ dev, path string }
	var order []string
	at := map[string]ent{}
	for _, line := range strings.Split(text, "\n") {
		f := strings.Fields(line)
		if len(f) < 3 {
			continue
		}
		path := mountEscapes.Replace(f[1])
		if _, ok := at[path]; !ok {
			order = append(order, path)
		}
		at[path] = ent{dev: f[0], path: path}
	}
	var out []mountPt
	seen := map[string]bool{}
	for _, p := range order {
		e := at[p]
		if !strings.HasPrefix(e.dev, "/dev/") || strings.HasPrefix(e.dev, "/dev/loop") || strings.HasPrefix(e.dev, "/dev/ram") {
			continue
		}
		if p == "/boot" || strings.HasPrefix(p, "/boot/") {
			continue
		}
		if seen[e.dev] {
			continue
		}
		seen[e.dev] = true
		out = append(out, mountPt{Path: p, Show: p})
	}
	return out
}

func optFloat(s string) *float64 {
	s = strings.TrimSpace(s)
	if s == "" || strings.ContainsAny(s, "[]") || strings.EqualFold(s, "N/A") {
		return nil
	}
	v, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return nil
	}
	return &v
}

func mibToBytes(p *float64) *uint64 {
	if p == nil || *p < 0 {
		return nil
	}
	return ptr(uint64(*p) << 20)
}

// parseNvidiaSmi reads `--query-gpu=utilization.gpu,temperature.gpu,
// power.draw,name,clocks.gr,memory.used,memory.total --format=csv,noheader,nounits`,
// one GPU a line.
func parseNvidiaSmi(text string) []GPU {
	var out []GPU
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		f := strings.Split(line, ",")
		if len(f) < 7 {
			continue
		}
		// The name is the 4th field and may itself hold a comma: the others
		// are counted from the ends.
		n := len(f)
		name := strings.TrimSpace(strings.Join(f[3:n-3], ","))
		g := GPU{
			Name:      name,
			Percent:   optFloat(f[0]),
			TempC:     optFloat(f[1]),
			PowerW:    optFloat(f[2]),
			MHz:       optFloat(f[n-3]),
			VramUsed:  mibToBytes(optFloat(f[n-2])),
			VramTotal: mibToBytes(optFloat(f[n-1])),
		}
		if g.Percent != nil {
			g.Percent = ptr(clampPct(*g.Percent))
		}
		out = append(out, g)
	}
	return out
}

func readFile(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return string(b)
}

func milliC(p string) *float64 {
	v, err := strconv.ParseFloat(strings.TrimSpace(readFile(p)), 64)
	if err != nil || v <= 0 {
		return nil
	}
	return ptr(round1(v / 1000))
}

// cpuTemp: the CPU sensor of hwmon, else the first thermal zone.
func cpuTemp() *float64 {
	hw, _ := filepath.Glob("/sys/class/hwmon/hwmon*")
	for _, h := range hw {
		switch strings.TrimSpace(readFile(filepath.Join(h, "name"))) {
		case "coretemp", "k10temp", "zenpower", "cpu_thermal", "soc_thermal":
			if v := milliC(filepath.Join(h, "temp1_input")); v != nil {
				return v
			}
		}
	}
	return milliC("/sys/class/thermal/thermal_zone0/temp")
}

func (c *Collector) collectLinux(s *Snapshot) {
	cpu := &CPU{}
	s.CPU = cpu
	if !c.nameDone {
		c.cpuName = parseCPUName(readFile("/proc/cpuinfo"))
		c.nameDone = true
	}
	cpu.Name = c.cpuName
	cur := parseProcStat(readFile("/proc/stat"))
	prev := c.prevStat
	if prev == nil {
		// The first reading of a run: a load needs two points in time.
		prev = cur
		time.Sleep(400 * time.Millisecond)
		cur = parseProcStat(readFile("/proc/stat"))
	}
	c.prevStat = cur
	cpu.Percent, cpu.Cores = cpuPercents(prev, cur)
	cpu.TempC = cpuTemp()
	s.Mem, s.Swap = parseMeminfo(readFile("/proc/meminfo"))
	s.Uptime = parseUptime(readFile("/proc/uptime"))
	s.Disks = disksFor(parseMounts(readFile("/proc/mounts")))
	s.GPUs = collectNvidia()
	if cpu.Percent == nil && s.Mem == nil {
		s.Supported = false
		s.Error = "unreadable"
	}
}

func collectNvidia() []GPU {
	out := run(3*time.Second, "nvidia-smi",
		"--query-gpu=utilization.gpu,temperature.gpu,power.draw,name,clocks.gr,memory.used,memory.total",
		"--format=csv,noheader,nounits")
	return parseNvidiaSmi(out)
}
