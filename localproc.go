package console

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"rymesh/internal/sys"
)

const servePIDFile = "serve.pid"

// recordServePID notes this process's pid next to the config for as long as
// it serves, however it was started (a service, `rymesh client`, by hand), and
// returns the cleanup. startDetached's node.pid only exists for processes it
// started itself, which left a hand-started console impossible to stop.
func recordServePID(dir string) func() {
	p := filepath.Join(dir, servePIDFile)
	pid := strconv.Itoa(os.Getpid())
	if os.WriteFile(p, []byte(pid+"\n"), 0o600) != nil {
		return func() {}
	}
	return func() {
		if b, err := os.ReadFile(p); err == nil && strings.TrimSpace(string(b)) == pid {
			_ = os.Remove(p)
		}
	}
}

// listenerPID finds the process listening on a loopback port, 0 if none or
// unknown. lsof exists on macOS and most Linux hosts; ss is the fallback.
func listenerPID(port int) int {
	ps := strconv.Itoa(port)
	if out, err := exec.Command("lsof", "-nP", "-iTCP:"+ps, "-sTCP:LISTEN", "-t").Output(); err == nil {
		for _, f := range strings.Fields(string(out)) {
			if pid, _ := strconv.Atoi(f); pid > 1 {
				return pid
			}
		}
	}
	if out, err := exec.Command("ss", "-ltnpH", "sport = :"+ps).Output(); err == nil {
		if i := strings.Index(string(out), "pid="); i >= 0 {
			rest := string(out)[i+4:]
			if j := strings.IndexAny(rest, ",) "); j > 0 {
				pid, _ := strconv.Atoi(rest[:j])
				return pid
			}
		}
	}
	return 0
}

func terminate(pid int) {
	if pid <= 1 || !sys.ProcessAlive(pid) {
		return
	}
	_ = syscall.Kill(pid, syscall.SIGTERM)
	for i := 0; i < 80 && sys.ProcessAlive(pid); i++ {
		time.Sleep(100 * time.Millisecond)
	}
}

// stopLocalConsole stops the console that serves the config in base however
// it was started: the pid recorded by startDetached, the pid every serve
// records, and finally whoever still listens on the port. Only rymesh
// processes are signalled; agent tasks are separate processes and survive.
func stopLocalConsole(base string, port int) {
	stopDetached(base)
	listener := 0
	if port > 0 && runningBuild(port) != "" {
		listener = listenerPID(port)
	}
	// ps may be missing or forbidden; the process that answers rymesh's own
	// health check on the console's port is certainly rymesh.
	ours := func(pid int) bool { return isRymesh(pid) || (pid > 1 && pid == listener) }
	if b, err := os.ReadFile(filepath.Join(base, servePIDFile)); err == nil {
		if pid, _ := strconv.Atoi(strings.TrimSpace(string(b))); pid > 1 && ours(pid) {
			terminate(pid)
		}
	}
	if listener > 1 && sys.ProcessAlive(listener) && ours(listener) {
		terminate(listener)
	}
}
