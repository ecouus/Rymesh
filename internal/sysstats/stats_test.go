package sysstats

import (
	"context"
	"sync/atomic"
	"testing"
	"time"
)

func approx(t *testing.T, name string, got *float64, want float64) {
	t.Helper()
	if got == nil || *got < want-0.06 || *got > want+0.06 {
		t.Errorf("%s = %v, want %v", name, got, want)
	}
}

const procStat1 = `cpu  1000 0 500 8000 100 0 0 0 0 0
cpu0 500 0 250 4000 50 0 0 0 0 0
cpu1 500 0 250 4000 50 0 0 0 0 0
intr 12345
`
const procStat2 = `cpu  1300 0 600 8100 100 0 0 0 0 0
cpu0 600 0 300 4020 50 0 0 0 0 0
cpu1 700 0 300 4080 50 0 0 0 0 0
intr 12999
`

func TestLinuxCPU(t *testing.T) {
	total, cores := cpuPercents(parseProcStat(procStat1), parseProcStat(procStat2))
	// total delta 500, idle delta 100: 80 percent busy.
	approx(t, "total", total, 80)
	if len(cores) != 2 {
		t.Fatalf("cores = %v", cores)
	}
	if cores[0] < 88 || cores[0] > 88.3 || cores[1] < 75.7 || cores[1] > 75.9 {
		t.Errorf("cores = %v", cores)
	}
	// No time passed: unknown, not zero.
	if v, _ := cpuPercents(parseProcStat(procStat1), parseProcStat(procStat1)); v != nil {
		t.Errorf("same reading gave %v", *v)
	}
}

func TestLinuxMeminfo(t *testing.T) {
	mem, swap := parseMeminfo(`MemTotal:       16000000 kB
MemFree:         1000000 kB
MemAvailable:    4000000 kB
SwapTotal:       2000000 kB
SwapFree:        1500000 kB
`)
	if mem == nil || mem.Total != 16000000*1024 || mem.Used != 12000000*1024 || mem.Percent != 75 {
		t.Errorf("mem = %+v", mem)
	}
	if swap == nil || swap.Used != 500000*1024 || swap.Percent != 25 {
		t.Errorf("swap = %+v", swap)
	}
	mem, swap = parseMeminfo("MemTotal: 100 kB\nSwapTotal: 0 kB\n")
	if mem != nil || swap != nil {
		t.Errorf("no MemAvailable / no swap must be nil: %+v %+v", mem, swap)
	}
}

func TestLinuxUptimeAndName(t *testing.T) {
	if u := parseUptime("12345.67 99999.00\n"); u == nil || *u != 12345 {
		t.Errorf("uptime = %v", u)
	}
	if parseUptime("") != nil {
		t.Error("empty uptime must be nil")
	}
	if n := parseCPUName("processor : 0\nmodel name\t: AMD  EPYC 7B13\n"); n != "AMD EPYC 7B13" {
		t.Errorf("name = %q", n)
	}
}

func TestLinuxMounts(t *testing.T) {
	got := parseMounts(`sysfs /sys sysfs rw 0 0
/dev/nvme0n1p2 / ext4 rw 0 0
/dev/nvme0n1p1 /boot/efi vfat rw 0 0
/dev/loop3 /snap/core/1 squashfs ro 0 0
server:/export /mnt/nfs nfs rw 0 0
//nas/share /mnt/cifs cifs rw 0 0
/dev/sdb1 /mnt/my\040disk ext4 rw 0 0
/dev/sdb1 /mnt/again ext4 rw 0 0
tmpfs /run tmpfs rw 0 0
`)
	if len(got) != 2 || got[0].Path != "/" || got[1].Path != "/mnt/my disk" {
		t.Errorf("mounts = %+v", got)
	}
}

func TestNvidiaSmi(t *testing.T) {
	gpus := parseNvidiaSmi("92, 71, 310.50, NVIDIA GeForce RTX 4090, 2520, 20480, 24564\n0, 40, [N/A], Tesla T4, 300, 0, 15360\n")
	if len(gpus) != 2 {
		t.Fatalf("gpus = %+v", gpus)
	}
	g := gpus[0]
	approx(t, "util", g.Percent, 92)
	approx(t, "temp", g.TempC, 71)
	approx(t, "power", g.PowerW, 310.5)
	if g.Name != "NVIDIA GeForce RTX 4090" || g.VramUsed == nil || *g.VramUsed != 20480<<20 || *g.VramTotal != 24564<<20 {
		t.Errorf("gpu0 = %+v", g)
	}
	if gpus[1].PowerW != nil {
		t.Error("[N/A] power must be nil, not 0")
	}
	if parseNvidiaSmi("garbage\n") != nil {
		t.Error("bad line must be skipped")
	}
}

const vmstat = `Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                     4931.
Pages active:                                 196939.
Pages inactive:                               195318.
Pages wired down:                             204044.
Pages occupied by compressor:                 406368.
`

func TestMacMemory(t *testing.T) {
	m := parseVMStat(vmstat, 16<<30)
	want := uint64(196939+204044+406368) * 16384
	if m == nil || m.Used != want || m.Total != 16<<30 {
		t.Errorf("mem = %+v want used %d", m, want)
	}
	if parseVMStat("nothing", 16<<30) != nil || parseVMStat(vmstat, 0) != nil {
		t.Error("unknown must be nil")
	}
	s := parseSwapUsage("total = 4096.00M  used = 3612.50M  free = 483.50M  (encrypted)\n")
	if s == nil || s.Total != 4096<<20 || s.Used != uint64(3612.5*(1<<20)) {
		t.Errorf("swap = %+v", s)
	}
	if parseSwapUsage("total = 0.00M  used = 0.00M  free = 0.00M") != nil {
		t.Error("no swap must be nil")
	}
}

func TestMacCPUGPUBoot(t *testing.T) {
	approx(t, "iostat", parseIostatCPU("      cpu    load average\n us sy id   1m   5m   15m\n  5  3 92  1.53 1.88 1.82\n  2  2 96  1.53 1.88 1.82\n"), 4)
	if parseIostatCPU("") != nil {
		t.Error("empty iostat must be nil")
	}
	approx(t, "ioreg", parseIoregGPU(`"PerformanceStatistics" = {"Tiler Utilization %"=31,"Renderer Utilization %"=30,"Device Utilization %"=47,"x"=1}`), 47)
	if parseIoregGPU("none") != nil {
		t.Error("no gpu must be nil")
	}
	now := time.Unix(1700000000+3600, 0)
	if u := parseBootTime("{ sec = 1700000000, usec = 123 } Tue Nov 14 2023\n", now); u == nil || *u != 3600 {
		t.Errorf("uptime = %v", u)
	}
}

func TestMacMounts(t *testing.T) {
	got := parseMacMounts(`/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)
devfs on /dev (devfs, local, nobrowse)
/dev/disk3s6 on /System/Volumes/VM (apfs, local, noexec, journaled, noatime, nobrowse)
/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse, protect, root data)
/dev/disk5s1 on /Volumes/Backup (Old) (apfs, local, journaled)
/dev/disk3s7 on /Volumes/Same Container (apfs, local, journaled)
/dev/disk6s1 on /Volumes/USB (msdos, local, nodev, nosuid)
//user@nas/share on /Volumes/share (smbfs, nodev, nosuid, mounted by user)
map auto_home on /System/Volumes/Data/home (autofs, automounted, nobrowse)
`)
	var paths []string
	for _, m := range got {
		paths = append(paths, m.Path+"="+m.Show)
	}
	want := []string{"/System/Volumes/Data=/", "/Volumes/Backup (Old)=/Volumes/Backup (Old)", "/Volumes/USB=/Volumes/USB"}
	if len(paths) != len(want) {
		t.Fatalf("mounts = %v", paths)
	}
	for i := range want {
		if paths[i] != want[i] {
			t.Errorf("mounts = %v", paths)
		}
	}
}

func TestMacmon(t *testing.T) {
	m := parseMacmon(`{"temp":{"cpu_temp_avg":52.5,"gpu_temp_avg":48.0},"memory":{"ram_total":17179869184,"ram_usage":9000000000,"swap_total":0,"swap_usage":0},"cpu_usage_pct":0.34,"gpu_usage":[1200,0.5],"cpu_power":3.2,"gpu_power":0.4,"all_power":4.1,"cpu_tiers":[{"label":"P","cores":[{"scaled_ratio":0.5},{"active_ratio":0.25}]},{"label":"E","cores":[{"scaled_ratio":0.1}]}]}` + "\nextra")
	if m == nil {
		t.Fatal("nil")
	}
	approx(t, "cpu", m.CPUUsagePct, 0.34)
	approx(t, "temp", m.Temp.CPU, 52.5)
	if c := m.cores(); len(c) != 3 || c[0] != 50 || c[1] != 25 || c[2] != 10 {
		t.Errorf("cores = %v", c)
	}
	if parseMacmon("") != nil || parseMacmon("{cut") != nil {
		t.Error("bad macmon must be nil")
	}
}

func TestSamplerOnDemand(t *testing.T) {
	var n atomic.Int32
	s := &Sampler{Interval: 20 * time.Millisecond, Idle: 100 * time.Millisecond}
	s.collect = func() Snapshot { n.Add(1); return Snapshot{Time: time.Now().UnixMilli(), Supported: true} }
	if s.Running() {
		t.Fatal("must not run before the first request")
	}
	snap := s.Latest(context.Background())
	if !snap.Supported || !s.Running() {
		t.Fatalf("snap %+v running %v", snap, s.Running())
	}
	time.Sleep(60 * time.Millisecond)
	if n.Load() < 2 {
		t.Errorf("sampled %d times, want repeated sampling", n.Load())
	}
	time.Sleep(400 * time.Millisecond)
	if s.Running() {
		t.Error("must stop after idle")
	}
	after := n.Load()
	time.Sleep(100 * time.Millisecond)
	if n.Load() != after {
		t.Error("sampling continued after stop")
	}
	if !s.Latest(context.Background()).Supported || !s.Running() {
		t.Error("must restart on a new request")
	}
}

func TestCollectHere(t *testing.T) {
	var c Collector
	s := c.Collect()
	if s.OS == "" || s.Time == 0 {
		t.Errorf("snapshot = %+v", s)
	}
}

func TestDiskPercentMatchesDf(t *testing.T) {
	// 3090x2 root: df says 325870481408 used, 629402939392 available, 35%.
	got := diskPercent(325870481408, 629402939392)
	if got < 34.0 || got > 34.2 {
		t.Fatalf("diskPercent = %v, want about 34.1 (df rounds up to 35%%)", got)
	}
	if diskPercent(0, 0) != 0 {
		t.Fatal("empty disk should be 0")
	}
}
