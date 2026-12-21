package group

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"

	"rymesh/internal/store"
	"rymesh/internal/util"
)

// Deps are what the scheduler needs from the console around it.
type Deps struct {
	Store *store.Store
	Log   *log.Logger
	// Kick starts whatever queued tasks can run now (Server.schedule).
	Kick func()
	// CancelTask stops a queued or running task (Server.stopTask).
	CancelTask func(t *store.Task)
	// AgentAvailable says whether the CLI named is installed on this node.
	AgentAvailable func(name string) bool
	// ValidProfile says whether a profile id exists for the agent.
	ValidProfile func(agent, profile string) bool
	// AllowedCWD checks a directory against the node's allowed roots.
	AllowedCWD func(cwd string) (string, error)
	// DeleteSession removes a member session and its native data (to trash).
	DeleteSession func(sessionID string)
}

// Scheduler runs every group of this node. It acts only when something
// happens (a user message, a task ending); it never polls and never sleeps.
type Scheduler struct {
	d  Deps
	mu sync.Mutex
}

func New(d Deps) *Scheduler {
	if d.Log == nil {
		d.Log = log.New(os.Stderr, "group: ", log.LstdFlags)
	}
	if d.Kick == nil {
		d.Kick = func() {}
	}
	if d.CancelTask == nil {
		d.CancelTask = func(*store.Task) {}
	}
	if d.AgentAvailable == nil {
		d.AgentAvailable = func(string) bool { return true }
	}
	if d.ValidProfile == nil {
		d.ValidProfile = func(string, string) bool { return true }
	}
	if d.AllowedCWD == nil {
		d.AllowedCWD = func(c string) (string, error) { return c, nil }
	}
	if d.DeleteSession == nil {
		d.DeleteSession = func(id string) { _ = d.Store.DeleteSessionRow(id) }
	}
	return &Scheduler{d: d}
}

// gctx is one group loaded for a mutation. Callers hold Scheduler.mu.
type gctx struct {
	g   *store.Group
	mem []*store.GroupMember
	st  *State
	set Settings
}

func (c *gctx) member(name string) *store.GroupMember {
	for _, m := range c.mem {
		if m.Name == name {
			return m
		}
	}
	return nil
}

func (c *gctx) names() []string {
	out := make([]string, len(c.mem))
	for i, m := range c.mem {
		out[i] = m.Name
	}
	return out
}

func (s *Scheduler) load(id string) (*gctx, error) {
	g, err := s.d.Store.GetGroup(id)
	if err != nil {
		return nil, errf(404, "群不存在")
	}
	mem, err := s.d.Store.GroupMembers(id)
	if err != nil {
		return nil, err
	}
	c := &gctx{g: g, mem: mem, st: parseState(g.State), set: parseSettings(g.Settings)}
	// "done" was the resting state before rounds existed.
	if c.g.Phase == phaseLegacy {
		c.g.Phase = PhaseIdle
	}
	if c.st.PrevPhase == phaseLegacy {
		c.st.PrevPhase = PhaseIdle
	}
	return c, nil
}

// allTasks lists the tasks of earlier rounds and of the current one.
func (c *gctx) allTasks() []*ExecTask {
	return append(append([]*ExecTask{}, c.st.Old...), c.st.Tasks...)
}

// pendingTasks are the executor tasks whose branch is not merged yet: those of
// earlier rounds, and the current round's once the group is idle.
func (c *gctx) pendingTasks() []*ExecTask {
	var out []*ExecTask
	mergeable := func(t *ExecTask) bool {
		if t.Branch == "" || t.Status != tsPassed {
			return false
		}
		head, err := git(c.g.Cwd, "rev-parse", "--verify", "refs/heads/"+t.Branch)
		return err == nil && head != t.Base
	}
	for _, t := range c.st.Old {
		if mergeable(t) {
			out = append(out, t)
		}
	}
	if c.g.Phase == PhaseIdle {
		for _, t := range c.st.Tasks {
			if mergeable(t) {
				out = append(out, t)
			}
		}
	}
	return out
}

// archiveTasks moves the round's tasks into the history (unmerged branches
// must stay known); the bulky text is dropped.
func (c *gctx) archiveTasks() {
	for _, t := range c.st.Tasks {
		cp := *t
		cp.Report, cp.DiffStat, cp.Children = "", "", nil
		c.st.Old = append(c.st.Old, &cp)
	}
	c.st.Tasks = nil
}

func (s *Scheduler) save(c *gctx) {
	b, _ := json.Marshal(c.st)
	c.g.State = string(b)
	if err := s.d.Store.SaveGroup(c.g); err != nil {
		s.d.Log.Printf("group %s: save: %v", c.g.ID, err)
	}
}

func (s *Scheduler) post(c *gctx, kind, sender, target string, root int64, hop, depth int, taskID, body string, meta map[string]any) *store.GroupEvent {
	mb, _ := json.Marshal(meta)
	if meta == nil {
		mb = []byte("{}")
	}
	e := &store.GroupEvent{GroupID: c.g.ID, Kind: kind, Root: root, Sender: sender, Target: target,
		Hop: hop, Depth: depth, TaskID: taskID, Body: body, Meta: mb, Round: c.st.Round}
	if _, err := s.d.Store.InsertGroupEvent(e); err != nil {
		s.d.Log.Printf("group %s: post %s: %v", c.g.ID, kind, err)
	}
	return e
}

// system posts a scheduler note. needsYou also raises the group's flag.
func (s *Scheduler) system(c *gctx, code, body string, needsYou bool, taskID string, extra map[string]any) {
	meta := map[string]any{"code": code, "needs_you": needsYou}
	for k, v := range extra {
		meta[k] = v
	}
	s.post(c, "system", "system", "", 0, 0, 0, taskID, body, meta)
	if needsYou {
		c.g.NeedsYou = true
	}
}

// startRound opens a new round for a user message that arrives while the
// group is idle: numbering, a divider event, a note about branches left over,
// and fresh per-round counters. Member sessions are untouched (they keep their
// memory); executor sessions and worktrees are made per round.
func (s *Scheduler) startRound(c *gctx, text string) {
	pend := c.pendingTasks()
	c.archiveTasks()
	c.st.Round++
	c.st.Retry = map[string]int{}
	c.st.ExecRoot, c.st.PlanText = 0, ""
	title := store.TruncateTitle(text, 30)
	s.system(c, "round_started", title, false, "", map[string]any{"round": c.st.Round, "title": title})
	if len(pend) > 0 {
		s.system(c, "pending_branches", fmt.Sprintf("上一轮还有 %d 个分支没合并，新一轮基于当前分支开始", len(pend)),
			false, "", map[string]any{"count": len(pend)})
	}
	s.setPhase(c, PhaseDiscuss)
}

func (s *Scheduler) setPhase(c *gctx, to string) {
	if c.g.Phase == to {
		return
	}
	s.post(c, "phase", "system", "", 0, 0, 0, "", "", map[string]any{"from": c.g.Phase, "to": to})
	c.g.Phase = to
}

// ---------------------------------------------------------------------------
// Delivering a turn to a member

type dspec struct {
	Kind    string // deliver | assign
	Target  string
	Sender  string
	Root    int64
	Hop     int // 0 = next free hop of the root
	Depth   int
	Purpose string
	Body    string
	Meta    map[string]any
	Fix     bool
}

func (s *Scheduler) nextHop(c *gctx, root int64) int {
	return s.d.Store.GroupMaxHop(c.g.ID, root) + 1
}

// deliver records a delivery and starts the member's turn. It reports false
// when the same delivery already exists (the unique index) or cannot start.
func (s *Scheduler) deliver(c *gctx, d dspec) (*store.GroupEvent, bool) {
	if d.Kind == "" {
		d.Kind = "deliver"
	}
	if d.Hop == 0 {
		d.Hop = s.nextHop(c, d.Root)
	}
	meta := map[string]any{"purpose": d.Purpose}
	for k, v := range d.Meta {
		meta[k] = v
	}
	if d.Fix {
		meta["fix"] = true
	}
	mb, _ := json.Marshal(meta)
	ev := &store.GroupEvent{GroupID: c.g.ID, Kind: d.Kind, Root: d.Root, Sender: d.Sender, Target: d.Target,
		Hop: d.Hop, Depth: d.Depth, Body: d.Body, Meta: mb, Round: c.st.Round}
	ok, err := s.d.Store.InsertGroupEvent(ev)
	if err != nil {
		s.d.Log.Printf("group %s: deliver: %v", c.g.ID, err)
		return nil, false
	}
	if !ok {
		return nil, false
	}
	if err := s.launch(c, ev); err != nil {
		s.failDelivery(c, ev, fmt.Sprintf("无法交给 %s：%v", d.Target, err))
		return ev, false
	}
	return ev, true
}

func isExecPurpose(p string) bool {
	switch p {
	case "assign", "rework", "subreport", "continue", "execfix":
		return true
	}
	return false
}

func (s *Scheduler) discussProfile(agent string) string {
	switch agent {
	case "codex":
		return "read-only"
	case "claude":
		// "plan" would end every turn with a plan-approval card instead of a
		// reply; "manual" reads freely and asks before anything else.
		return "manual"
	}
	return "default"
}

func (s *Scheduler) execProfile(c *gctx, agent string) string {
	if p := c.set.Profile; p != "" && s.d.ValidProfile(agent, p) {
		return p
	}
	switch agent {
	case "codex":
		return "workspace-write"
	case "claude":
		return "acceptEdits"
	}
	return "default"
}

// launch builds the member's input for a delivery and queues it as an ordinary
// task. It is also how a delivery is re-run after a stop or a restart.
func (s *Scheduler) launch(c *gctx, ev *store.GroupEvent) error {
	m := c.member(ev.Target)
	if m == nil {
		return fmt.Errorf("成员 %s 已不在群里", ev.Target)
	}
	if !s.d.AgentAvailable(m.Agent) {
		return fmt.Errorf("Agent 不可用: %s", m.Agent)
	}
	meta := metaMap(ev.Meta)
	purpose := mstr(meta, "purpose")
	fix, _ := meta["fix"].(bool)
	var sessionID, cwd, prompt, profile string
	if isExecPurpose(purpose) {
		t := c.st.task(mstr(meta, "name"))
		if t == nil || t.ExecSession == "" {
			return fmt.Errorf("找不到执行任务 %s", mstr(meta, "name"))
		}
		sessionID, cwd = t.ExecSession, t.Cwd
		if cwd == "" {
			cwd = c.g.Cwd
		}
		prompt = execPrompt(c, t, purpose, ev.Body)
		profile = s.execProfile(c, m.Agent)
	} else {
		sessionID, cwd = m.SessionID, c.g.Cwd
		since := m.LastSeenSeq
		if v, ok := meta["seen_from"].(float64); ok {
			since = int64(v)
		} else {
			meta["seen_from"] = since
			mb, _ := json.Marshal(meta)
			_ = s.d.Store.SetGroupEventMeta(ev.Seq, string(mb))
		}
		instr, fixNote := s.instruction(c, ev, purpose, fix)
		first := true
		if old, _ := s.d.Store.TasksForSession(sessionID, 1); len(old) > 0 {
			first = false
		}
		var maxSeq int64
		prompt, maxSeq = s.wakePrompt(c, m, since, ev.Hop, instr, fixNote, first)
		_ = s.d.Store.SetMemberSeen(c.g.ID, m.Name, maxSeq)
		profile = s.discussProfile(m.Agent)
		if purpose == "merge" {
			profile = s.execProfile(c, m.Agent)
		}
	}
	// The launcher reads model/effort from the session settings: keep them
	// equal to the member's current choice.
	ms := parseMemberSettings(m.Settings)
	if cur := s.d.Store.GetSessionSettings(sessionID); cur.Model != ms.Model || cur.Effort != ms.Effort {
		_, _ = s.d.Store.UpdateSessionSettings(sessionID, func(x *store.SessionSettings) { x.Model, x.Effort = ms.Model, ms.Effort })
	}
	t := &store.Task{SessionID: sessionID, Agent: m.Agent, Cwd: cwd, Prompt: prompt,
		Status: store.StatusPending, Profile: profile}
	if err := s.d.Store.CreateTask(t); err != nil {
		return err
	}
	ub, _ := json.Marshal(map[string]any{"text": prompt, "profile": profile})
	_, _ = s.d.Store.InsertEvent(&store.Event{SessionID: sessionID, TaskID: t.ID, TS: util.NowRFC3339(),
		Kind: "user", Payload: ub})
	_ = s.d.Store.TouchSession(sessionID)
	if err := s.d.Store.SetGroupEventTask(ev.Seq, t.ID); err != nil {
		return err
	}
	ev.TaskID = t.ID
	s.d.Kick()
	return nil
}

// instruction is the "please do X" line of a group-session turn. When fix is
// set the event's body is a note about the previous broken reply.
func (s *Scheduler) instruction(c *gctx, ev *store.GroupEvent, purpose string, fix bool) (instr, fixNote string) {
	body := ev.Body
	if fix {
		fixNote, body = body, ""
	}
	switch purpose {
	case "plan":
		instr = pr("ask.plan", pr("fmt.plan"))
		if body != "" {
			instr = pr("ask.plan.rejected", body, pr("fmt.plan"))
		}
	case "dispatch":
		instr = pr("ask.dispatch", clip(c.st.PlanText, 8000), pr("fmt.assign"))
	case "review":
		instr = pr("ask.review.peers") + "\n" + pr("ask.review", pr("fmt.review"))
	case "review-final":
		instr = pr("ask.review", pr("fmt.review"))
	case "peer-review":
		instr = pr("ask.peer.review", body)
	case "merge":
		instr = body
	default: // chat
		if ev.Sender == "user" {
			instr = pr("ask.chat.user")
		} else {
			instr = pr("ask.chat.member", ev.Sender)
		}
		if body != "" {
			instr += "\n" + body
		}
		if ev.Target == c.g.Host && c.g.Phase == PhaseDiscuss {
			instr += "\n" + pr("ask.chat.host", pr("fmt.assign"))
		}
	}
	return
}

// failDelivery records that a turn could not run or did not finish.
func (s *Scheduler) failDelivery(c *gctx, ev *store.GroupEvent, why string) {
	s.failDeliveryAs(c, ev, "failed", why)
}

func (s *Scheduler) failDeliveryAs(c *gctx, ev *store.GroupEvent, code, why string) {
	s.system(c, code, why, true, ev.TaskID, nil)
	meta := metaMap(ev.Meta)
	if isExecPurpose(mstr(meta, "purpose")) {
		if t := c.st.task(mstr(meta, "name")); t != nil {
			t.Status = tsFailed
		}
	} else {
		c.st.Failed = append(c.st.Failed, failedDelivery{Seq: ev.Seq, Target: ev.Target})
	}
	if ev.Root != 0 {
		c.st.root(ev.Root).AtUser = true
	}
}

// ---------------------------------------------------------------------------
// A member's turn ends

func terminal(status string) bool {
	switch status {
	case store.StatusCompleted, store.StatusFailed, store.StatusCancelled, store.StatusInterrupted:
		return true
	}
	return false
}

// OnTaskEnd is called when any task reaches a terminal status. Tasks that are
// not a group delivery, and tasks already handled, are ignored.
func (s *Scheduler) OnTaskEnd(taskID string) {
	ev, err := s.d.Store.GroupDeliveryByTask(taskID)
	if err != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.endLocked(ev, taskID)
}

func (s *Scheduler) endLocked(ev *store.GroupEvent, taskID string) {
	if s.d.Store.GroupHasReply(taskID) {
		return
	}
	c, err := s.load(ev.GroupID)
	if err != nil {
		return
	}
	defer s.save(c)
	t, err := s.d.Store.GetTask(taskID)
	if err != nil {
		s.failDelivery(c, ev, "任务记录不存在")
		return
	}
	if !terminal(t.Status) {
		return
	}
	meta := metaMap(ev.Meta)
	purpose := mstr(meta, "purpose")
	if purpose == "peer-review" {
		defer s.finishPeerReview(c, ev.Root)
	}
	switch t.Status {
	case store.StatusCompleted:
		text := strings.TrimSpace(s.d.Store.LastAssistantText(taskID))
		if text == "" {
			s.failDelivery(c, ev, fmt.Sprintf("%s 没有给出回复", ev.Target))
			return
		}
		s.reply(c, ev, purpose, text)
	case store.StatusCancelled:
		if c.g.Phase == PhasePaused {
			s.system(c, "cancelled", fmt.Sprintf("%s 的任务已停止", ev.Target), false, taskID, nil)
			if isExecPurpose(purpose) {
				if et := c.st.task(mstr(meta, "name")); et != nil {
					et.Status, et.Resume = tsQueued, true
				}
			} else {
				c.st.Failed = append(c.st.Failed, failedDelivery{Seq: ev.Seq, Target: ev.Target})
			}
			return
		}
		s.failDelivery(c, ev, fmt.Sprintf("%s 的任务被取消", ev.Target))
		s.afterFailure(c)
	default:
		why := t.Error
		if why == "" {
			why = t.Status
		}
		if t.Status == store.StatusInterrupted {
			s.failDeliveryAs(c, ev, "interrupted", fmt.Sprintf("%s 的任务被中断：%s", ev.Target, why))
		} else {
			s.failDeliveryAs(c, ev, "failed", fmt.Sprintf("%s 的任务失败：%s", ev.Target, why))
		}
		s.afterFailure(c)
	}
}

func (s *Scheduler) afterFailure(c *gctx) {
	s.startQueued(c)
}

func (s *Scheduler) reply(c *gctx, ev *store.GroupEvent, purpose, text string) {
	switch {
	case isExecPurpose(purpose):
		s.execReply(c, ev, purpose, text)
	case purpose == "plan":
		s.planReply(c, ev, text)
	case purpose == "dispatch":
		s.dispatchReply(c, ev, text)
	case purpose == "review" || purpose == "review-final":
		s.reviewReply(c, ev, text)
	case purpose == "peer-review":
		s.post(c, "review", ev.Target, c.g.Host, ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
	case purpose == "merge":
		s.mergeReply(c, ev, text)
	default:
		s.chatReply(c, ev, text)
	}
}

// blockFail answers a reply whose structured block was missing or broken: the
// error goes back to the sender (design §6), until block_retry runs out.
func (s *Scheduler) blockFail(c *gctx, ev *store.GroupEvent, key string, errs []string, text string) {
	note := strings.Join(errs, "\n")
	s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, map[string]any{"block_error": true})
	if c.st.Retry[key] >= c.set.BlockRetry {
		c.st.Retry[key] = 0
		s.system(c, "block_error", fmt.Sprintf("%s 的结构化块多次出错，已暂停：%s", ev.Target, note), true, ev.TaskID, nil)
		s.pause(c)
		return
	}
	c.st.Retry[key]++
	s.system(c, "block_error", fmt.Sprintf("%s 的回复格式有误，已请它重写：%s", ev.Target, note), false, ev.TaskID, nil)
	meta := metaMap(ev.Meta)
	purpose := mstr(meta, "purpose")
	d := dspec{Target: ev.Target, Sender: "system", Root: ev.Root, Depth: ev.Depth, Body: note, Fix: true,
		Purpose: purpose, Meta: map[string]any{}}
	if isExecPurpose(purpose) {
		d.Purpose = "execfix"
		d.Meta["name"] = meta["name"]
	}
	if _, ok := s.deliver(c, d); !ok {
		c.g.NeedsYou = true
	}
}

func (s *Scheduler) pause(c *gctx) {
	if c.g.Phase != PhasePaused {
		c.st.PrevPhase = c.g.Phase
		s.setPhase(c, PhasePaused)
	}
	c.g.NeedsYou = true
}

// chatReply handles an ordinary discussion turn.
func (s *Scheduler) chatReply(c *gctx, ev *store.GroupEvent, text string) {
	rs := c.st.root(ev.Root)
	// The host may hand in the plan on its own while discussing: a valid plan
	// block counts even without a separate plan request (design 5).
	if c.g.Phase == PhaseDiscuss && ev.Target == c.g.Host && ev.Round == c.st.Round &&
		ev.Root == s.d.Store.GroupLastRoot(c.g.ID) && !IsQuiet(text) {
		blocks := ParseBlocks(text, c.names())
		if len(blocks.Assigns) > 0 && len(blocks.Errors) == 0 {
			c.st.ExecRoot = ev.Root
			c.st.PlanText = strings.TrimSpace(stripBlocks(text))
			s.setPhase(c, PhaseExecute)
			s.dispatchReply(c, ev, text)
			return
		}
	}
	if IsQuiet(text) {
		s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, map[string]any{"quiet": true})
	} else {
		s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
		mn := ParseMentions(text, c.names())
		if mn.User {
			c.g.NeedsYou = true
			rs.AtUser = true
		}
		var targets []string
		if mn.All {
			targets = c.names()
		} else {
			targets = mn.Names
		}
		var out []string
		for _, n := range targets {
			// No ping-pong: whoever handed us the word does not get it back.
			if n == ev.Target || n == ev.Sender {
				continue
			}
			out = append(out, n)
		}
		if len(out) > 0 {
			s.fanout(c, ev.Root, ev.Target, out, ev.Hop+1, ev.Depth)
		}
	}
	s.roundEnded(c, ev.Root)
}

// fanout hands the word to several members, subject to the round's limits.
func (s *Scheduler) fanout(c *gctx, root int64, from string, targets []string, hop, depth int) {
	rs := c.st.root(root)
	replies := s.d.Store.GroupCountReplies(c.g.ID, root)
	if hop > rs.HopFloor+c.set.MaxHops || replies >= rs.ReplyFloor+c.set.MaxReplies {
		if !rs.Limited {
			rs.Limited = true
			s.system(c, "limit", fmt.Sprintf("本轮讨论已达上限（%d 跳 / %d 条回复），已停下", c.set.MaxHops, c.set.MaxReplies),
				true, "", map[string]any{"can_continue": rs.Continues < c.set.MaxContinue})
		}
		rs.Deferred = append(rs.Deferred, deferred{From: from, Targets: targets, Hop: hop})
		return
	}
	for _, n := range targets {
		s.deliver(c, dspec{Target: n, Sender: from, Root: root, Hop: hop, Depth: depth, Purpose: "chat"})
	}
}

// Ordinary conversation goes quiet once all handoffs have answered.
func (s *Scheduler) roundEnded(c *gctx, root int64) {
	if c.g.Phase != PhaseDiscuss {
		return
	}
	latest := s.d.Store.GroupLastRoot(c.g.ID)
	if c.g.NeedsYou || c.st.root(latest).PlanAsked || s.d.Store.GroupOutstanding(c.g.ID, latest) > 0 {
		return
	}
	s.setPhase(c, PhaseIdle)
}

// planReply parses the host's plan.
func (s *Scheduler) planReply(c *gctx, ev *store.GroupEvent, text string) {
	b := ParseBlocks(text, c.names())
	if len(b.Plans) == 0 {
		errs := b.Errors
		if len(errs) == 0 {
			errs = []string{"回复里没有找到 rymesh-plan 块"}
		}
		s.blockFail(c, ev, "plan", errs, text)
		return
	}
	p := b.Plans[len(b.Plans)-1]
	c.st.Retry["plan"] = 0
	s.post(c, "plan", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, p.Body, map[string]any{"title": p.Title})
	if c.g.Phase == PhaseDiscuss || c.g.Phase == PhaseAwaitingApproval {
		s.setPhase(c, PhaseAwaitingApproval)
		c.g.NeedsYou = true
	}
}

// ---------------------------------------------------------------------------
// Execution

var nonName = regexp.MustCompile(`[^a-z0-9-]+`)

func (s *Scheduler) uniqueName(c *gctx, want, member string) string {
	base := strings.Trim(nonName.ReplaceAllString(strings.ToLower(want), "-"), "-")
	if base == "" {
		base = member
	}
	if len(base) > 36 {
		base = strings.Trim(base[:36], "-")
	}
	name := base
	for i := 2; c.st.task(name) != nil; i++ {
		name = fmt.Sprintf("%s-%d", base, i)
	}
	return name
}

// dispatchReply turns the host's rymesh-assign blocks into tasks.
func (s *Scheduler) dispatchReply(c *gctx, ev *store.GroupEvent, text string) {
	b := ParseBlocks(text, c.names())
	if len(b.Assigns) == 0 || len(b.Errors) > 0 {
		errs := b.Errors
		if len(errs) == 0 {
			errs = []string{"回复里没有找到 rymesh-assign 块"}
		}
		s.blockFail(c, ev, "dispatch", errs, text)
		return
	}
	c.st.Retry["dispatch"] = 0
	s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
	s.addAssigns(c, ev.Target, "", 1, b.Assigns)
	s.startQueued(c)
}

func (s *Scheduler) addAssigns(c *gctx, assigner, parent string, depth int, as []Assign) {
	batch := 0
	for _, a := range as {
		t := &ExecTask{Name: s.uniqueName(c, a.Name, a.To), Member: a.To, Parent: parent, Assigner: assigner,
			Depth: depth, Task: strings.TrimSpace(a.Task), Want: a.Worktree, Status: tsQueued, Round: c.st.Round}
		c.st.Tasks = append(c.st.Tasks, t)
		if p := c.st.task(parent); p != nil {
			p.Children = append(p.Children, t.Name)
		}
		batch++
	}
}

func (s *Scheduler) countStatus(c *gctx, status string) int {
	n := 0
	for _, t := range c.st.Tasks {
		if t.Status == status {
			n++
		}
	}
	return n
}

// startQueued starts queued execution tasks up to max_parallel (one at a time
// outside a git repository).
func (s *Scheduler) startQueued(c *gctx) {
	if c.g.Phase != PhaseExecute {
		return
	}
	isGit := repoTop(c.g.Cwd) != ""
	limit := c.set.MaxParallel
	if !isGit {
		limit = 1
	}
	running := s.countStatus(c, tsRunning)
	queued := s.countStatus(c, tsQueued)
	if queued == 0 {
		return
	}
	free := limit - running
	if free <= 0 {
		return
	}
	n := queued
	if n > free {
		n = free
	}
	if !isGit && !c.st.NoGitNotice && queued > 1 {
		c.st.NoGitNotice = true
		s.system(c, "no_git", "群目录不是 git 仓库，没法给每个任务建独立副本，执行任务将一个接一个地做", false, "", nil)
	}
	started := 0
	for _, t := range c.st.Tasks {
		if started >= n {
			break
		}
		if t.Status != tsQueued {
			continue
		}
		started++
		s.startTask(c, t, isGit)
	}
}

func (s *Scheduler) startTask(c *gctx, t *ExecTask, isGit bool) {
	m := c.member(t.Member)
	if m == nil {
		t.Status = tsFailed
		s.system(c, "failed", fmt.Sprintf("执行成员 %s 已不在群里", t.Member), true, "", nil)
		return
	}
	if t.ExecSession == "" {
		if isGit {
			wname := t.Name
			if c.st.Round > 0 {
				wname = fmt.Sprintf("r%d-%s", c.st.Round, t.Name)
			}
			wi, err := addWorktree(c.g.Cwd, c.g.ID, wname)
			if err != nil {
				t.Status = tsFailed
				s.system(c, "worktree_failed", fmt.Sprintf("建独立副本失败（%s）：%v", t.Name, err), true, "", nil)
				return
			}
			t.Path, t.Cwd, t.Branch, t.Base = wi.Path, wi.Cwd, wi.Branch, wi.Base
			c.st.WorktreeSeen = true
		} else {
			t.Cwd = c.g.Cwd
		}
		sess := &store.Session{Agent: m.Agent, Cwd: t.Cwd, Title: store.TruncateTitle(fmt.Sprintf("%s · %s", c.g.Title, t.Name), 120),
			Source: "group", Hidden: true}
		if err := s.d.Store.CreateSession(sess); err != nil {
			t.Status = tsFailed
			s.system(c, "failed", fmt.Sprintf("创建执行会话失败：%v", err), true, "", nil)
			return
		}
		ms := parseMemberSettings(m.Settings)
		if ms.Model != "" || ms.Effort != "" {
			_, _ = s.d.Store.UpdateSessionSettings(sess.ID, func(x *store.SessionSettings) { x.Model, x.Effort = ms.Model, ms.Effort })
		}
		t.ExecSession = sess.ID
	}
	d := dspec{Target: t.Member, Sender: t.Assigner, Root: c.st.ExecRoot, Depth: t.Depth, Purpose: "assign",
		Kind: "assign", Body: t.Task,
		Meta: map[string]any{"name": t.Name, "worktree_path": t.Path, "branch": t.Branch, "exec_session_id": t.ExecSession}}
	if t.Resume {
		t.Resume = false
		d.Purpose, d.Kind = "continue", "deliver"
	}
	t.Status = tsRunning
	if _, ok := s.deliver(c, d); !ok {
		if t.Status == tsRunning {
			t.Status = tsFailed
		}
	}
}

// execReply handles an execution turn: a report, a sub-assignment, or a
// rework result.
func (s *Scheduler) execReply(c *gctx, ev *store.GroupEvent, purpose, text string) {
	meta := metaMap(ev.Meta)
	t := c.st.task(mstr(meta, "name"))
	if t == nil {
		s.system(c, "failed", fmt.Sprintf("找不到执行任务 %s", mstr(meta, "name")), true, ev.TaskID, nil)
		return
	}
	b := ParseBlocks(text, c.names())
	if len(b.Errors) > 0 {
		s.blockFail(c, ev, "exec:"+t.Name, b.Errors, text)
		return
	}
	c.st.Retry["exec:"+t.Name] = 0
	if len(b.Assigns) > 0 {
		if t.Depth >= c.set.MaxDepth {
			s.system(c, "depth_limit", fmt.Sprintf("%s 想再派活，但派活层数已到上限（%d），已忽略", t.Name, c.set.MaxDepth), false, ev.TaskID, nil)
		} else {
			s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
			s.addAssigns(c, t.Member, t.Name, t.Depth+1, b.Assigns)
			t.Status = tsWaitingChildren
			s.startQueued(c)
			return
		}
	}
	dir := t.Path
	if dir == "" {
		dir = c.g.Cwd
	}
	t.DiffStat = diffStat(dir, t.Base)
	t.Report, t.Status = text, tsReported
	target := t.Assigner
	s.post(c, "report", ev.Target, target, ev.Root, ev.Hop, ev.Depth, ev.TaskID, text,
		map[string]any{"diff_stat": t.DiffStat, "name": t.Name})
	s.reported(c, t)
}

// reported moves on after a task handed in its report.
func (s *Scheduler) reported(c *gctx, t *ExecTask) {
	if t.Parent != "" {
		if p := c.st.task(t.Parent); p != nil && p.Status == tsWaitingChildren {
			all := true
			var parts []string
			for _, n := range p.Children {
				ch := c.st.task(n)
				if ch == nil || ch.Status != tsReported && ch.Status != tsPassed {
					all = false
					break
				}
				parts = append(parts, pr("child", ch.Name, ch.Member, clip(ch.Report, 3000)))
			}
			if all {
				p.Status = tsRunning
				s.deliver(c, dspec{Target: p.Member, Sender: "system", Root: c.st.ExecRoot, Depth: p.Depth,
					Purpose: "subreport", Body: strings.Join(parts, "\n\n"), Meta: map[string]any{"name": p.Name}})
			}
		}
	}
	s.startQueued(c)
	s.maybeReview(c)
}

func (s *Scheduler) topLevel(c *gctx) []*ExecTask {
	var out []*ExecTask
	for _, t := range c.st.Tasks {
		if t.Parent == "" {
			out = append(out, t)
		}
	}
	return out
}

// maybeReview asks the host to review once every task has reported.
func (s *Scheduler) maybeReview(c *gctx) {
	if c.g.Phase != PhaseExecute || len(c.st.Tasks) == 0 {
		return
	}
	for _, t := range c.st.Tasks {
		if t.Status != tsReported && t.Status != tsPassed {
			return
		}
	}
	s.setPhase(c, PhaseReview)
	s.deliver(c, dspec{Target: c.g.Host, Sender: "system", Root: c.st.ExecRoot, Purpose: "review"})
}

func (s *Scheduler) resolveTargets(c *gctx, to string) []*ExecTask {
	var out []*ExecTask
	for _, t := range s.topLevel(c) {
		if t.Name == to {
			return []*ExecTask{t}
		}
	}
	for _, t := range s.topLevel(c) {
		if t.Member == to && t.Status == tsReported {
			out = append(out, t)
		}
	}
	return out
}

// reviewReply applies the host's verdicts.
func (s *Scheduler) reviewReply(c *gctx, ev *store.GroupEvent, text string) {
	b := ParseBlocks(text, c.names())
	if mstr(metaMap(ev.Meta), "purpose") == "review" && len(b.Reviews) == 0 && len(b.Errors) == 0 {
		var reviews []dspec
		for _, member := range ParseMentions(text, c.names()).Names {
			if member == c.g.Host {
				continue
			}
			var tasks []string
			for _, task := range c.st.Tasks {
				if task.Member != member && task.Status == tsReported {
					tasks = append(tasks, fmt.Sprintf("- %s (%s): %s\n%s", task.Name, task.Member, task.Path, clip(task.Report, 2000)))
				}
			}
			if len(tasks) > 0 {
				reviews = append(reviews, dspec{Target: member, Sender: c.g.Host, Root: ev.Root,
					Purpose: "peer-review", Body: strings.Join(tasks, "\n")})
			}
		}
		if len(reviews) > 0 {
			s.post(c, "review", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
			for _, review := range reviews {
				s.deliver(c, review)
			}
			s.finishPeerReview(c, ev.Root)
			return
		}
	}
	errs := b.Errors
	if len(b.Reviews) == 0 && len(errs) == 0 {
		errs = []string{"回复里没有找到 rymesh-review 块"}
	}
	type verdict struct {
		r     Review
		tasks []*ExecTask
	}
	var vs []verdict
	covered := map[string]bool{}
	allPass := false
	for _, r := range b.Reviews {
		if r.Verdict == "pass" && r.To == "" {
			allPass = true
			vs = append(vs, verdict{r: r, tasks: s.topLevel(c)})
			continue
		}
		ts := s.resolveTargets(c, r.To)
		if len(ts) == 0 {
			errs = append(errs, fmt.Sprintf("rymesh-review 的 to: %s 不是任何执行任务或成员", r.To))
			continue
		}
		vs = append(vs, verdict{r: r, tasks: ts})
	}
	if allPass {
		for _, v := range vs {
			if v.r.Verdict == "rework" {
				// "pass everything" next to a rework is contradictory.
				errs = append(errs, "既写了不带 to 的 pass（全部通过），又写了 rework，请只保留一种")
				break
			}
		}
	}
	if len(errs) == 0 {
		for _, v := range vs {
			for _, t := range v.tasks {
				covered[t.Name] = true
			}
		}
		for _, t := range s.topLevel(c) {
			if !covered[t.Name] {
				errs = append(errs, fmt.Sprintf("任务 %s 还没有审查结论", t.Name))
			}
		}
	}
	if len(errs) > 0 {
		s.blockFail(c, ev, "review", errs, text)
		return
	}
	c.st.Retry["review"] = 0
	var rework []*ExecTask
	notes := map[string]string{}
	for _, v := range vs {
		to := v.r.To
		s.post(c, "review", ev.Target, to, ev.Root, ev.Hop, ev.Depth, ev.TaskID, v.r.Note,
			map[string]any{"verdict": v.r.Verdict, "to": to, "note": v.r.Note})
		for _, t := range v.tasks {
			if v.r.Verdict == "rework" {
				rework = append(rework, t)
				notes[t.Name] = v.r.Note
			}
		}
	}
	if len(rework) == 0 {
		for _, t := range c.st.Tasks {
			t.Status = tsPassed
		}
		s.finish(c, ev, text)
		return
	}
	for _, t := range rework {
		if t.Rework >= c.set.MaxRework {
			s.system(c, "rework_limit", fmt.Sprintf("任务 %s 已被打回 %d 次，达到上限，已暂停等你处理", t.Name, t.Rework), true, ev.TaskID, nil)
			t.Status = tsReported
			s.pause(c)
			return
		}
	}
	// Tasks that passed stay passed; the rest run again in their own session
	// and worktree.
	for _, t := range s.topLevel(c) {
		if !containsTask(rework, t) {
			t.Status = tsPassed
		}
	}
	s.setPhase(c, PhaseExecute)
	for _, t := range rework {
		t.Rework++
		t.Status = tsRunning
		note := notes[t.Name]
		if _, ok := s.deliver(c, dspec{Target: t.Member, Sender: ev.Target, Root: c.st.ExecRoot, Depth: t.Depth,
			Purpose: "rework", Body: note, Meta: map[string]any{"name": t.Name}}); !ok && t.Status == tsRunning {
			t.Status = tsFailed
		}
	}
}

func (s *Scheduler) finishPeerReview(c *gctx, root int64) {
	if c.g.Phase != PhaseReview || root != c.st.ExecRoot {
		return
	}
	pending, err := s.d.Store.GroupUnanswered(c.g.ID)
	if err != nil {
		return
	}
	for _, ev := range pending {
		if ev.Root == root && mstr(metaMap(ev.Meta), "purpose") == "peer-review" {
			return
		}
	}
	s.deliver(c, dspec{Target: c.g.Host, Sender: "system", Root: root, Purpose: "review-final"})
}

func containsTask(ts []*ExecTask, t *ExecTask) bool {
	for _, x := range ts {
		if x == t {
			return true
		}
	}
	return false
}

// finish ends the round after every review passed: the group rests (idle)
// until the user starts the next round.
func (s *Scheduler) finish(c *gctx, ev *store.GroupEvent, text string) {
	if summary := strings.TrimSpace(stripBlocks(text)); summary != "" {
		s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, summary, nil)
	}
	c.st.Merged = false
	s.setPhase(c, PhaseIdle)
	var branches []string
	for _, t := range c.pendingTasks() {
		branches = append(branches, t.Branch)
	}
	body := "全部任务审查通过，本轮结束。"
	if len(branches) > 0 {
		body += fmt.Sprintf("各分支：%s。点「合并」交给主 Agent 合并。", strings.Join(branches, "、"))
	}
	s.system(c, "done", body, len(branches) > 0, "", map[string]any{"branches": branches})
}

func stripBlocks(text string) string {
	lines := strings.Split(text, "\n")
	var out []string
	in := false
	for _, ln := range lines {
		t := strings.TrimSpace(ln)
		if !in && strings.HasPrefix(t, "```rymesh-") {
			in = true
			continue
		}
		if in {
			if t == "```" {
				in = false
			}
			continue
		}
		out = append(out, ln)
	}
	return strings.Join(out, "\n")
}

// mergeReply records the host's merge report and cleans up what got merged.
func (s *Scheduler) mergeReply(c *gctx, ev *store.GroupEvent, text string) {
	s.post(c, "msg", ev.Target, "", ev.Root, ev.Hop, ev.Depth, ev.TaskID, text, nil)
	c.g.NeedsYou = false
	s.cleanupMerged(c)
}

func (s *Scheduler) cleanupMerged(c *gctx) {
	var cleaned []string
	for _, t := range c.allTasks() {
		if t.Branch == "" || t.Path == "" {
			continue
		}
		if !branchMerged(c.g.Cwd, t.Branch) {
			continue
		}
		if err := removeWorktree(c.g.Cwd, t.Path, t.Branch, false); err != nil {
			s.d.Log.Printf("group %s: cleanup %s: %v", c.g.ID, t.Name, err)
			continue
		}
		cleaned = append(cleaned, t.Name)
		t.Path, t.Branch = "", ""
	}
	left := false
	for _, t := range c.allTasks() {
		if t.Branch != "" {
			left = true
		}
	}
	if len(cleaned) > 0 && !left {
		c.st.Merged = true
	}
	if len(cleaned) > 0 {
		s.system(c, "cleanup", fmt.Sprintf("已清理已合并的独立副本：%s", strings.Join(cleaned, "、")), false, "", nil)
	}
}

// removeAllWorktrees force-removes every worktree of the group (deletion).
func (s *Scheduler) removeAllWorktrees(c *gctx) {
	for _, t := range c.allTasks() {
		if t.Path == "" && t.Branch == "" {
			continue
		}
		if err := removeWorktree(c.g.Cwd, t.Path, t.Branch, true); err != nil {
			s.d.Log.Printf("group %s: remove worktree %s: %v", c.g.ID, t.Name, err)
		}
	}
	_ = os.Remove(filepath.Join(c.g.Cwd, ".rymesh", "worktrees", c.g.ID))
}
