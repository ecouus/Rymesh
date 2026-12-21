package group

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// Git worktrees for parallel execution (design §7). Every call is plain git
// on the node; nothing here is a model request.

func git(dir string, args ...string) (string, error) {
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0", "GIT_OPTIONAL_LOCKS=0")
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	done := make(chan error, 1)
	if err := cmd.Start(); err != nil {
		return "", err
	}
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			return strings.TrimSpace(out.String()), fmt.Errorf("git %s: %v: %s", args[0], err, strings.TrimSpace(errb.String()))
		}
	case <-time.After(60 * time.Second):
		_ = cmd.Process.Kill()
		return "", fmt.Errorf("git %s: timed out", args[0])
	}
	return strings.TrimSpace(out.String()), nil
}

// repoTop is the repository root containing dir ("" if dir is not in a work tree).
func repoTop(dir string) string {
	out, err := git(dir, "rev-parse", "--show-toplevel")
	if err != nil {
		return ""
	}
	top, err := filepath.EvalSymlinks(out)
	if err != nil {
		return out
	}
	return top
}

func headSHA(dir string) string {
	out, err := git(dir, "rev-parse", "HEAD")
	if err != nil {
		return ""
	}
	return out
}

// ensureExcluded appends ".rymesh/" to the repository's .git/info/exclude
// (local only; the project's .gitignore is never touched).
func ensureExcluded(dir string) error {
	rel, err := git(dir, "rev-parse", "--git-path", "info/exclude")
	if err != nil {
		return err
	}
	p := rel
	if !filepath.IsAbs(p) {
		p = filepath.Join(dir, p)
	}
	b, _ := os.ReadFile(p)
	for _, ln := range strings.Split(string(b), "\n") {
		if strings.TrimSpace(ln) == ".rymesh/" {
			return nil
		}
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	f, err := os.OpenFile(p, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	defer f.Close()
	prefix := ""
	if len(b) > 0 && !strings.HasSuffix(string(b), "\n") {
		prefix = "\n"
	}
	_, err = f.WriteString(prefix + ".rymesh/\n")
	return err
}

// worktreeInfo is what a new worktree gives back.
type worktreeInfo struct {
	Path   string // the worktree root
	Cwd    string // where the agent runs (Path plus the group's subdirectory)
	Branch string
	Base   string // commit it was branched from
}

func addWorktree(cwd, groupID, name string) (*worktreeInfo, error) {
	top := repoTop(cwd)
	if top == "" {
		return nil, fmt.Errorf("%s 不是 git 仓库", cwd)
	}
	if err := ensureExcluded(cwd); err != nil {
		return nil, fmt.Errorf("写入 .git/info/exclude 失败: %w", err)
	}
	path := filepath.Join(cwd, ".rymesh", "worktrees", groupID, name)
	branch := "rymesh/" + groupID + "/" + name
	base := headSHA(cwd)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	if _, err := git(cwd, "worktree", "add", "-b", branch, path, "HEAD"); err != nil {
		return nil, err
	}
	// The agent runs where the group runs: at the same place inside the copy.
	runCwd := path
	if real, err := filepath.EvalSymlinks(cwd); err == nil {
		if rel, err := filepath.Rel(top, real); err == nil && rel != "." && !strings.HasPrefix(rel, "..") {
			runCwd = filepath.Join(path, rel)
		}
	}
	return &worktreeInfo{Path: path, Cwd: runCwd, Branch: branch, Base: base}, nil
}

// diffStat summarizes what changed since base in dir: git's --stat plus files
// git does not track yet.
func diffStat(dir, base string) string {
	if base == "" || repoTop(dir) == "" {
		return ""
	}
	var parts []string
	if out, err := git(dir, "diff", "--stat", base); err == nil && out != "" {
		parts = append(parts, out)
	}
	if out, err := git(dir, "ls-files", "--others", "--exclude-standard"); err == nil && out != "" {
		files := strings.Split(out, "\n")
		if len(files) > 30 {
			files = append(files[:30], fmt.Sprintf("… 共 %d 个", len(files)))
		}
		parts = append(parts, fmt.Sprintf("未跟踪文件: %s", strings.Join(files, ", ")))
	}
	return strings.Join(parts, "\n")
}

// branchMerged reports whether branch is already contained in HEAD of dir.
func branchMerged(dir, branch string) bool {
	_, err := git(dir, "merge-base", "--is-ancestor", branch, "HEAD")
	return err == nil
}

// removeWorktree deletes a worktree and its branch. Without force it keeps
// anything that is dirty or unmerged and says why.
func removeWorktree(cwd, path, branch string, force bool) error {
	var first error
	args := []string{"worktree", "remove", path}
	if force {
		args = []string{"worktree", "remove", "--force", path}
	}
	if _, err := os.Stat(path); err == nil {
		if _, err := git(cwd, args...); err != nil {
			first = err
		}
	}
	if first == nil || force {
		_, _ = git(cwd, "worktree", "prune")
		flag := "-d"
		if force {
			flag = "-D"
		}
		if _, err := git(cwd, "branch", flag, branch); err != nil && first == nil {
			first = err
		}
	}
	return first
}
