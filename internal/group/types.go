package group

import (
	"encoding/json"
	"fmt"

	"rymesh/internal/store"
)

// Phases (design §3).
const (
	PhaseDiscuss          = "discuss"
	PhaseAwaitingApproval = "awaiting_approval"
	PhaseExecute          = "execute"
	PhaseReview           = "review"
	// PhaseIdle is the resting state between rounds. Old data may still say
	// "done"; load turns that into idle.
	PhaseIdle   = "idle"
	phaseLegacy = "done"
	PhasePaused = "paused"
)

// Settings are the group's limits (design §8) and its execution profile.
type Settings struct {
	MaxHops     int    `json:"max_hops"`
	MaxReplies  int    `json:"max_replies"`
	MaxContinue int    `json:"max_continue"`
	MaxParallel int    `json:"max_parallel"`
	MaxDepth    int    `json:"max_depth"`
	MaxRework   int    `json:"max_rework"`
	BlockRetry  int    `json:"block_retry"`
	Profile     string `json:"profile"`
}

func DefaultSettings() Settings {
	return Settings{MaxHops: 3, MaxReplies: 10, MaxContinue: 5, MaxParallel: 3, MaxDepth: 2,
		MaxRework: 2, BlockRetry: 2}
}

func parseSettings(raw string) Settings {
	s := DefaultSettings()
	_ = json.Unmarshal([]byte(raw), &s)
	s.clamp()
	return s
}

func (s *Settings) clamp() {
	c := func(v *int, lo, hi int) {
		if *v < lo {
			*v = lo
		}
		if *v > hi {
			*v = hi
		}
	}
	c(&s.MaxHops, 1, 20)
	c(&s.MaxReplies, 1, 100)
	c(&s.MaxContinue, 0, 50)
	c(&s.MaxParallel, 1, 8)
	c(&s.MaxDepth, 1, 3)
	c(&s.MaxRework, 0, 10)
	c(&s.BlockRetry, 0, 10)
}

// SettingsPatch changes some of the limits; nil fields stay as they are.
type SettingsPatch struct {
	MaxHops     *int    `json:"max_hops"`
	MaxReplies  *int    `json:"max_replies"`
	MaxContinue *int    `json:"max_continue"`
	MaxParallel *int    `json:"max_parallel"`
	MaxDepth    *int    `json:"max_depth"`
	MaxRework   *int    `json:"max_rework"`
	BlockRetry  *int    `json:"block_retry"`
	Profile     *string `json:"profile"`
}

// validate rejects out-of-range values (apply would silently clamp them).
func (p *SettingsPatch) validate() error {
	if p == nil {
		return nil
	}
	chk := func(name string, v *int, lo, hi int) error {
		if v != nil && (*v < lo || *v > hi) {
			return errf(400, "%s 必须在 %d 到 %d 之间", name, lo, hi)
		}
		return nil
	}
	for _, e := range []error{
		chk("max_hops", p.MaxHops, 1, 20), chk("max_replies", p.MaxReplies, 1, 100),
		chk("max_continue", p.MaxContinue, 0, 50), chk("max_parallel", p.MaxParallel, 1, 8),
		chk("max_depth", p.MaxDepth, 1, 3), chk("max_rework", p.MaxRework, 0, 10),
		chk("block_retry", p.BlockRetry, 0, 10),
	} {
		if e != nil {
			return e
		}
	}
	return nil
}

func (p *SettingsPatch) apply(s *Settings) {
	if p == nil {
		return
	}
	set := func(dst *int, v *int) {
		if v != nil {
			*dst = *v
		}
	}
	set(&s.MaxHops, p.MaxHops)
	set(&s.MaxReplies, p.MaxReplies)
	set(&s.MaxContinue, p.MaxContinue)
	set(&s.MaxParallel, p.MaxParallel)
	set(&s.MaxDepth, p.MaxDepth)
	set(&s.MaxRework, p.MaxRework)
	set(&s.BlockRetry, p.BlockRetry)
	if p.Profile != nil {
		s.Profile = *p.Profile
	}
	s.clamp()
}

// MemberSettings is the model choice of a member.
type MemberSettings struct {
	Model  string `json:"model"`
	Effort string `json:"effort"`
}

func parseMemberSettings(raw string) MemberSettings {
	var m MemberSettings
	_ = json.Unmarshal([]byte(raw), &m)
	return m
}

// Exec task states.
const (
	tsQueued          = "queued"
	tsRunning         = "running"
	tsWaitingChildren = "waiting_children"
	tsReported        = "reported"
	tsPassed          = "passed"
	tsFailed          = "failed"
)

// ExecTask is one piece of assigned work (design §7).
type ExecTask struct {
	Name        string   `json:"name"`
	Member      string   `json:"member"`
	Parent      string   `json:"parent,omitempty"` // name of the task that assigned it; "" = the host
	Assigner    string   `json:"assigner"`         // member that wrote the assignment
	Depth       int      `json:"depth"`
	Task        string   `json:"task"`
	Want        string   `json:"want"` // new | same
	Status      string   `json:"status"`
	Rework      int      `json:"rework"`
	Path        string   `json:"path,omitempty"`   // worktree root, "" when none
	Cwd         string   `json:"cwd,omitempty"`    // where its session runs
	Branch      string   `json:"branch,omitempty"` // "" when none
	Base        string   `json:"base,omitempty"`
	ExecSession string   `json:"exec_session,omitempty"`
	Children    []string `json:"children,omitempty"`
	Report      string   `json:"report,omitempty"`
	DiffStat    string   `json:"diff_stat,omitempty"`
	Resume      bool     `json:"resume,omitempty"` // restart an interrupted/failed run
	Round       int      `json:"round,omitempty"`
}

type deferred struct {
	From    string   `json:"from"`
	Targets []string `json:"targets"`
	Hop     int      `json:"hop"`
}

// RootState tracks one round of talk (a user message and what it caused).
type RootState struct {
	Continues  int        `json:"continues"`
	HopFloor   int        `json:"hop_floor"`
	ReplyFloor int        `json:"reply_floor"`
	Limited    bool       `json:"limited"`
	AtUser     bool       `json:"at_user"`
	PlanAsked  bool       `json:"plan_asked"`
	Deferred   []deferred `json:"deferred,omitempty"`
}

type failedDelivery struct {
	Seq    int64  `json:"seq"`
	Target string `json:"target"`
}

// State is the scheduler's bookkeeping, stored in groups.state.
type State struct {
	PrevPhase    string               `json:"prev_phase,omitempty"`
	Roots        map[int64]*RootState `json:"roots,omitempty"`
	Tasks        []*ExecTask          `json:"tasks,omitempty"`
	ExecRoot     int64                `json:"exec_root,omitempty"`
	PlanText     string               `json:"plan_text,omitempty"`
	Retry        map[string]int       `json:"retry,omitempty"`
	Failed       []failedDelivery     `json:"failed,omitempty"`
	NoGitNotice  bool                 `json:"no_git_notice,omitempty"`
	WorktreeSeen bool                 `json:"worktree_seen,omitempty"`
	Merged       bool                 `json:"merged,omitempty"` // cleanup after merge removed every worktree
	Round        int                  `json:"round,omitempty"`  // current (or last) round, 1-based
	Old          []*ExecTask          `json:"old,omitempty"`    // tasks of earlier rounds (kept for unmerged branches)
}

func parseState(raw string) *State {
	var s State
	_ = json.Unmarshal([]byte(raw), &s)
	if s.Roots == nil {
		s.Roots = map[int64]*RootState{}
	}
	if s.Retry == nil {
		s.Retry = map[string]int{}
	}
	return &s
}

func (s *State) root(seq int64) *RootState {
	r := s.Roots[seq]
	if r == nil {
		r = &RootState{}
		s.Roots[seq] = r
	}
	return r
}

func (s *State) task(name string) *ExecTask {
	for _, t := range s.Tasks {
		if t.Name == name {
			return t
		}
	}
	return nil
}

// Error is a failure with an HTTP status.
type Error struct {
	Code int
	Msg  string
}

func (e *Error) Error() string { return e.Msg }

func errf(code int, f string, a ...any) *Error { return &Error{Code: code, Msg: fmt.Sprintf(f, a...)} }

// Views: the JSON the API serves.

type MemberView struct {
	Name      string         `json:"name"`
	Agent     string         `json:"agent"`
	SessionID string         `json:"session_id"`
	Role      string         `json:"role"`
	Settings  MemberSettings `json:"settings"`
	State     string         `json:"state"`
}

// Progress counts the executor tasks of the current round that handed in
// their report (done) out of all of them (total).
type Progress struct {
	Done  int `json:"done"`
	Total int `json:"total"`
}

type GroupView struct {
	ID              string       `json:"id"`
	Title           string       `json:"title"`
	Cwd             string       `json:"cwd"`
	Phase           string       `json:"phase"`
	Host            string       `json:"host"`
	Settings        Settings     `json:"settings"`
	Members         []MemberView `json:"members"`
	ApprovedPlanSeq int64        `json:"approved_plan_seq"`
	LastSeq         int64        `json:"last_seq"`
	NeedsYou        bool         `json:"needs_you"`
	Merged          bool         `json:"merged"`
	Round           int          `json:"round"`
	PendingBranches []string     `json:"pending_branches"`
	Progress        Progress     `json:"progress"`
	Unread          int          `json:"unread"`
	CreatedAt       string       `json:"created_at"`
	UpdatedAt       string       `json:"updated_at"`
}

var _ = store.StatusPending
