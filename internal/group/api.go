package group

import (
	"encoding/json"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"rymesh/internal/store"
)

// MemberReq describes a member to add.
type MemberReq struct {
	Name   string `json:"name"`
	Agent  string `json:"agent"`
	Model  string `json:"model"`
	Effort string `json:"effort"`
	Role   string `json:"role"`
}

type CreateReq struct {
	Title    string         `json:"title"`
	Cwd      string         `json:"cwd"`
	Members  []MemberReq    `json:"members"`
	Settings *SettingsPatch `json:"settings"`
}

type PatchReq struct {
	Title         *string        `json:"title"`
	Settings      *SettingsPatch `json:"settings"`
	AddMembers    []MemberReq    `json:"add_members"`
	RemoveMembers []string       `json:"remove_members"`
	Host          *string        `json:"host"`
	// MemberSettings sets the model and effort of existing members.
	MemberSettings map[string]MemberSettings `json:"member_settings"`
}

var effortRe = regexp.MustCompile(`^[a-z][a-z0-9_-]{0,23}$`)

var memberNameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,23}$`)

// newMembers validates member requests against the ones already present and
// creates their group sessions. host says whether one of them may be the host.
func (s *Scheduler) newMembers(c *gctx, title, cwd string, reqs []MemberReq, existing map[string]bool) ([]*store.GroupMember, error) {
	var out []*store.GroupMember
	count := map[string]int{}
	for _, r := range reqs {
		count[r.Agent]++
	}
	seen := map[string]int{}
	for _, r := range reqs {
		r.Agent = strings.ToLower(strings.TrimSpace(r.Agent))
		if r.Agent == "" {
			return nil, errf(400, "成员缺少 agent")
		}
		if !s.d.AgentAvailable(r.Agent) {
			return nil, errf(400, "Agent 不可用: %s", r.Agent)
		}
		name := strings.ToLower(strings.TrimSpace(r.Name))
		if name == "" {
			// Same agent several times: claude, claude2, claude3.
			seen[r.Agent]++
			name = r.Agent
			if seen[r.Agent] > 1 || existing[name] {
				for i := 2; ; i++ {
					name = fmt.Sprintf("%s%d", r.Agent, i)
					if !existing[name] {
						break
					}
				}
			}
		}
		if !memberNameRe.MatchString(name) || name == "all" || name == "user" || name == "system" {
			return nil, errf(400, "成员名只能用小写字母、数字和 -，且不能是 all/user/system: %s", name)
		}
		if existing[name] {
			return nil, errf(400, "成员名重复: %s", name)
		}
		existing[name] = true
		role := r.Role
		if role != "host" {
			role = "member"
		}
		sess := &store.Session{Agent: r.Agent, Cwd: cwd, Title: store.TruncateTitle(fmt.Sprintf("群·%s·%s", title, name), 120),
			Source: "group", Hidden: true}
		if err := s.d.Store.CreateSession(sess); err != nil {
			return nil, err
		}
		if r.Model != "" || r.Effort != "" {
			_, _ = s.d.Store.UpdateSessionSettings(sess.ID, func(x *store.SessionSettings) { x.Model, x.Effort = r.Model, r.Effort })
		}
		ms, _ := json.Marshal(MemberSettings{Model: r.Model, Effort: r.Effort})
		out = append(out, &store.GroupMember{Name: name, Agent: r.Agent, SessionID: sess.ID, Role: role, Settings: string(ms)})
	}
	return out, nil
}

func (s *Scheduler) Create(req CreateReq) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(req.Members) == 0 {
		return nil, errf(400, "群至少要有一个成员")
	}
	cwd, err := s.d.AllowedCWD(req.Cwd)
	if err != nil {
		return nil, errf(400, "%v", err)
	}
	title := store.TruncateTitle(req.Title, 80)
	if title == "" {
		title = "新群"
	}
	set := DefaultSettings()
	req.Settings.apply(&set)
	if set.Profile != "" {
		ok := false
		for _, m := range req.Members {
			if s.d.ValidProfile(strings.ToLower(m.Agent), set.Profile) {
				ok = true
			}
		}
		if !ok {
			return nil, errf(400, "未知执行配置: %s", set.Profile)
		}
	}
	// Exactly one host: the first marked one, else the first member.
	hosts := 0
	for i := range req.Members {
		if req.Members[i].Role == "host" {
			hosts++
		}
	}
	if hosts > 1 {
		return nil, errf(400, "主 Agent 只能有一个")
	}
	if hosts == 0 {
		req.Members[0].Role = "host"
	}
	mem, err := s.newMembers(nil, title, cwd, req.Members, map[string]bool{})
	if err != nil {
		return nil, err
	}
	sb, _ := json.Marshal(set)
	g := &store.Group{Title: title, Cwd: cwd, Phase: PhaseIdle, Settings: string(sb)}
	for _, m := range mem {
		if m.Role == "host" {
			g.Host = m.Name
		}
	}
	if err := s.d.Store.CreateGroup(g, mem); err != nil {
		for _, m := range mem {
			s.d.DeleteSession(m.SessionID)
		}
		return nil, err
	}
	return s.viewOf(g.ID)
}

func (s *Scheduler) Patch(id string, req PatchReq) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	// Validate everything before changing anything.
	if err := req.Settings.validate(); err != nil {
		return nil, err
	}
	if req.Settings != nil && req.Settings.Profile != nil && *req.Settings.Profile != "" {
		ok := false
		for _, m := range c.mem {
			if s.d.ValidProfile(m.Agent, *req.Settings.Profile) {
				ok = true
			}
		}
		for _, a := range req.AddMembers {
			if s.d.ValidProfile(strings.ToLower(a.Agent), *req.Settings.Profile) {
				ok = true
			}
		}
		if !ok {
			return nil, errf(400, "未知执行配置: %s", *req.Settings.Profile)
		}
	}
	newHost := ""
	if req.Host != nil {
		newHost = strings.ToLower(strings.TrimSpace(*req.Host))
		if newHost != "" && newHost != c.g.Host {
			if c.member(newHost) == nil {
				return nil, errf(404, "没有这个成员: %s", newHost)
			}
			// The host dispatches and reviews the running execution: handing
			// that over mid-way would leave the plan and the reviews split.
			ph := c.g.Phase
			if ph == PhasePaused {
				ph = c.st.PrevPhase
			}
			if ph == PhaseExecute || ph == PhaseReview {
				return nil, errf(409, "执行或评审阶段不能更换主 Agent，等这一轮结束后再换")
			}
		} else {
			newHost = ""
		}
	}
	for name, ms := range req.MemberSettings {
		if c.member(strings.ToLower(name)) == nil {
			return nil, errf(404, "没有这个成员: %s", name)
		}
		if (ms.Model != "" && (len(ms.Model) > 120 || strings.HasPrefix(ms.Model, "-"))) ||
			(ms.Effort != "" && !effortRe.MatchString(ms.Effort)) {
			return nil, errf(400, "模型或推理强度格式不对")
		}
	}
	if req.Title != nil {
		if t := store.TruncateTitle(*req.Title, 80); t != "" {
			c.g.Title = t
		}
	}
	if req.Settings != nil {
		before := c.set
		req.Settings.apply(&c.set)
		sb, _ := json.Marshal(c.set)
		c.g.Settings = string(sb)
		if c.set != before {
			s.system(c, "settings_changed", "群设置已更新", false, "", nil)
		}
	}
	if newHost != "" {
		if old := c.member(c.g.Host); old != nil {
			old.Role = "member"
			_ = s.d.Store.SetGroupMemberRole(id, old.Name, "member")
		}
		nm := c.member(newHost)
		nm.Role = "host"
		_ = s.d.Store.SetGroupMemberRole(id, newHost, "host")
		c.g.Host = newHost
		s.system(c, "host_changed", fmt.Sprintf("主 Agent 已改为 %s", newHost), false, "", map[string]any{"host": newHost})
	}
	for name, ms := range req.MemberSettings {
		m := c.member(strings.ToLower(name))
		if parseMemberSettings(m.Settings) == ms {
			continue
		}
		mb, _ := json.Marshal(ms)
		m.Settings = string(mb)
		_ = s.d.Store.SetGroupMemberSettings(id, m.Name, m.Settings)
		s.syncMemberSessions(c, m)
		s.system(c, "settings_changed", fmt.Sprintf("%s 的模型设置已更新", m.Name), false, "", map[string]any{"member": m.Name})
	}
	for _, name := range req.RemoveMembers {
		name = strings.ToLower(name)
		m := c.member(name)
		if m == nil {
			return nil, errf(404, "没有这个成员: %s", name)
		}
		if name == c.g.Host {
			return nil, errf(409, "不能移除主 Agent")
		}
		if len(c.mem) <= 1 {
			return nil, errf(409, "群里至少留一个成员")
		}
		if act, _ := s.d.Store.GroupActiveTargets(id); len(act[name]) > 0 {
			return nil, errf(409, "%s 还有任务在跑，先停止再移除", name)
		}
		for _, t := range c.st.Tasks {
			if t.Member == name && t.Status != tsPassed {
				return nil, errf(409, "%s 还有未完成的执行任务", name)
			}
		}
		if err := s.d.Store.RemoveGroupMember(id, name); err != nil {
			return nil, err
		}
		s.d.DeleteSession(m.SessionID)
		s.system(c, "member_removed", fmt.Sprintf("%s 已被移出群", name), false, "", nil)
		var rest []*store.GroupMember
		for _, x := range c.mem {
			if x != m {
				rest = append(rest, x)
			}
		}
		c.mem = rest
	}
	if len(req.AddMembers) > 0 {
		existing := map[string]bool{}
		for _, m := range c.mem {
			existing[m.Name] = true
		}
		for i := range req.AddMembers {
			req.AddMembers[i].Role = "member"
		}
		add, err := s.newMembers(c, c.g.Title, c.g.Cwd, req.AddMembers, existing)
		if err != nil {
			return nil, err
		}
		for _, m := range add {
			m.GroupID = id
			// A newcomer starts from "now": it gets the history only through
			// what is said after it joins.
			m.LastSeenSeq = 0
			if err := s.d.Store.AddGroupMember(m); err != nil {
				return nil, err
			}
			s.system(c, "member_added", fmt.Sprintf("%s 加入了群", m.Name), false, "", nil)
		}
	}
	s.save(c)
	return s.viewOf(id)
}

// syncMemberSessions copies a member's model/effort to its group session and
// to the execution sessions of its tasks (the normal per-conversation
// settings the launcher reads on every task).
func (s *Scheduler) syncMemberSessions(c *gctx, m *store.GroupMember) {
	ms := parseMemberSettings(m.Settings)
	apply := func(sid string) {
		if sid == "" {
			return
		}
		_, _ = s.d.Store.UpdateSessionSettings(sid, func(x *store.SessionSettings) { x.Model, x.Effort = ms.Model, ms.Effort })
	}
	apply(m.SessionID)
	for _, t := range c.st.Tasks {
		if t.Member == m.Name {
			apply(t.ExecSession)
		}
	}
}

func (s *Scheduler) Delete(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return err
	}
	s.cancelAll(c)
	s.removeAllWorktrees(c)
	var sessions []string
	for _, m := range c.mem {
		sessions = append(sessions, m.SessionID)
	}
	for _, t := range c.allTasks() {
		if t.ExecSession != "" {
			sessions = append(sessions, t.ExecSession)
		}
	}
	if err := s.d.Store.DeleteGroup(id); err != nil {
		return err
	}
	for _, sid := range sessions {
		s.d.DeleteSession(sid)
	}
	return nil
}

// cancelAll stops every live task of the group's sessions.
func (s *Scheduler) cancelAll(c *gctx) {
	var ids []string
	for _, m := range c.mem {
		ids = append(ids, m.SessionID)
	}
	for _, t := range c.allTasks() {
		if t.ExecSession != "" {
			ids = append(ids, t.ExecSession)
		}
	}
	tasks, _ := s.d.Store.TasksForSessions(ids, 500)
	for _, t := range tasks {
		switch t.Status {
		case store.StatusPending, store.StatusRunning, store.StatusWaitingInput:
			s.d.CancelTask(t)
		}
	}
}

// ---------------------------------------------------------------------------
// Views

func (s *Scheduler) viewOf(id string) (*GroupView, error) {
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	return s.view(c), nil
}

// View is the API shape of one group.
func (s *Scheduler) View(id string) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.viewOf(id)
}

// List is the group list, newest activity first.
func (s *Scheduler) List() []*GroupView {
	s.mu.Lock()
	defer s.mu.Unlock()
	gs, _ := s.d.Store.ListGroups()
	out := make([]*GroupView, 0, len(gs))
	for _, g := range gs {
		if c, err := s.load(g.ID); err == nil {
			out = append(out, s.view(c))
		}
	}
	return out
}

func (s *Scheduler) view(c *gctx) *GroupView {
	active, _ := s.d.Store.GroupActiveTargets(c.g.ID)
	failed := map[string]bool{}
	for _, f := range c.st.Failed {
		failed[f.Target] = true
	}
	queuedExec := map[string]bool{}
	for _, t := range c.st.Tasks {
		if t.Status == tsQueued {
			queuedExec[t.Member] = true
		}
		if t.Status == tsFailed {
			failed[t.Member] = true
		}
	}
	v := &GroupView{ID: c.g.ID, Title: c.g.Title, Cwd: c.g.Cwd, Phase: c.g.Phase, Host: c.g.Host,
		Settings: c.set, ApprovedPlanSeq: c.g.ApprovedPlanSeq, LastSeq: s.d.Store.GroupLastSeq(c.g.ID),
		NeedsYou: c.g.NeedsYou, Merged: c.st.Merged, Round: c.st.Round, PendingBranches: []string{}, Unread: s.d.Store.GroupUnread(c.g), CreatedAt: c.g.CreatedAt, UpdatedAt: c.g.UpdatedAt,
		Members: []MemberView{}}
	for _, t := range c.pendingTasks() {
		v.PendingBranches = append(v.PendingBranches, t.Branch)
	}
	for _, t := range c.st.Tasks {
		v.Progress.Total++
		if t.Status == tsReported || t.Status == tsPassed {
			v.Progress.Done++
		}
	}
	for _, m := range c.mem {
		state := "idle"
		sts := active[m.Name]
		switch {
		case has(sts, store.StatusWaitingInput):
			state = "approval"
		case has(sts, store.StatusRunning):
			state = "running"
		case has(sts, store.StatusPending), queuedExec[m.Name]:
			state = "queued"
		case failed[m.Name]:
			state = "failed"
		}
		v.Members = append(v.Members, MemberView{Name: m.Name, Agent: m.Agent, SessionID: m.SessionID,
			Role: m.Role, Settings: parseMemberSettings(m.Settings), State: state})
	}
	return v
}

func has(ss []string, x string) bool {
	for _, s := range ss {
		if s == x {
			return true
		}
	}
	return false
}

// MarkRead moves the user's read cursor up to seq.
func (s *Scheduler) MarkRead(id string, seq int64) {
	_ = s.d.Store.MarkGroupRead(id, seq)
}

// ---------------------------------------------------------------------------
// User actions

// Send records a user message and hands it to whoever it names (the host when
// nobody is named). A repeated request id returns the first event.
func (s *Scheduler) Send(id, text, requestID string) (ev *store.GroupEvent, duplicate bool, err error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil, false, errf(400, "消息不能为空")
	}
	if len(text) > 256<<10 {
		return nil, false, errf(413, "消息过长（上限 256 KiB）")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, false, err
	}
	if old, err := s.d.Store.GroupEventByRequest(id, requestID); err == nil && old != nil {
		return old, true, nil
	}
	meta := map[string]any{}
	if requestID != "" {
		meta["request_id"] = requestID
	}
	if c.g.Phase == PhaseAwaitingApproval {
		// A new message sets the pending plan aside: it stays in history as
		// dismissed (adoptable later) and the message opens the next round.
		if plan := s.d.Store.GroupLatestPlan(id); plan != nil {
			s.post(c, "approve", "user", "", 0, 0, 0, "", "",
				map[string]any{"approved": false, "plan_seq": plan.Seq, "mode": "dismissed"})
		}
		s.setPhase(c, PhaseIdle)
	}
	if c.g.Phase == PhaseIdle {
		s.startRound(c, text)
	}
	ev = s.post(c, "msg", "user", "", 0, 0, 0, "", text, meta)
	if ev.Seq == 0 {
		return nil, false, errf(500, "保存消息失败")
	}
	_ = s.d.Store.SetGroupEventRoot(ev.Seq, ev.Seq)
	ev.Root = ev.Seq
	c.g.NeedsYou = false
	if c.g.Phase != PhasePaused {
		mn := ParseMentions(text, c.names())
		targets := mn.Names
		if mn.All {
			targets = c.names()
		}
		if len(targets) == 0 {
			targets = []string{c.g.Host}
		}
		for _, n := range targets {
			s.deliver(c, dspec{Target: n, Sender: "user", Root: ev.Seq, Hop: 1, Purpose: "chat"})
		}
	} else {
		s.system(c, "paused_msg", "群已暂停，消息已记录，恢复后才会交给成员", false, "", nil)
	}
	s.save(c)
	return ev, false, nil
}

// RequestPlan asks the host for the plan now.
func (s *Scheduler) RequestPlan(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return err
	}
	if c.g.Phase != PhaseIdle && c.g.Phase != PhaseDiscuss && c.g.Phase != PhaseAwaitingApproval {
		return errf(409, "当前阶段（%s）不能再要方案", phaseLabel(c.g.Phase))
	}
	root := s.d.Store.GroupLastRoot(id)
	if root == 0 {
		return errf(409, "还没有讨论内容，先发一条消息")
	}
	rs := c.st.root(root)
	if c.g.Phase == PhaseIdle {
		s.setPhase(c, PhaseDiscuss)
	}
	rs.PlanAsked = true
	rs.Limited = false
	c.g.NeedsYou = false
	s.deliver(c, dspec{Target: c.g.Host, Sender: "user", Root: root, Purpose: "plan"})
	s.save(c)
	return nil
}

type ApproveReq struct {
	PlanSeq    int64  `json:"plan_seq"`
	EditedText string `json:"edited_text"`
	Reject     bool   `json:"reject"`
	Note       string `json:"note"`
	// Mode is "execute" (default) or "adopt": adopt ends the round with the
	// plan as its result, nothing is dispatched.
	Mode string `json:"mode"`
}

// Approve is the only way a plan becomes approved: it needs the user's call.
func (s *Scheduler) Approve(id string, req ApproveReq) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if !req.Reject && strings.TrimSpace(req.Mode) == "adopt" && c.g.Phase != PhaseAwaitingApproval {
		return s.adoptDismissed(c, id, req.PlanSeq)
	}
	if c.g.Phase != PhaseAwaitingApproval {
		return nil, errf(409, "群现在不在待批准阶段")
	}
	if !req.Reject && s.planDismissed(id, req.PlanSeq) != "" {
		return nil, errf(409, "该方案已被略过，只能采纳")
	}
	plan := s.d.Store.GroupLatestPlan(id)
	if plan == nil {
		return nil, errf(409, "还没有方案")
	}
	if !req.Reject && req.PlanSeq != plan.Seq {
		return nil, errf(409, "方案已有新版本（#%d），请刷新后再批准", plan.Seq)
	}
	mode := strings.TrimSpace(req.Mode)
	if mode == "" {
		mode = "execute"
	}
	if mode != "execute" && mode != "adopt" {
		return nil, errf(400, "mode 只能是 adopt 或 execute")
	}
	c.g.NeedsYou = false
	if req.Reject {
		note := strings.TrimSpace(req.Note)
		ev := s.post(c, "approve", "user", "", 0, 0, 0, "", note, map[string]any{"approved": false, "plan_seq": plan.Seq, "note": note})
		_ = s.d.Store.SetGroupEventRoot(ev.Seq, ev.Seq)
		s.setPhase(c, PhaseDiscuss)
		rs := c.st.root(ev.Seq)
		rs.PlanAsked = true
		s.deliver(c, dspec{Target: c.g.Host, Sender: "user", Root: ev.Seq, Purpose: "plan", Body: note})
		s.save(c)
		return s.viewOf(id)
	}
	text := plan.Body
	edited := false
	if t := strings.TrimSpace(req.EditedText); t != "" && t != strings.TrimSpace(plan.Body) {
		text, edited = t, true
	}
	ev := s.post(c, "approve", "user", "", 0, 0, 0, "", text,
		map[string]any{"approved": true, "plan_seq": plan.Seq, "edited": edited, "mode": mode})
	_ = s.d.Store.SetGroupEventRoot(ev.Seq, ev.Seq)
	c.g.ApprovedPlanSeq = plan.Seq
	c.st.PlanText = text
	if mode == "adopt" {
		// The plan itself is the result: the round ends here.
		s.setPhase(c, PhaseIdle)
		s.save(c)
		return s.viewOf(id)
	}
	c.st.ExecRoot = ev.Seq
	c.archiveTasks()
	c.st.Retry = map[string]int{}
	s.setPhase(c, PhaseExecute)
	s.deliver(c, dspec{Target: c.g.Host, Sender: "user", Root: ev.Seq, Hop: 1, Purpose: "dispatch"})
	s.save(c)
	return s.viewOf(id)
}

// planDismissed reports the state of a plan that was set aside: "dismissed",
// "adopted" (set aside, then adopted later) or "" (never set aside).
func (s *Scheduler) planDismissed(id string, planSeq int64) string {
	evs, _ := s.d.Store.GroupEventsOfKind(id, "approve")
	state := ""
	for _, e := range evs {
		m := metaMap(e.Meta)
		if n, _ := m["plan_seq"].(float64); int64(n) != planSeq {
			continue
		}
		switch mstr(m, "mode") {
		case "dismissed":
			state = "dismissed"
		case "adopt":
			if state == "dismissed" {
				state = "adopted"
			}
		}
	}
	return state
}

// adoptDismissed records the adoption of a plan that was set aside earlier.
// It changes neither the phase nor the round; only idle and discuss allow it.
func (s *Scheduler) adoptDismissed(c *gctx, id string, planSeq int64) (*GroupView, error) {
	if c.g.Phase != PhaseIdle && c.g.Phase != PhaseDiscuss {
		return nil, errf(409, "群现在不在待批准阶段")
	}
	switch s.planDismissed(id, planSeq) {
	case "":
		return nil, errf(409, "群现在不在待批准阶段")
	case "adopted":
		return nil, errf(409, "该方案已经采纳过了")
	}
	plan, err := s.d.Store.GetGroupEvent(planSeq)
	if err != nil || plan == nil || plan.GroupID != id || plan.Kind != "plan" {
		return nil, errf(409, "没有这个方案")
	}
	ev := s.post(c, "approve", "user", "", 0, 0, 0, "", plan.Body,
		map[string]any{"approved": true, "plan_seq": plan.Seq, "edited": false, "mode": "adopt"})
	_ = s.d.Store.SetGroupEventRoot(ev.Seq, ev.Seq)
	s.save(c)
	return s.viewOf(id)
}

// Continue lets a round that hit its limit run on.
func (s *Scheduler) Continue(id string) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if c.g.Phase == PhasePaused {
		return nil, errf(409, "群已暂停，先恢复")
	}
	var root int64 = -1
	for r, rs := range c.st.Roots {
		if rs.Limited && r > root {
			root = r
		}
	}
	if root < 0 {
		return nil, errf(409, "没有停在上限的讨论")
	}
	rs := c.st.Roots[root]
	if rs.Continues >= c.set.MaxContinue {
		return nil, errf(409, "本轮已经继续了 %d 次，达到上限", rs.Continues)
	}
	rs.Continues++
	rs.Limited = false
	rs.HopFloor = s.d.Store.GroupMaxHop(id, root)
	rs.ReplyFloor = s.d.Store.GroupCountReplies(id, root)
	c.g.NeedsYou = false
	pend := rs.Deferred
	rs.Deferred = nil
	for _, d := range pend {
		for _, n := range d.Targets {
			s.deliver(c, dspec{Target: n, Sender: d.From, Root: root, Hop: d.Hop, Purpose: "chat"})
		}
	}
	s.save(c)
	return s.viewOf(id)
}

// Stop cancels everything running or queued and pauses the group.
func (s *Scheduler) Stop(id string) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if c.g.Phase != PhasePaused {
		c.st.PrevPhase = c.g.Phase
		s.setPhase(c, PhasePaused)
	}
	s.cancelAll(c)
	// Work that never started stays queued for the resume.
	s.save(c)
	return s.viewOf(id)
}

// Resume leaves the paused phase and re-runs the turns that were cut off or
// failed.
func (s *Scheduler) Resume(id string) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if c.g.Phase == PhasePaused {
		to := c.st.PrevPhase
		if to == "" || to == PhasePaused {
			to = PhaseDiscuss
		}
		c.st.PrevPhase = ""
		s.setPhase(c, to)
	}
	c.g.NeedsYou = false
	failed := c.st.Failed
	c.st.Failed = nil
	for _, f := range failed {
		ev, err := s.d.Store.GetGroupEvent(f.Seq)
		if err != nil || c.member(ev.Target) == nil {
			continue
		}
		if s.d.Store.GroupHasReply(ev.TaskID) && ev.TaskID != "" && !s.cancelledOnly(ev.TaskID) {
			continue
		}
		if err := s.launch(c, ev); err != nil {
			s.system(c, "failed", fmt.Sprintf("无法重新交给 %s：%v", ev.Target, err), true, "", nil)
		}
	}
	for _, t := range c.st.Tasks {
		if t.Status == tsFailed {
			t.Status, t.Resume = tsQueued, true
		}
	}
	s.startQueued(c)
	s.save(c)
	return s.viewOf(id)
}

// cancelledOnly is true when the only record for a task is the note that it
// was stopped or failed (so it may be run again).
func (s *Scheduler) cancelledOnly(taskID string) bool {
	rows, err := s.d.Store.DB.Query(`SELECT kind, meta FROM group_events WHERE task_id=? AND kind NOT IN ('deliver','assign')`, taskID)
	if err != nil {
		return false
	}
	defer rows.Close()
	n := 0
	for rows.Next() {
		var kind, meta string
		if rows.Scan(&kind, &meta) != nil || kind != "system" {
			return false
		}
		n++
	}
	return n > 0
}

// Merge hands the finished branches to the host to merge.
func (s *Scheduler) Merge(id string) (*GroupView, error) {
	return s.MergeBranches(id, nil)
}

// MergeBranches checks that the branches shown in the confirmation still match.
// A nil list keeps compatibility with older clients.
func (s *Scheduler) MergeBranches(id string, confirmed []string) (*GroupView, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, err := s.load(id)
	if err != nil {
		return nil, err
	}
	if c.g.Phase == PhaseExecute || c.g.Phase == PhaseReview || c.g.Phase == PhasePaused {
		return nil, errf(409, "执行、审查或暂停时不能合并，等本轮结束后再合并")
	}
	var lines, branches []string
	for _, t := range c.pendingTasks() {
		lines = append(lines, pr("merge.line", t.Branch, t.Path, t.Name))
		branches = append(branches, t.Branch)
	}
	if len(lines) == 0 {
		return nil, errf(409, "没有需要合并的分支")
	}
	if confirmed != nil && !slices.Equal(confirmed, branches) {
		return nil, errf(409, "待合并分支已变化，请刷新后重新确认")
	}
	pending, err := s.d.Store.GroupUnanswered(id)
	if err != nil {
		return nil, err
	}
	for _, e := range pending {
		if mstr(metaMap(e.Meta), "purpose") == "merge" {
			return nil, errf(409, "已有合并正在进行")
		}
	}
	body := pr("merge", strings.Join(lines, "\n"))
	c.g.NeedsYou = false
	_, ok := s.deliver(c, dspec{Target: c.g.Host, Sender: "user", Root: c.st.ExecRoot, Purpose: "merge", Body: body})
	s.save(c)
	if !ok {
		return nil, errf(409, "无法启动合并，请查看群状态后重试")
	}
	return s.viewOf(id)
}

// Recover runs once after a restart (after the ingestor's Reconcile): turns
// whose task is gone or ended while the console was down are completed or
// marked, and queued work is started again.
func (s *Scheduler) Recover() {
	s.mu.Lock()
	defer s.mu.Unlock()
	gs, _ := s.d.Store.ListGroups()
	for _, g := range gs {
		c, err := s.load(g.ID)
		if err != nil {
			continue
		}
		evs, _ := s.d.Store.GroupUnanswered(g.ID)
		for _, ev := range evs {
			if ev.TaskID == "" {
				// Recorded but never queued: queue it now.
				if err := s.launch(c, ev); err != nil {
					s.failDelivery(c, ev, fmt.Sprintf("无法交给 %s：%v", ev.Target, err))
				}
				continue
			}
			t, err := s.d.Store.GetTask(ev.TaskID)
			if err != nil {
				s.failDelivery(c, ev, "任务记录不存在")
				continue
			}
			if terminal(t.Status) {
				s.save(c)
				s.endLocked(ev, ev.TaskID)
				// endLocked loads its own copy; pick up what it saved.
				if fresh, err := s.load(g.ID); err == nil {
					c = fresh
				}
			}
		}
		s.startQueued(c)
		s.save(c)
	}
}
