package group

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"rymesh/internal/store"
)

func roundStarted(evs []*store.GroupEvent) []*store.GroupEvent {
	var out []*store.GroupEvent
	for _, e := range evs {
		if e.Kind == "system" && sysCode(e) == "round_started" {
			out = append(out, e)
		}
	}
	return out
}

var branchLine = regexp.MustCompile(`分支 (\S+)（`)

// Round 1 executes, the group rests, a user message starts round 2 (fresh
// counters, new worktrees, same member session), and one merge takes both
// rounds' branches.
func TestRoundsLifecycleAndMerge(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	if g.Phase != PhaseIdle || g.Round != 0 {
		t.Fatalf("new group = %s round %d", g.Phase, g.Round)
	}
	var claudeRules, claudePrompts int
	w.script = func(w *world, m, p string, task *store.Task) string {
		if m == "claude" && !isExec(p) {
			claudePrompts++
			if strings.Contains(p, "你现在是一个多 Agent 协作群里的成员") {
				claudeRules++
			}
		}
		switch {
		case strings.Contains(p, "用户要求合并"):
			for _, mm := range branchLine.FindAllStringSubmatch(p, -1) {
				if out, err := exec.Command("git", "-C", w.cwd, "merge", "--no-edit", mm[1]).CombinedOutput(); err != nil {
					t.Errorf("merge %s: %v %s", mm[1], err, out)
				}
			}
			return "merged"
		case isPlanReq(p):
			return planReply
		case isDispatch(p):
			return "```rymesh-assign\n- to: codex\n  worktree: new\n  name: api\n  task: x\n```"
		case isReview(p):
			return "```rymesh-review\nverdict: pass\n```\n做完了"
		case isExec(p):
			f := filepath.Join(task.Cwd, strings.ReplaceAll(filepath.Base(task.Cwd), "/", "")+".txt")
			_ = os.WriteFile(f, []byte("x"), 0o644)
			for _, a := range [][]string{{"add", "."}, {"commit", "-q", "-m", "work"}} {
				_ = exec.Command("git", append([]string{"-C", task.Cwd}, a...)...).Run()
			}
			return "交活"
		}
		return "quiet"
	}
	runRound := func(msg string) {
		t.Helper()
		if _, _, err := w.s.Send(g.ID, msg, ""); err != nil {
			t.Fatal(err)
		}
		w.runExplicitPlan(g.ID)
		plan := w.st.GroupLatestPlan(g.ID)
		if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "execute"}); err != nil {
			t.Fatal(err)
		}
		w.run(g.ID)
	}
	runRound("第一轮：做登录")
	v, _ := w.s.View(g.ID)
	if v.Phase != PhaseIdle || v.Round != 1 || len(v.PendingBranches) != 1 || v.PendingBranches[0] != "rymesh/"+g.ID+"/r1-api" ||
		v.Progress.Total != 1 || v.Progress.Done != 1 {
		t.Fatalf("after round 1: %+v", v)
	}
	rs := roundStarted(w.events(g.ID))
	if len(rs) != 1 || mstr(metaMap(rs[0].Meta), "title") != "第一轮：做登录" || metaMap(rs[0].Meta)["round"].(float64) != 1 {
		t.Fatalf("round_started = %+v", rs)
	}
	// Dirty a counter that must not leak into round 2.
	c, _ := w.s.load(g.ID)
	c.st.Retry["plan"] = 2
	w.s.save(c)

	runRound("第二轮：再加注册")
	v, _ = w.s.View(g.ID)
	if v.Phase != PhaseIdle || v.Round != 2 || len(v.PendingBranches) != 2 {
		t.Fatalf("after round 2: %+v", v)
	}
	evs := w.events(g.ID)
	if got := roundStarted(evs); len(got) != 2 || mstr(metaMap(got[1].Meta), "title") != "第二轮：再加注册" {
		t.Fatalf("round_started = %+v", got)
	}
	if hasSys(evs, "pending_branches") == nil {
		t.Fatal("round 2 must tell about the unmerged branch")
	}
	c, _ = w.s.load(g.ID)
	if c.st.Retry["plan"] != 0 || len(c.st.Tasks) != 1 || c.st.Tasks[0].Rework != 0 || c.st.Tasks[0].Round != 2 || len(c.st.Old) != 1 {
		t.Fatalf("per-round state not reset: %+v retry=%v", c.st.Tasks, c.st.Retry)
	}
	for _, e := range evs {
		if e.Seq > rs[0].Seq && e.Round == 0 {
			t.Fatalf("event %d (%s) has no round", e.Seq, e.Kind)
		}
	}
	for _, name := range []string{"r1-api", "r2-api"} {
		if _, err := os.Stat(filepath.Join(w.cwd, ".rymesh", "worktrees", g.ID, name)); err != nil {
			t.Fatalf("worktree %s: %v", name, err)
		}
	}
	// The host kept one session across rounds: the rules came only once.
	if claudeRules != 1 || claudePrompts < 4 {
		t.Fatalf("claude rules=%d prompts=%d", claudeRules, claudePrompts)
	}

	// Merge takes every pending branch of both rounds.
	if _, err := w.s.Merge(g.ID); err != nil {
		t.Fatal(err)
	}
	w.run(g.ID)
	v, _ = w.s.View(g.ID)
	if len(v.PendingBranches) != 0 || !v.Merged {
		t.Fatalf("after merge: %+v", v)
	}
	if out := gitOut(t, w.cwd, "branch", "--list", "rymesh/*"); out != "" {
		t.Fatalf("branches left: %q", out)
	}
	if _, err := w.s.Merge(g.ID); err == nil {
		t.Fatal("nothing left to merge must be refused")
	}
}

func TestAdoptEndsRoundWithoutDispatch(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	w.script = func(w *world, m, p string, _ *store.Task) string {
		if isPlanReq(p) {
			return planReply
		}
		return "quiet"
	}
	if _, _, err := w.s.Send(g.ID, "讨论一下方案", ""); err != nil {
		t.Fatal(err)
	}
	w.runExplicitPlan(g.ID)
	plan := w.st.GroupLatestPlan(g.ID)
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "bogus"}); err == nil {
		t.Fatal("unknown mode must be refused")
	}
	v, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "adopt"})
	if err != nil {
		t.Fatal(err)
	}
	if v.Phase != PhaseIdle || v.NeedsYou || v.ApprovedPlanSeq != plan.Seq {
		t.Fatalf("view = %+v", v)
	}
	evs := w.events(g.ID)
	ap := kinds(evs, "approve")
	if len(ap) != 1 || mstr(metaMap(ap[0].Meta), "mode") != "adopt" {
		t.Fatalf("approve = %+v", ap)
	}
	if len(kinds(evs, "assign")) != 0 {
		t.Fatal("adopt must not dispatch")
	}
	for _, d := range kinds(evs, "deliver") {
		if mstr(metaMap(d.Meta), "purpose") == "dispatch" {
			t.Fatal("adopt must not dispatch")
		}
	}
	if _, err := os.Stat(filepath.Join(w.cwd, ".rymesh")); !os.IsNotExist(err) {
		t.Fatal("adopt makes no worktree")
	}
	// A message while idle starts round 2.
	if _, _, err := w.s.Send(g.ID, "再来一轮", ""); err != nil {
		t.Fatal(err)
	}
	if v, _ := w.s.View(g.ID); v.Round != 2 || v.Phase != PhaseDiscuss {
		t.Fatalf("view = %+v", v)
	}
}

func TestLegacyDoneReadsAsIdle(t *testing.T) {
	w := newWorld(t)
	g := w.newGroup(twoMembers()...)
	row, _ := w.st.GetGroup(g.ID)
	row.Phase = "done"
	_ = w.st.SaveGroup(row)
	v, _ := w.s.View(g.ID)
	if v.Phase != PhaseIdle {
		t.Fatalf("phase = %s", v.Phase)
	}
	w.script = func(*world, string, string, *store.Task) string { return "quiet" }
	if _, _, err := w.s.Send(g.ID, "继续", ""); err != nil {
		t.Fatal(err)
	}
	if v, _ := w.s.View(g.ID); v.Phase != PhaseDiscuss || v.Round != 1 {
		t.Fatalf("view = %+v", v)
	}
}

// A message while a plan waits sets the plan aside and opens the next round;
// the dismissed plan can be adopted later but never executed.
func TestMessageDismissesPendingPlan(t *testing.T) {
	w := newWorld(t)
	w.initGit()
	g := w.newGroup(twoMembers()...)
	w.script = func(w *world, m, p string, _ *store.Task) string {
		if isPlanReq(p) {
			return planReply
		}
		return "quiet"
	}
	if _, _, err := w.s.Send(g.ID, "讨论一下", ""); err != nil {
		t.Fatal(err)
	}
	w.runExplicitPlan(g.ID)
	plan := w.st.GroupLatestPlan(g.ID)
	if v, _ := w.s.View(g.ID); v.Phase != PhaseAwaitingApproval || v.Round != 1 {
		t.Fatalf("view = %+v", v)
	}
	ev, _, err := w.s.Send(g.ID, "换个思路", "")
	if err != nil {
		t.Fatal(err)
	}
	v, _ := w.s.View(g.ID)
	if v.Round != 2 || v.Phase != PhaseDiscuss || v.NeedsYou {
		t.Fatalf("view = %+v", v)
	}
	evs := w.events(g.ID)
	ap := kinds(evs, "approve")
	if len(ap) != 1 || mstr(metaMap(ap[0].Meta), "mode") != "dismissed" || ap[0].Seq > ev.Seq {
		t.Fatalf("approve = %+v", ap)
	}
	if rs := roundStarted(evs); len(rs) != 2 || rs[1].Seq < ap[0].Seq {
		t.Fatalf("round_started = %+v", rs)
	}
	delivered := false
	for _, d := range kinds(evs, "deliver") {
		if d.Root == ev.Seq {
			delivered = true
		}
	}
	if !delivered {
		t.Fatal("message not delivered")
	}
	w.run(g.ID) // the new round may produce its own plan; settle first
	// Back to a known idle state for the adopt checks.
	if v, _ := w.s.View(g.ID); v.Phase == PhaseAwaitingApproval {
		if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: w.st.GroupLatestPlan(g.ID).Seq, Mode: "adopt"}); err != nil {
			t.Fatal(err)
		}
	}
	before, _ := w.s.View(g.ID)
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "adopt"}); err != nil {
		t.Fatal(err)
	}
	after, _ := w.s.View(g.ID)
	if after.Phase != before.Phase || after.Round != before.Round {
		t.Fatalf("adopt changed state: %+v -> %+v", before, after)
	}
	last := kinds(w.events(g.ID), "approve")
	m := metaMap(last[len(last)-1].Meta)
	if mstr(m, "mode") != "adopt" || m["approved"] != true {
		t.Fatalf("meta = %+v", m)
	}
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "adopt"}); err == nil {
		t.Fatal("second adopt must be refused")
	}
	if _, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "execute"}); err == nil {
		t.Fatal("execute on a dismissed plan must be refused")
	}
}

func TestExecuteDismissedPlanIs409(t *testing.T) {
	w := newWorld(t)
	g := w.newGroup(twoMembers()...)
	w.script = func(w *world, m, p string, _ *store.Task) string {
		if isPlanReq(p) {
			return planReply
		}
		return "quiet"
	}
	_, _, _ = w.s.Send(g.ID, "讨论一下", "")
	w.runExplicitPlan(g.ID)
	plan := w.st.GroupLatestPlan(g.ID)
	_, _, _ = w.s.Send(g.ID, "换个思路", "")
	// The new round may be back at awaiting_approval with a newer plan.
	w.run(g.ID)
	_, err := w.s.Approve(g.ID, ApproveReq{PlanSeq: plan.Seq, Mode: "execute"})
	var ge *Error
	if err == nil || !errors.As(err, &ge) || ge.Code != 409 {
		t.Fatalf("err = %v", err)
	}
}
