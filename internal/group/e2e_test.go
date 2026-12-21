package group

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"rymesh/internal/store"
)

func gitOut(t *testing.T, dir string, args ...string) string {
	t.Helper()
	out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

const dispatchReply = "分配如下\n```rymesh-assign\n" +
	"- to: codex\n  worktree: new\n  name: api\n  task: |\n    写 api.txt\n" +
	"- to: claude\n  worktree: same\n  name: ui\n  task: |\n    写 ui.txt\n```"

// The whole story of design §5–§7: discuss two hops, plan, approval, two
// parallel executors in their own worktrees, one rework, all pass, done, merge.
func TestEndToEndWorktreesAndRework(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	reviews := 0
	var execSessions = map[string]string{} // task name -> session id
	var apiPrompts []string
	w.script = func(w *world, m, p string, task *store.Task) string {
		switch {
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return dispatchReply
		case isReview(p):
			reviews++
			if reviews == 1 {
				return "```rymesh-review\nverdict: rework\nto: api\nnote: 缺测试\n```\n```rymesh-review\nverdict: pass\nto: ui\n```"
			}
			return "全部没问题。\n```rymesh-review\nverdict: pass\n```\n总结：做了 api 和 ui。"
		case isExec(p):
			name := execName(p)
			if prev, ok := execSessions[name]; ok && prev != task.SessionID {
				t.Errorf("rework of %s must reuse its session", name)
			}
			execSessions[name] = task.SessionID
			if name == "api" {
				apiPrompts = append(apiPrompts, p)
				// The worktree is its own directory under the project.
				if !strings.Contains(task.Cwd, filepath.Join(".rymesh", "worktrees", g.ID, "r1-api")) {
					t.Errorf("api cwd = %s", task.Cwd)
				}
			}
			file := name + ".txt"
			if strings.Contains(p, "打回") {
				file = name + "_test.txt"
			}
			if err := os.WriteFile(filepath.Join(task.Cwd, file), []byte("x\n"), 0o644); err != nil {
				t.Error(err)
			}
			gitOut(t, task.Cwd, "add", "-A")
			gitOut(t, task.Cwd, "commit", "-q", "-m", "work "+file)
			return "完成 " + name
		case m == "codex":
			return "我建议用 JWT。@claude 你看呢"
		case m == "claude" && strings.Contains(p, "合并"):
			for _, br := range []string{"rymesh/" + g.ID + "/r1-api"} {
				gitOut(t, w.cwd, "merge", "--no-edit", br)
			}
			return "已合并"
		}
		return "同意"
	}
	if _, _, err := w.s.Send(g.ID, "@codex 设计登录", ""); err != nil {
		t.Fatal(err)
	}
	w.run(g.ID)
	if v, _ := w.s.View(g.ID); v.Phase != PhaseAwaitingApproval {
		t.Fatalf("phase = %s", v.Phase)
	}
	plan := w.st.GroupLatestPlan(g.ID)
	if plan == nil {
		t.Fatal("no plan")
	}
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq}); err != nil {
		t.Fatal(err)
	}
	// Dispatch happens, then both assigns are created before either finishes.
	w.run(g.ID)

	evs := w.events(g.ID)
	assigns := kinds(evs, "assign")
	if len(assigns) != 2 {
		t.Fatalf("assigns = %d", len(assigns))
	}
	api := metaMap(assigns[0].Meta)
	wantPath := filepath.Join(w.cwd, ".rymesh", "worktrees", g.ID, "r1-api")
	if mstr(api, "worktree_path") != wantPath || mstr(api, "branch") != "rymesh/"+g.ID+"/r1-api" || mstr(api, "exec_session_id") == "" {
		t.Fatalf("api assign meta = %v", api)
	}
	ui := metaMap(assigns[1].Meta)
	// two executors at once: "same" is overridden, ui gets its own worktree too
	if mstr(ui, "worktree_path") == "" {
		t.Fatalf("ui must run in a worktree when two run together: %v", ui)
	}
	if !strings.Contains(string(mustRead(t, filepath.Join(w.cwd, ".git", "info", "exclude"))), ".rymesh/") {
		t.Fatal(".rymesh/ not excluded")
	}
	if got := gitOut(t, w.cwd, "status", "--porcelain"); got != "" {
		t.Fatalf("project tree must stay clean, got:\n%s", got)
	}
	reps := kinds(evs, "report")
	if len(reps) != 3 { // api, ui, api again after rework
		t.Fatalf("reports = %d", len(reps))
	}
	if ds := mstr(metaMap(reps[0].Meta), "diff_stat"); !strings.Contains(ds, "api.txt") {
		t.Fatalf("diff_stat = %q", ds)
	}
	rv := kinds(evs, "review")
	if len(rv) != 3 || mstr(metaMap(rv[0].Meta), "verdict") != "rework" || mstr(metaMap(rv[2].Meta), "verdict") != "pass" {
		t.Fatalf("reviews = %d", len(rv))
	}
	if len(apiPrompts) != 2 || !strings.Contains(apiPrompts[1], "缺测试") {
		t.Fatalf("rework prompt = %v", apiPrompts)
	}
	v, _ := w.s.View(g.ID)
	if v.Phase != PhaseIdle || !v.NeedsYou || v.ApprovedPlanSeq != plan.Seq {
		t.Fatalf("final = %+v", v)
	}
	done := hasSys(evs, "done")
	if done == nil || len(metaMap(done.Meta)["branches"].([]any)) != 2 {
		t.Fatalf("done event = %+v", done)
	}
	var phases []string
	for _, e := range kinds(evs, "phase") {
		phases = append(phases, mstr(metaMap(e.Meta), "to"))
	}
	if got := strings.Join(phases, ","); got != "discuss,awaiting_approval,execute,review,execute,review,idle" {
		t.Fatalf("phases = %s", got)
	}

	// Merge: handed to the host as an ordinary task; merged branches are cleaned up.
	if _, err := w.s.Merge(g.ID); err != nil {
		t.Fatal(err)
	}
	w.run(g.ID)
	if _, err := os.Stat(wantPath); !os.IsNotExist(err) {
		t.Fatalf("merged worktree should be removed: %v", err)
	}
	if out := gitOut(t, w.cwd, "branch", "--list", "rymesh/"+g.ID+"/r1-api"); out != "" {
		t.Fatalf("merged branch should be deleted: %q", out)
	}
	if _, err := os.Stat(filepath.Join(w.cwd, "api.txt")); err != nil {
		t.Fatal("api.txt should be merged into the project")
	}
	// ui was never merged (the host only merged api): its worktree stays.
	if _, err := os.Stat(filepath.Join(w.cwd, ".rymesh", "worktrees", g.ID, "r1-ui")); err != nil {
		t.Fatalf("unmerged worktree must stay: %v", err)
	}
	if v, _ := w.s.View(g.ID); v.Merged {
		t.Fatal("merged must stay false while a branch is unmerged")
	}
	// Deleting the group removes the rest.
	if err := w.s.Delete(g.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(w.cwd, ".rymesh", "worktrees", g.ID, "r1-ui")); !os.IsNotExist(err) {
		t.Fatal("delete must remove worktrees")
	}
	if out := gitOut(t, w.cwd, "branch", "--list", "rymesh/*"); out != "" {
		t.Fatalf("branches left: %q", out)
	}
}

func mustRead(t *testing.T, p string) []byte {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func approveAndDispatch(t *testing.T, w *world, g *GroupView) {
	t.Helper()
	if _, _, err := w.s.Send(g.ID, "go", ""); err != nil {
		t.Fatal(err)
	}
	w.run(g.ID)
	plan := w.st.GroupLatestPlan(g.ID)
	if plan == nil {
		t.Fatal("no plan")
	}
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq}); err != nil {
		t.Fatal(err)
	}
}

func TestSingleExecutorMaySkipWorktree(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	w.script = func(w *world, m, p string, task *store.Task) string {
		switch {
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return "```rymesh-assign\n- to: codex\n  worktree: same\n  name: solo\n  task: x\n```"
		case isReview(p):
			return "```rymesh-review\nverdict: pass\n```"
		case isExec(p):
			if task.Cwd != w.cwd {
				t.Errorf("single 'same' task must run in the group dir, got %s", task.Cwd)
			}
			return "ok"
		}
		return "quiet"
	}
	approveAndDispatch(t, w, g)
	w.run(g.ID)
	if v, _ := w.s.View(g.ID); v.Phase != PhaseIdle {
		t.Fatalf("phase = %s", v.Phase)
	}
	if _, err := os.Stat(filepath.Join(w.cwd, ".rymesh")); !os.IsNotExist(err) {
		t.Fatal("no worktree was needed")
	}
}

func TestNonGitRunsExecutorsOneAtATime(t *testing.T) {
	w := newWorld(t) // not a git repo
	g := w.newGroup(twoMembers()...)
	running := 0
	w.script = func(w *world, m, p string, task *store.Task) string {
		switch {
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return dispatchReply
		case isReview(p):
			return "```rymesh-review\nverdict: pass\n```"
		case isExec(p):
			running++
			// Only one execution task may have been started at a time: while
			// this one "runs", nothing else is pending.
			if pend, _ := w.st.PendingTasks(10); len(pend) != 0 {
				t.Errorf("another task queued while %s runs", execName(p))
			}
			return "ok"
		}
		return "quiet"
	}
	approveAndDispatch(t, w, g)
	w.run(g.ID)
	evs := w.events(g.ID)
	if hasSys(evs, "no_git") == nil {
		t.Fatal("must explain why executors run one by one")
	}
	if running != 2 {
		t.Fatalf("executions = %d", running)
	}
	for _, a := range kinds(evs, "assign") {
		if mstr(metaMap(a.Meta), "worktree_path") != "" {
			t.Fatal("no worktree outside git")
		}
	}
	if v, _ := w.s.View(g.ID); v.Phase != PhaseIdle {
		t.Fatalf("phase = %s", v.Phase)
	}
}

func TestMaxParallelQueuesAndSubAssign(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	if _, err := w.s.Patch(g.ID, PatchReq{Settings: &SettingsPatch{MaxParallel: ptr(1)}}); err != nil {
		t.Fatal(err)
	}
	subDone := 0
	w.script = func(w *world, m, p string, task *store.Task) string {
		switch {
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return "```rymesh-assign\n- to: codex\n  name: lead\n  task: 总负责\n- to: claude\n  name: other\n  task: 另一件\n```"
		case isReview(p):
			return "```rymesh-review\nverdict: pass\n```"
		case isExec(p):
			switch execName(p) {
			case "lead":
				if strings.Contains(p, "子任务都交活了") {
					return "汇总完成"
				}
				// depth 1 may delegate once more; the sub task is depth 2 (max).
				return "我再拆一下\n```rymesh-assign\n- to: claude\n  name: leaf\n  task: 小活\n```"
			case "leaf":
				if strings.Contains(p, "rymesh-assign") {
					t.Error("a depth-max task must not be told it can assign")
				}
				subDone++
				return "小活完成"
			}
			return "ok"
		}
		return "quiet"
	}
	approveAndDispatch(t, w, g)
	w.run(g.ID)
	if subDone != 1 {
		t.Fatalf("leaf ran %d times", subDone)
	}
	evs := w.events(g.ID)
	// leaf's report goes back to lead, not to the host
	for _, r := range kinds(evs, "report") {
		if mstr(metaMap(r.Meta), "name") == "leaf" && r.Target != "codex" {
			t.Fatalf("leaf report target = %s", r.Target)
		}
	}
	if v, _ := w.s.View(g.ID); v.Phase != PhaseIdle {
		t.Fatalf("phase = %s", v.Phase)
	}
	// with max_parallel 1 and a git repo, tasks run one at a time: so a lone
	// 'new' task still gets its worktree but no two overlapped.
	for _, a := range kinds(evs, "assign") {
		if mstr(metaMap(a.Meta), "worktree_path") == "" {
			t.Fatalf("worktree: new must be honored: %v", a.Meta)
		}
	}
}

func TestReworkLimitPauses(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	if _, err := w.s.Patch(g.ID, PatchReq{Settings: &SettingsPatch{MaxRework: ptr(1)}}); err != nil {
		t.Fatal(err)
	}
	w.script = func(w *world, m, p string, task *store.Task) string {
		switch {
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return "```rymesh-assign\n- to: codex\n  name: a\n  task: x\n```"
		case isReview(p):
			return "```rymesh-review\nverdict: rework\nto: a\nnote: 不行\n```"
		case isExec(p):
			return "ok"
		}
		return "quiet"
	}
	approveAndDispatch(t, w, g)
	w.run(g.ID)
	v, _ := w.s.View(g.ID)
	if v.Phase != PhasePaused || !v.NeedsYou || hasSys(w.events(g.ID), "rework_limit") == nil {
		t.Fatalf("view = %+v", v)
	}
}
