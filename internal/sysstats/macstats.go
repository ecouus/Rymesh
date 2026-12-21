// Adapted from herdr-powertools machine-stats (Apache-2.0), modified.
// See NOTICE and third_party/licenses/herdr-powertools-APACHE-2.0.txt.

package sysstats

import (
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

var vmPageSize = regexp.MustCompile(`page size of (\d+) bytes`)

// parseVMStat: memory in use is active + wired + compressor pages, the same
// split the herdr mod uses. memTotal comes from `sysctl hw.memsize`.
func parseVMStat(text string, memTotal uint64) *Mem {
	ps := uint64(4096)
	if m := vmPageSize.FindStringSubmatch(text); m != nil {
		if v, err := strconv.ParseUint(m[1], 10, 64); err == nil && v > 0 {
			ps = v
		}
	}
	pages := func(label string) (uint64, bool) {
		for _, line := range strings.Split(text, "\n") {
			if strings.HasPrefix(line, label+":") {
				v := strings.TrimSuffix(strings.TrimSpace(strings.TrimPrefix(line, label+":")), ".")
				n, err := strconv.ParseUint(v, 10, 64)
				return n, err == nil
			}
		}
		return 0, false
	}
	a, ok1 := pages("Pages active")
	w, ok2 := pages("Pages wired down")
	c, _ := pages("Pages occupied by compressor")
	if !ok1 || !ok2 || memTotal == 0 {
		return nil
	}
	return memOf((a+w+c)*ps, memTotal)
}

var swapRe = regexp.MustCompile(`total = ([\d.]+)M\s+used = ([\d.]+)M`)

// parseSwapUsage reads `sysctl -n vm.swapusage`.
func parseSwapUsage(text string) *Mem {
	m := swapRe.FindStringSubmatch(text)
	if m == nil {
		return nil
	}
	t, _ := strconv.ParseFloat(m[1], 64)
	u, _ := strconv.ParseFloat(m[2], 64)
	if t <= 0 {
		return nil
	}
	return memOf(uint64(u*(1<<20)), uint64(t*(1<<20)))
}

// parseIostatCPU reads `iostat -n 0 -c 2 -w 1`: the last line holds user,
// system, idle; the load is user+system (the first line is the average since
// boot and is ignored).
func parseIostatCPU(text string) *float64 {
	var last []string
	for _, line := range strings.Split(text, "\n") {
		f := strings.Fields(line)
		if len(f) < 3 {
			continue
		}
		ok := true
		for _, v := range f[:3] {
			if _, err := strconv.ParseFloat(v, 64); err != nil {
				ok = false
			}
		}
		if ok {
			last = f
		}
	}
	if last == nil {
		return nil
	}
	us, _ := strconv.ParseFloat(last[0], 64)
	sy, _ := strconv.ParseFloat(last[1], 64)
	return ptr(clampPct(us + sy))
}

var ioregUtil = regexp.MustCompile(`"Device Utilization %"=(\d+)`)

func parseIoregGPU(text string) *float64 {
	m := ioregUtil.FindStringSubmatch(text)
	if m == nil {
		return nil
	}
	v, _ := strconv.ParseFloat(m[1], 64)
	return ptr(clampPct(v))
}

var bootRe = regexp.MustCompile(`sec = (\d+)`)

// parseBootTime reads `sysctl -n kern.boottime` and returns uptime seconds.
func parseBootTime(text string, now time.Time) *int64 {
	m := bootRe.FindStringSubmatch(text)
	if m == nil {
		return nil
	}
	sec, _ := strconv.ParseInt(m[1], 10, 64)
	if sec <= 0 || now.Unix() < sec {
		return nil
	}
	return ptr(now.Unix() - sec)
}

var macMountRe = regexp.MustCompile(`^(\S+) on (.+) \(([^()]*)\)$`)
var apfsSlice = regexp.MustCompile(`s\d+(s\d+)?$`)

// parseMacMounts picks local volumes from `mount`: the data volume (shown as
// "/") and each /dev disk under /Volumes. APFS volumes of one container share
// its space, so one stands for it. Network shares are never asked (a share
// that stopped answering would block).
func parseMacMounts(text string) []mountPt {
	const data = "/System/Volumes/Data"
	type ent struct{ dev, opts string }
	var order []string
	at := map[string]ent{}
	for _, line := range strings.Split(text, "\n") {
		m := macMountRe.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		if _, ok := at[m[2]]; !ok {
			order = append(order, m[2])
		}
		at[m[2]] = ent{dev: m[1], opts: "," + strings.ReplaceAll(m[3], " ", "") + ","}
	}
	key := func(e ent) string {
		d := strings.TrimPrefix(e.dev, "/dev/")
		if strings.HasPrefix(e.opts, ",apfs,") {
			d = apfsSlice.ReplaceAllString(d, "")
		}
		return d
	}
	local := func(p string) (ent, bool) {
		e, ok := at[p]
		if !ok || !strings.HasPrefix(e.dev, "/dev/") || !strings.Contains(e.opts, ",local,") {
			return ent{}, false
		}
		return e, true
	}
	var out []mountPt
	seen := map[string]bool{}
	root := "/"
	if _, ok := local(data); ok {
		root = data
	}
	if e, ok := local(root); ok {
		seen[key(e)] = true
	}
	out = append(out, mountPt{Path: root, Show: "/"})
	for _, p := range order {
		if !strings.HasPrefix(p, "/Volumes/") {
			continue
		}
		e, ok := local(p)
		if !ok || seen[key(e)] {
			continue
		}
		seen[key(e)] = true
		out = append(out, mountPt{Path: p, Show: p})
	}
	return out
}

// macmonSample is what `macmon pipe -s 1` prints (one JSON line).
type macmonSample struct {
	Temp struct {
		CPU *float64 `json:"cpu_temp_avg"`
		GPU *float64 `json:"gpu_temp_avg"`
	} `json:"temp"`
	Memory struct {
		RAMTotal  uint64 `json:"ram_total"`
		RAMUsage  uint64 `json:"ram_usage"`
		SwapTotal uint64 `json:"swap_total"`
		SwapUsage uint64 `json:"swap_usage"`
	} `json:"memory"`
	CPUUsagePct *float64     `json:"cpu_usage_pct"` // 0..1
	GPUUsage    []float64    `json:"gpu_usage"`     // [mhz, ratio]
	CPUPower    *float64     `json:"cpu_power"`
	GPUPower    *float64     `json:"gpu_power"`
	AllPower    *float64     `json:"all_power"`
	SysPower    *float64     `json:"sys_power"`
	CPUTiers    []macmonTier `json:"cpu_tiers"`
	PCores      []macmonCore `json:"pcpu_cores"`
	ECores      []macmonCore `json:"ecpu_cores"`
}

type macmonTier struct {
	Label string       `json:"label"`
	Cores []macmonCore `json:"cores"`
}

type macmonCore struct {
	Scaled *float64 `json:"scaled_ratio"`
	Active *float64 `json:"active_ratio"`
}

func (c macmonCore) pct() (float64, bool) {
	switch {
	case c.Scaled != nil:
		return clampPct(*c.Scaled * 100), true
	case c.Active != nil:
		return clampPct(*c.Active * 100), true
	}
	return 0, false
}

func parseMacmon(text string) *macmonSample {
	line := strings.TrimSpace(strings.SplitN(strings.TrimSpace(text), "\n", 2)[0])
	if line == "" {
		return nil
	}
	var m macmonSample
	if json.Unmarshal([]byte(line), &m) != nil {
		return nil
	}
	return &m
}

func (m *macmonSample) cores() []float64 {
	tiers := m.CPUTiers
	if len(tiers) == 0 {
		tiers = []macmonTier{{Label: "P", Cores: m.PCores}, {Label: "E", Cores: m.ECores}}
	}
	var out []float64
	for _, t := range tiers {
		for _, c := range t.Cores {
			if v, ok := c.pct(); ok {
				out = append(out, v)
			}
		}
	}
	return out
}

func hasBin(name string) bool { return findBin(name) != "" }

func (c *Collector) collectMac(s *Snapshot) {
	cpu := &CPU{}
	s.CPU = cpu
	if !c.nameDone {
		c.cpuName = trimSpace(run(2*time.Second, "sysctl", "-n", "machdep.cpu.brand_string"))
		c.nameDone = true
	}
	cpu.Name = c.cpuName

	var wg sync.WaitGroup
	var iostat, ioreg, vm, swap, memsize, boot, mounts, macmonOut string
	job := func(dst *string, d time.Duration, name string, args ...string) {
		wg.Add(1)
		go func() { defer wg.Done(); *dst = run(d, name, args...) }()
	}
	haveMacmon := hasBin("macmon")
	if haveMacmon {
		job(&macmonOut, 4*time.Second, "macmon", "pipe", "-s", "1", "-i", "400")
	} else {
		job(&iostat, 4*time.Second, "iostat", "-n", "0", "-c", "2", "-w", "1")
	}
	job(&ioreg, 3*time.Second, "ioreg", "-r", "-d", "1", "-c", "IOAccelerator")
	job(&vm, 3*time.Second, "vm_stat")
	job(&swap, 2*time.Second, "sysctl", "-n", "vm.swapusage")
	job(&memsize, 2*time.Second, "sysctl", "-n", "hw.memsize")
	job(&boot, 2*time.Second, "sysctl", "-n", "kern.boottime")
	job(&mounts, 3*time.Second, "mount")
	wg.Wait()

	total, _ := strconv.ParseUint(trimSpace(memsize), 10, 64)
	s.Mem = parseVMStat(vm, total)
	s.Swap = parseSwapUsage(swap)
	s.Uptime = parseBootTime(boot, time.Now())
	s.Disks = disksFor(parseMacMounts(mounts))
	cpu.Percent = parseIostatCPU(iostat)
	gpu := GPU{Percent: parseIoregGPU(ioreg)}

	if mm := parseMacmon(macmonOut); mm != nil {
		if mm.CPUUsagePct != nil {
			cpu.Percent = ptr(clampPct(*mm.CPUUsagePct * 100))
		}
		cpu.Cores = mm.cores()
		if len(mm.GPUUsage) == 2 {
			gpu.Percent = ptr(clampPct(mm.GPUUsage[1] * 100))
			if mm.GPUUsage[0] > 0 {
				gpu.MHz = ptr(mm.GPUUsage[0])
			}
		}
		if mm.Memory.RAMTotal > 0 {
			s.Mem = memOf(mm.Memory.RAMUsage, mm.Memory.RAMTotal)
		}
		if mm.Memory.SwapTotal > 0 {
			s.Swap = memOf(mm.Memory.SwapUsage, mm.Memory.SwapTotal)
		}
		cpu.TempC = mm.Temp.CPU
		gpu.TempC = mm.Temp.GPU
		cpu.PowerW = mm.CPUPower
		gpu.PowerW = mm.GPUPower
		if mm.SysPower != nil {
			s.PowerW = mm.SysPower
		} else {
			s.PowerW = mm.AllPower
		}
	}
	if gpu.Percent != nil || gpu.TempC != nil || gpu.PowerW != nil {
		s.GPUs = []GPU{gpu}
	}
	if cpu.Percent == nil && s.Mem == nil {
		s.Supported = false
		s.Error = "unreadable"
	}
}
