package console

import (
	"bufio"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"rymesh/internal/group"
	"rymesh/internal/store"
	"rymesh/internal/util"
)

// groupHarness runs the real HTTP handlers with a fake CLI: queued tasks are
// "run" by a goroutine that answers from script, so nothing starts a process.
type groupHarness struct {
	t      *testing.T
	srv    *Server
	st     *store.Store
	ts     *httptest.Server
	tok    string
	csrf   string
	script func(prompt string) string
}

func newGroupHarness(t *testing.T) *groupHarness {
	t.Helper()
	cfg := testConfig(t)
	st, err := store.OpenStore(cfg.DataDir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	srv := newServer(cfg, "", st, log.New(io.Discard, "", 0), nil)
	srv.groups = group.New(group.Deps{Store: st, Log: log.New(io.Discard, "", 0), Kick: func() {},
		AllowedCWD: func(c string) (string, error) { return srv.config().AllowedCWD(c) },
		CancelTask: func(task *store.Task) { _ = st.FinishTask(task.ID, store.StatusCancelled, nil, "x", "") }})
	h := &groupHarness{t: t, srv: srv, st: st}
	h.tok = srv.auth.token()
	info, _ := srv.auth.verifyToken(h.tok)
	h.csrf = info.CSRF
	h.ts = httptest.NewServer(srv.Handler())
	t.Cleanup(h.ts.Close)
	stop := make(chan struct{})
	t.Cleanup(func() { close(stop) })
	go func() {
		for {
			select {
			case <-stop:
				return
			case <-time.After(15 * time.Millisecond):
			}
			pend, _ := st.PendingTasks(10)
			for _, task := range pend {
				if ok, _ := st.ClaimPendingTask(task.ID, "t"); !ok {
					continue
				}
				if text := h.script(task.Prompt); text != "" {
					p, _ := json.Marshal(map[string]any{"text": text})
					_, _ = st.InsertEvent(&store.Event{SessionID: task.SessionID, TaskID: task.ID, TaskSeq: 5, TS: util.NowRFC3339(), Kind: "assistant", Payload: p})
				}
				_ = st.FinishTask(task.ID, store.StatusCompleted, nil, "", "")
				srv.groups.OnTaskEnd(task.ID)
			}
		}
	}()
	return h
}

func (h *groupHarness) do(method, path, body string) (int, map[string]any) {
	h.t.Helper()
	req, _ := http.NewRequest(method, h.ts.URL+path, strings.NewReader(body))
	req.AddCookie(&http.Cookie{Name: sessionCookie, Value: h.tok})
	req.Header.Set("X-CSRF-Token", h.csrf)
	req.Header.Set("Content-Type", "application/json")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		h.t.Fatal(err)
	}
	defer res.Body.Close()
	var out map[string]any
	b, _ := io.ReadAll(res.Body)
	_ = json.Unmarshal(b, &out)
	if out == nil {
		out = map[string]any{"_raw": string(b)}
	}
	return res.StatusCode, out
}

func (h *groupHarness) waitPhase(id, phase string) map[string]any {
	h.t.Helper()
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		_, r := h.do("GET", "/api/groups/"+id, "")
		if g, _ := r["group"].(map[string]any); g != nil && g["phase"] == phase {
			return g
		}
		time.Sleep(30 * time.Millisecond)
	}
	h.t.Fatalf("group never reached %s", phase)
	return nil
}

func TestGroupAPIFlow(t *testing.T) {
	h := newGroupHarness(t)
	h.script = func(p string) string {
		switch {
		case strings.Contains(p, "请汇总以上讨论"):
			return "```rymesh-plan\n标题：小改动\n步骤：\n1. 改\n验收标准：能用\n```"
		case strings.Contains(p, "请按方案分配任务"):
			return "```rymesh-assign\n- to: claude\n  name: solo\n  task: 做\n```"
		case strings.Contains(p, "所有交活报告已经到齐"):
			return "```rymesh-review\nverdict: pass\n```\n都好。"
		case strings.Contains(p, "执行任务："):
			return "做完了"
		}
		return "我来想想"
	}
	dir := h.srv.config().DefaultCWD

	// Validation and auth.
	if c, _ := h.do("POST", "/api/groups", `{"title":"x","cwd":"`+dir+`","members":[]}`); c != 400 {
		t.Fatalf("empty members: %d", c)
	}
	req, _ := http.NewRequest("GET", h.ts.URL+"/api/groups", nil)
	if res, _ := http.DefaultClient.Do(req); res.StatusCode != 401 {
		t.Fatalf("unauthenticated list: %d", res.StatusCode)
	}
	req, _ = http.NewRequest("POST", h.ts.URL+"/api/groups", strings.NewReader("{}"))
	req.AddCookie(&http.Cookie{Name: sessionCookie, Value: h.tok})
	if res, _ := http.DefaultClient.Do(req); res.StatusCode != 403 {
		t.Fatalf("missing CSRF: %d", res.StatusCode)
	}

	code, r := h.do("POST", "/api/groups", `{"title":"联调","cwd":"`+dir+`","members":[{"agent":"claude","role":"host","model":"opus"},{"agent":"codex"}]}`)
	if code != 201 {
		t.Fatalf("create: %d %v", code, r)
	}
	g := r["group"].(map[string]any)
	id := g["id"].(string)
	mem := g["members"].([]any)
	if g["phase"] != "idle" || g["host"] != "claude" || len(mem) != 2 || mem[0].(map[string]any)["state"] != "idle" ||
		g["settings"].(map[string]any)["max_hops"].(float64) != 3 {
		t.Fatalf("group json = %v", g)
	}
	if ss, _ := h.st.ListSessions("", "", false); len(ss) != 0 {
		t.Fatal("member sessions must be hidden")
	}

	// Stream: hello first, then messages and group snapshots.
	sreq, _ := http.NewRequest("GET", h.ts.URL+"/api/groups/"+id+"/stream", nil)
	sreq.AddCookie(&http.Cookie{Name: sessionCookie, Value: h.tok})
	sres, err := http.DefaultClient.Do(sreq)
	if err != nil {
		t.Fatal(err)
	}
	defer sres.Body.Close()
	type sse struct{ event, data, id string }
	ch := make(chan sse, 100)
	go func() {
		sc := bufio.NewScanner(sres.Body)
		var cur sse
		for sc.Scan() {
			ln := sc.Text()
			switch {
			case strings.HasPrefix(ln, "event: "):
				cur.event = ln[7:]
			case strings.HasPrefix(ln, "data: "):
				cur.data = ln[6:]
			case strings.HasPrefix(ln, "id: "):
				cur.id = ln[4:]
			case ln == "":
				if cur.event != "" {
					ch <- cur
				}
				cur = sse{}
			}
		}
	}()
	if first := <-ch; first.event != "hello" || !strings.Contains(first.data, id) {
		t.Fatalf("first sse = %+v", first)
	}

	code, r = h.do("POST", "/api/groups/"+id+"/messages", `{"text":"怎么做登录？","request_id":"rq1"}`)
	if code != 202 || r["event"].(map[string]any)["kind"] != "msg" {
		t.Fatalf("message: %d %v", code, r)
	}
	seq := r["event"].(map[string]any)["seq"]
	if code, r = h.do("POST", "/api/groups/"+id+"/messages", `{"text":"怎么做登录？","request_id":"rq1"}`); code != 200 || r["event"].(map[string]any)["seq"] != seq {
		t.Fatalf("duplicate: %d %v", code, r)
	}
	if code, _ = h.do("POST", "/api/groups/"+id+"/messages", `{"text":"  ","request_id":"rq2"}`); code != 400 {
		t.Fatalf("blank message: %d", code)
	}
	h.waitPhase(id, "idle")
	if code, _ := h.do("POST", "/api/groups/"+id+"/plan", "{}"); code != 200 {
		t.Fatalf("explicit plan: %d", code)
	}
	g = h.waitPhase(id, "awaiting_approval")
	if g["needs_you"] != true {
		t.Fatalf("awaiting group = %v", g)
	}

	// Events: paging contract.
	_, r = h.do("GET", "/api/groups/"+id+"/events?limit=2", "")
	evs := r["events"].([]any)
	if len(evs) != 2 || r["has_more"] != true {
		t.Fatalf("tail page = %v", r)
	}
	firstSeq := evs[0].(map[string]any)["seq"].(float64)
	_, r = h.do("GET", "/api/groups/"+id+"/events?after=0&limit=500", "")
	all := r["events"].([]any)
	if r["has_more"] != false || all[0].(map[string]any)["group_id"] != id {
		t.Fatalf("after page = %v", r)
	}
	_, r = h.do("GET", "/api/groups/"+id+"/events?before="+i64s(int64(firstSeq))+"&limit=500", "")
	if len(r["events"].([]any)) == 0 {
		t.Fatal("before page empty")
	}
	var plan map[string]any
	for _, e := range all {
		if e.(map[string]any)["kind"] == "plan" {
			plan = e.(map[string]any)
		}
	}
	if plan == nil || plan["meta"].(map[string]any)["title"] != "小改动" {
		t.Fatalf("plan event = %v", plan)
	}

	// Approval is the user's call, and the plan_seq has to be current.
	if code, _ = h.do("POST", "/api/groups/"+id+"/approve", `{"plan_seq":1}`); code != 409 {
		t.Fatalf("stale approve: %d", code)
	}
	code, r = h.do("POST", "/api/groups/"+id+"/approve", `{"plan_seq":`+i64s(int64(plan["seq"].(float64)))+`}`)
	if code != 200 {
		t.Fatalf("approve: %d %v", code, r)
	}
	g = h.waitPhase(id, "idle")
	if g["approved_plan_seq"] != plan["seq"] {
		t.Fatalf("approved_plan_seq = %v", g["approved_plan_seq"])
	}

	// The stream carried messages (with SSE ids) and group snapshots.
	var msgs, groups int
	deadline := time.After(3 * time.Second)
drain:
	for {
		select {
		case e := <-ch:
			switch e.event {
			case "message":
				msgs++
				if e.id == "" {
					t.Fatal("message without id")
				}
			case "group":
				groups++
			}
		case <-deadline:
			break drain
		}
		if msgs > 5 && groups > 2 {
			break
		}
	}
	if msgs == 0 || groups == 0 {
		t.Fatalf("stream gave %d messages, %d group snapshots", msgs, groups)
	}

	// Export, list, bootstrap.
	res, _ := http.DefaultClient.Do(func() *http.Request {
		r, _ := http.NewRequest("GET", h.ts.URL+"/api/groups/"+id+"/export", nil)
		r.AddCookie(&http.Cookie{Name: sessionCookie, Value: h.tok})
		return r
	}())
	body, _ := io.ReadAll(res.Body)
	res.Body.Close()
	lines := strings.Split(strings.TrimSpace(string(body)), "\n")
	if !strings.HasPrefix(res.Header.Get("Content-Type"), "application/x-ndjson") || len(lines) != len(all)+countAfter(t, h, id, all) {
		t.Fatalf("export: %s lines=%d", res.Header.Get("Content-Type"), len(lines))
	}
	var one map[string]any
	if json.Unmarshal([]byte(lines[0]), &one) != nil || one["group_id"] != id {
		t.Fatalf("export line = %s", lines[0])
	}
	if _, r = h.do("GET", "/api/groups", ""); len(r["groups"].([]any)) != 1 {
		t.Fatalf("list = %v", r)
	}
	if _, r = h.do("GET", "/api/bootstrap", ""); len(r["groups"].([]any)) != 1 {
		t.Fatalf("bootstrap groups = %v", r["groups"])
	}

	// Patch and delete.
	code, r = h.do("PATCH", "/api/groups/"+id, `{"title":"新名字","settings":{"max_hops":5},"add_members":[{"agent":"codex"}]}`)
	g = r["group"].(map[string]any)
	if code != 200 || g["title"] != "新名字" || g["settings"].(map[string]any)["max_hops"].(float64) != 5 || len(g["members"].([]any)) != 3 {
		t.Fatalf("patch: %d %v", code, r)
	}
	if code, _ = h.do("POST", "/api/groups/"+id+"/merge", "{}"); code != 409 {
		t.Fatalf("merge without branches: %d", code)
	}
	if code, r = h.do("DELETE", "/api/groups/"+id, ""); code != 200 || r["ok"] != true {
		t.Fatalf("delete: %d %v", code, r)
	}
	if code, _ = h.do("GET", "/api/groups/"+id, ""); code != 404 {
		t.Fatalf("deleted group: %d", code)
	}
}

func i64s(n int64) string { return strconv.FormatInt(n, 10) }

// countAfter counts events that arrived after the snapshot in all.
func countAfter(t *testing.T, h *groupHarness, id string, all []any) int {
	t.Helper()
	last := all[len(all)-1].(map[string]any)["seq"].(float64)
	_, r := h.do("GET", "/api/groups/"+id+"/events?after="+i64s(int64(last))+"&limit=500", "")
	return len(r["events"].([]any))
}
