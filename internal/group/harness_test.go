package group

import (
	"encoding/json"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"rymesh/internal/store"
	"rymesh/internal/util"
)

func TestMain(m *testing.M) {
	store.UseKeychain = false
	os.Exit(m.Run())
}

// world is a scheduler wired to a fake CLI: queued tasks are "run" by calling
// script with the member's name, the prompt it was given and the task, and the
// returned text becomes the final assistant event.
type world struct {
	t      *testing.T
	st     *store.Store
	s      *Scheduler
	cwd    string
	script func(w *world, member string, prompt string, task *store.Task) string
	log    []string // "member: first line of prompt"
}

func newWorld(t *testing.T) *world {
	t.Helper()
	dir := t.TempDir()
	st, err := store.OpenStore(filepath.Join(dir, "data"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	w := &world{t: t, st: st, cwd: filepath.Join(dir, "proj")}
	if err := os.MkdirAll(w.cwd, 0o755); err != nil {
		t.Fatal(err)
	}
	if real, err := filepath.EvalSymlinks(w.cwd); err == nil {
		w.cwd = real
	}
	w.s = New(Deps{Store: st, Log: log.New(io.Discard, "", 0),
		CancelTask: func(task *store.Task) {
			_ = st.FinishTask(task.ID, store.StatusCancelled, nil, "cancelled", "")
		}})
	return w
}

func (w *world) initGit() {
	w.t.Helper()
	for _, args := range [][]string{{"init", "-q", "-b", "main"}, {"config", "user.email", "t@t"}, {"config", "user.name", "t"}} {
		if out, err := exec.Command("git", append([]string{"-C", w.cwd}, args...)...).CombinedOutput(); err != nil {
			w.t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	if err := os.WriteFile(filepath.Join(w.cwd, "README.md"), []byte("hello\n"), 0o644); err != nil {
		w.t.Fatal(err)
	}
	for _, args := range [][]string{{"add", "."}, {"commit", "-q", "-m", "init"}} {
		if out, err := exec.Command("git", append([]string{"-C", w.cwd}, args...)...).CombinedOutput(); err != nil {
			w.t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
}

func (w *world) newGroup(members ...MemberReq) *GroupView {
	w.t.Helper()
	g, err := w.s.Create(CreateReq{Title: "测试群", Cwd: w.cwd, Members: members})
	if err != nil {
		w.t.Fatal(err)
	}
	return g
}

// memberOf finds which member a session belongs to ("" for exec sessions,
// whose name the prompt carries).
func (w *world) memberOf(g *store.Group, sessionID string) string {
	mem, _ := w.st.GroupMembers(g.ID)
	for _, m := range mem {
		if m.SessionID == sessionID {
			return m.Name
		}
	}
	return ""
}

// run executes queued tasks until none is left (bounded).
func (w *world) run(groupID string) {
	w.t.Helper()
	for i := 0; i < 200; i++ {
		pend, _ := w.st.PendingTasks(50)
		if len(pend) == 0 {
			return
		}
		task := pend[0]
		ok, _ := w.st.ClaimPendingTask(task.ID, "test")
		if !ok {
			continue
		}
		g, _ := w.st.GetGroup(groupID)
		name := w.memberOf(g, task.SessionID)
		if name == "" {
			// An execution session: the member is the target of its delivery.
			if ev, err := w.st.GroupDeliveryByTask(task.ID); err == nil {
				name = ev.Target
			}
		}
		w.log = append(w.log, name+": "+strings.SplitN(task.Prompt, "\n", 2)[0])
		text := w.script(w, name, task.Prompt, task)
		if text != "" {
			p, _ := json.Marshal(map[string]any{"text": text})
			_, _ = w.st.InsertEvent(&store.Event{SessionID: task.SessionID, TaskID: task.ID, TaskSeq: 5, TS: util.NowRFC3339(), Kind: "assistant", Payload: p})
		}
		_ = w.st.FinishTask(task.ID, store.StatusCompleted, nil, "", "")
		w.s.OnTaskEnd(task.ID)
	}
	w.t.Fatal("run: too many tasks")
}

// Legacy clients can still request a plan explicitly.
func (w *world) runExplicitPlan(groupID string) {
	w.t.Helper()
	w.run(groupID)
	if err := w.s.RequestPlan(groupID); err != nil {
		w.t.Fatal(err)
	}
	w.run(groupID)
}

func (w *world) events(groupID string) []*store.GroupEvent {
	evs, _ := w.st.GroupEventsAfter(groupID, 0, 1000)
	return evs
}

func kinds(evs []*store.GroupEvent, kind string) []*store.GroupEvent {
	var out []*store.GroupEvent
	for _, e := range evs {
		if e.Kind == kind {
			out = append(out, e)
		}
	}
	return out
}

func sysCode(e *store.GroupEvent) string { return mstr(metaMap(e.Meta), "code") }

func hasSys(evs []*store.GroupEvent, code string) *store.GroupEvent {
	for _, e := range evs {
		if e.Kind == "system" && sysCode(e) == code {
			return e
		}
	}
	return nil
}

const planReply = "方案如下\n```rymesh-plan\n标题：做登录\n步骤：\n1. 写接口\n2. 写页面\n验收标准：测试通过\n```"

func isPlanReq(p string) bool  { return strings.Contains(p, "请汇总以上讨论") }
func isDispatch(p string) bool { return strings.Contains(p, "请按方案分配任务") }
func isReview(p string) bool   { return strings.Contains(p, "所有交活报告已经到齐") }
func isExec(p string) bool     { return strings.Contains(p, "执行任务：") }
func execName(p string) string {
	i := strings.Index(p, "执行任务：")
	if i < 0 {
		return ""
	}
	rest := p[i+len("执行任务："):]
	return rest[:strings.Index(rest, "]")]
}
