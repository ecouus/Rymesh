package store

import (
	"database/sql"
	"encoding/json"
	"errors"
	"strings"

	"rymesh/internal/util"
)

// Group collaboration storage (docs/group-design.md §3). A group lives on one
// node; its members are ordinary sessions and every member turn is an ordinary
// task, so nothing here talks to a model.

var groupSchema = []string{
	`CREATE TABLE IF NOT EXISTS groups (
		id TEXT PRIMARY KEY,
		title TEXT NOT NULL DEFAULT '',
		cwd TEXT NOT NULL,
		phase TEXT NOT NULL,
		host TEXT NOT NULL,
		settings TEXT NOT NULL DEFAULT '{}',
		approved_plan_seq INTEGER NOT NULL DEFAULT 0,
		created_at TEXT NOT NULL,
		updated_at TEXT NOT NULL,
		needs_you INTEGER NOT NULL DEFAULT 0,
		read_seq INTEGER NOT NULL DEFAULT 0,
		state TEXT NOT NULL DEFAULT '{}'
	)`,
	`CREATE TABLE IF NOT EXISTS group_members (
		group_id TEXT NOT NULL,
		name TEXT NOT NULL,
		agent TEXT NOT NULL,
		session_id TEXT NOT NULL,
		role TEXT NOT NULL DEFAULT 'member',
		last_seen_seq INTEGER NOT NULL DEFAULT 0,
		settings TEXT NOT NULL DEFAULT '{}',
		PRIMARY KEY (group_id, name)
	)`,
	`CREATE TABLE IF NOT EXISTS group_events (
		seq INTEGER PRIMARY KEY AUTOINCREMENT,
		group_id TEXT NOT NULL,
		kind TEXT NOT NULL,
		root INTEGER NOT NULL DEFAULT 0,
		sender TEXT NOT NULL,
		target TEXT NOT NULL DEFAULT '',
		hop INTEGER NOT NULL DEFAULT 0,
		depth INTEGER NOT NULL DEFAULT 0,
		task_id TEXT NOT NULL DEFAULT '',
		body TEXT NOT NULL DEFAULT '',
		meta TEXT NOT NULL DEFAULT '{}',
		ts TEXT NOT NULL,
		round INTEGER NOT NULL DEFAULT 0
	)`,
	`CREATE INDEX IF NOT EXISTS group_events_idx ON group_events(group_id, seq)`,
	`CREATE INDEX IF NOT EXISTS group_events_task ON group_events(task_id) WHERE task_id <> ''`,
	`CREATE UNIQUE INDEX IF NOT EXISTS group_deliver_once ON group_events(group_id, kind, root, hop, target)
		WHERE kind IN ('deliver', 'assign')`,
}

type Group struct {
	ID              string
	Title           string
	Cwd             string
	Phase           string
	Host            string
	Settings        string // JSON
	ApprovedPlanSeq int64
	CreatedAt       string
	UpdatedAt       string
	NeedsYou        bool
	ReadSeq         int64
	State           string // scheduler bookkeeping (internal/group), JSON
}

type GroupMember struct {
	GroupID     string
	Name        string
	Agent       string
	SessionID   string
	Role        string
	LastSeenSeq int64
	Settings    string // JSON
}

type GroupEvent struct {
	Seq     int64           `json:"seq"`
	GroupID string          `json:"group_id"`
	Kind    string          `json:"kind"`
	Root    int64           `json:"root"`
	Sender  string          `json:"sender"`
	Target  string          `json:"target"`
	Hop     int             `json:"hop"`
	Depth   int             `json:"depth"`
	TaskID  string          `json:"task_id"`
	Body    string          `json:"body"`
	Meta    json.RawMessage `json:"meta"`
	TS      string          `json:"ts"`
	// Round is the round (1, 2, …) the event belongs to; 0 for events from
	// before rounds existed.
	Round int `json:"round"`
}

const groupCols = `id,title,cwd,phase,host,settings,approved_plan_seq,created_at,updated_at,needs_you,read_seq,state`

func scanGroup(r rowScanner) (*Group, error) {
	var g Group
	var needs int
	err := r.Scan(&g.ID, &g.Title, &g.Cwd, &g.Phase, &g.Host, &g.Settings, &g.ApprovedPlanSeq,
		&g.CreatedAt, &g.UpdatedAt, &needs, &g.ReadSeq, &g.State)
	if err != nil {
		return nil, err
	}
	g.NeedsYou = needs != 0
	return &g, nil
}

// CreateGroup stores a group and its members in one transaction.
func (s *Store) CreateGroup(g *Group, members []*GroupMember) error {
	if g.ID == "" {
		g.ID = util.RandomID(9)
	}
	now := util.NowRFC3339()
	if g.CreatedAt == "" {
		g.CreatedAt = now
	}
	g.UpdatedAt = now
	g.Settings = defaultJSON(g.Settings)
	g.State = defaultJSON(g.State)
	tx, err := s.DB.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`INSERT INTO groups (`+groupCols+`) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)`,
		g.ID, g.Title, g.Cwd, g.Phase, g.Host, g.Settings, g.ApprovedPlanSeq, g.CreatedAt, g.UpdatedAt,
		boolInt(g.NeedsYou), g.ReadSeq, g.State); err != nil {
		return err
	}
	for _, m := range members {
		m.GroupID = g.ID
		if err := insertMember(tx, m); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	s.notifyChange()
	return nil
}

type execer interface {
	Exec(query string, args ...any) (sql.Result, error)
}

func insertMember(x execer, m *GroupMember) error {
	if m.Role == "" {
		m.Role = "member"
	}
	_, err := x.Exec(`INSERT INTO group_members (group_id,name,agent,session_id,role,last_seen_seq,settings)
		VALUES (?,?,?,?,?,?,?)`, m.GroupID, m.Name, m.Agent, m.SessionID, m.Role, m.LastSeenSeq, defaultJSON(m.Settings))
	return err
}

func (s *Store) AddGroupMember(m *GroupMember) error {
	if err := insertMember(s.DB, m); err != nil {
		return err
	}
	s.notifyChange()
	return nil
}

func (s *Store) RemoveGroupMember(groupID, name string) error {
	_, err := s.execNotify(`DELETE FROM group_members WHERE group_id=? AND name=?`, groupID, name)
	return err
}

func (s *Store) SetGroupMemberRole(groupID, name, role string) error {
	_, err := s.execNotify(`UPDATE group_members SET role=? WHERE group_id=? AND name=?`, role, groupID, name)
	return err
}

func (s *Store) SetGroupMemberSettings(groupID, name, settings string) error {
	_, err := s.execNotify(`UPDATE group_members SET settings=? WHERE group_id=? AND name=?`,
		defaultJSON(settings), groupID, name)
	return err
}

// SetMemberSeen moves a member's read cursor forward (never back).
func (s *Store) SetMemberSeen(groupID, name string, seq int64) error {
	_, err := s.DB.Exec(`UPDATE group_members SET last_seen_seq=? WHERE group_id=? AND name=? AND last_seen_seq<?`,
		seq, groupID, name, seq)
	return err
}

func (s *Store) GroupMembers(groupID string) ([]*GroupMember, error) {
	rows, err := s.DB.Query(`SELECT group_id,name,agent,session_id,role,last_seen_seq,settings
		FROM group_members WHERE group_id=? ORDER BY rowid`, groupID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*GroupMember
	for rows.Next() {
		var m GroupMember
		if err := rows.Scan(&m.GroupID, &m.Name, &m.Agent, &m.SessionID, &m.Role, &m.LastSeenSeq, &m.Settings); err != nil {
			return nil, err
		}
		out = append(out, &m)
	}
	return out, rows.Err()
}

func (s *Store) GetGroup(id string) (*Group, error) {
	return scanGroup(s.DB.QueryRow(`SELECT `+groupCols+` FROM groups WHERE id=?`, id))
}

func (s *Store) ListGroups() ([]*Group, error) {
	rows, err := s.DB.Query(`SELECT ` + groupCols + ` FROM groups ORDER BY updated_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Group
	for rows.Next() {
		g, err := scanGroup(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, g)
	}
	return out, rows.Err()
}

// SaveGroup writes every mutable column of g back. The group scheduler holds
// its own lock around read-modify-write cycles.
func (s *Store) SaveGroup(g *Group) error {
	g.UpdatedAt = util.NowRFC3339()
	_, err := s.execNotify(`UPDATE groups SET title=?,cwd=?,phase=?,host=?,settings=?,approved_plan_seq=?,
		updated_at=?,needs_you=?,read_seq=?,state=? WHERE id=?`,
		g.Title, g.Cwd, g.Phase, g.Host, defaultJSON(g.Settings), g.ApprovedPlanSeq, g.UpdatedAt,
		boolInt(g.NeedsYou), g.ReadSeq, defaultJSON(g.State), g.ID)
	return err
}

// MarkGroupRead moves the group's read cursor forward without touching
// updated_at (reading is not a change worth re-sorting the list for).
func (s *Store) MarkGroupRead(id string, seq int64) error {
	_, err := s.DB.Exec(`UPDATE groups SET read_seq=? WHERE id=? AND read_seq<?`, seq, id, seq)
	return err
}

// DeleteGroup removes the group, members and events. Member sessions are the
// caller's business (they go to the trash like any conversation).
func (s *Store) DeleteGroup(id string) error {
	tx, err := s.DB.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, q := range []string{
		`DELETE FROM groups WHERE id=?`,
		`DELETE FROM group_members WHERE group_id=?`,
		`DELETE FROM group_events WHERE group_id=?`,
	} {
		if _, err := tx.Exec(q, id); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	s.notifyChange()
	return nil
}

// InsertGroupEvent appends an event. For deliver/assign events the unique
// index makes a repeated delivery a no-op: inserted is false and e is left
// untouched.
func (s *Store) InsertGroupEvent(e *GroupEvent) (inserted bool, err error) {
	if e.TS == "" {
		e.TS = util.NowRFC3339()
	}
	meta := string(e.Meta)
	if strings.TrimSpace(meta) == "" || meta == "null" {
		meta = "{}"
	}
	res, err := s.DB.Exec(`INSERT OR IGNORE INTO group_events
		(group_id,kind,root,sender,target,hop,depth,task_id,body,meta,ts,round) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)`,
		e.GroupID, e.Kind, e.Root, e.Sender, e.Target, e.Hop, e.Depth, e.TaskID, e.Body, meta, e.TS, e.Round)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return false, nil
	}
	e.Seq, _ = res.LastInsertId()
	e.Meta = json.RawMessage(meta)
	s.notifyChange()
	return true, nil
}

func (s *Store) SetGroupEventTask(seq int64, taskID string) error {
	_, err := s.execNotify(`UPDATE group_events SET task_id=? WHERE seq=?`, taskID, seq)
	return err
}

func (s *Store) SetGroupEventMeta(seq int64, meta string) error {
	_, err := s.execNotify(`UPDATE group_events SET meta=? WHERE seq=?`, defaultJSON(meta), seq)
	return err
}

const groupEventCols = `seq,group_id,kind,root,sender,target,hop,depth,task_id,body,meta,ts,round`

func scanGroupEvent(r rowScanner) (*GroupEvent, error) {
	var e GroupEvent
	var meta string
	if err := r.Scan(&e.Seq, &e.GroupID, &e.Kind, &e.Root, &e.Sender, &e.Target, &e.Hop, &e.Depth,
		&e.TaskID, &e.Body, &meta, &e.TS, &e.Round); err != nil {
		return nil, err
	}
	e.Meta = json.RawMessage(defaultJSON(meta))
	return &e, nil
}

func (s *Store) queryGroupEvents(q string, args ...any) ([]*GroupEvent, error) {
	rows, err := s.DB.Query(q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*GroupEvent
	for rows.Next() {
		e, err := scanGroupEvent(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// GroupEventsAfter returns events with seq > after, oldest first.
func (s *Store) GroupEventsAfter(groupID string, after int64, limit int) ([]*GroupEvent, error) {
	return s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND seq>? ORDER BY seq LIMIT ?`, groupID, after, limit)
}

// GroupEventsBefore returns the newest limit events with seq < before (all
// when before <= 0), oldest first.
func (s *Store) GroupEventsBefore(groupID string, before int64, limit int) ([]*GroupEvent, error) {
	if before <= 0 {
		before = 1 << 62
	}
	evs, err := s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND seq<? ORDER BY seq DESC LIMIT ?`, groupID, before, limit)
	if err != nil {
		return nil, err
	}
	for i, j := 0, len(evs)-1; i < j; i, j = i+1, j-1 {
		evs[i], evs[j] = evs[j], evs[i]
	}
	return evs, nil
}

func (s *Store) GetGroupEvent(seq int64) (*GroupEvent, error) {
	return scanGroupEvent(s.DB.QueryRow(`SELECT `+groupEventCols+` FROM group_events WHERE seq=?`, seq))
}

func (s *Store) GroupLastSeq(groupID string) int64 {
	var n sql.NullInt64
	_ = s.DB.QueryRow(`SELECT MAX(seq) FROM group_events WHERE group_id=?`, groupID).Scan(&n)
	return n.Int64
}

// GroupDeliveryByTask is the deliver/assign event that started a task.
func (s *Store) GroupDeliveryByTask(taskID string) (*GroupEvent, error) {
	if taskID == "" {
		return nil, sql.ErrNoRows
	}
	return scanGroupEvent(s.DB.QueryRow(`SELECT `+groupEventCols+` FROM group_events
		WHERE task_id=? AND kind IN ('deliver','assign') ORDER BY seq LIMIT 1`, taskID))
}

// GroupHasReply reports whether anything other than the delivery itself was
// recorded for the task, i.e. the task's end was already processed.
func (s *Store) GroupHasReply(taskID string) bool {
	var n int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM group_events
		WHERE task_id=? AND kind NOT IN ('deliver','assign')`, taskID).Scan(&n)
	return n > 0
}

// GroupDeliveries lists a group's deliver/assign events (oldest first),
// optionally limited to one root (root < 0 means all).
func (s *Store) GroupDeliveries(groupID string, root int64) ([]*GroupEvent, error) {
	if root < 0 {
		return s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events
			WHERE group_id=? AND kind IN ('deliver','assign') ORDER BY seq`, groupID)
	}
	return s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND root=? AND kind IN ('deliver','assign') ORDER BY seq`, groupID, root)
}

// GroupUnread counts events the user has not seen: other people's visible
// messages and the cards the scheduler posts.
func (s *Store) GroupUnread(g *Group) int {
	var n int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM group_events WHERE group_id=? AND seq>?
		AND sender<>'user' AND kind IN ('msg','plan','report','review','system')
		AND NOT (kind='msg' AND meta LIKE '%"quiet":true%')
		AND NOT (kind='system' AND meta LIKE '%"code":"round_started"%')`, g.ID, g.ReadSeq).Scan(&n)
	return n
}

// LastAssistantText is the text of a task's last assistant event: the reply a
// group member gives.
func (s *Store) LastAssistantText(taskID string) string {
	rows, err := s.DB.Query(`SELECT payload FROM events WHERE task_id=? AND kind='assistant'
		ORDER BY seq DESC LIMIT 5`, taskID)
	if err != nil {
		return ""
	}
	defer rows.Close()
	for rows.Next() {
		var p string
		if rows.Scan(&p) != nil {
			continue
		}
		var v struct {
			Text string `json:"text"`
		}
		if json.Unmarshal([]byte(p), &v) == nil && strings.TrimSpace(v.Text) != "" {
			return v.Text
		}
	}
	return ""
}

// GroupSessionTasks lists tasks of the given sessions, newest first.
func (s *Store) TasksForSessions(ids []string, limit int) ([]*Task, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	args := make([]any, 0, len(ids)+1)
	for _, id := range ids {
		args = append(args, id)
	}
	args = append(args, limit)
	rows, err := s.DB.Query(taskSelect+` WHERE t.session_id IN (`+placeholders(len(ids))+`)
		ORDER BY t.created_at DESC LIMIT ?`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*Task
	for rows.Next() {
		t, err := scanTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

var ErrNoGroup = errors.New("group not found")

// GroupMaxHop is the highest hop among a root's deliveries (0 when none).
func (s *Store) GroupMaxHop(groupID string, root int64) int {
	var n sql.NullInt64
	_ = s.DB.QueryRow(`SELECT MAX(hop) FROM group_events WHERE group_id=? AND root=?
		AND kind IN ('deliver','assign')`, groupID, root).Scan(&n)
	return int(n.Int64)
}

// GroupCountReplies counts the replies members gave in one round.
func (s *Store) GroupCountReplies(groupID string, root int64) int {
	var n int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM group_events WHERE group_id=? AND root=?
		AND kind='msg' AND sender NOT IN ('user','system')`, groupID, root).Scan(&n)
	return n
}

// GroupOutstanding counts a round's deliveries that have no reply yet.
func (s *Store) GroupOutstanding(groupID string, root int64) int {
	var n int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM group_events e
		WHERE e.group_id=? AND e.root=? AND e.kind IN ('deliver','assign')
		AND NOT EXISTS (SELECT 1 FROM group_events r WHERE e.task_id<>'' AND r.task_id=e.task_id
			AND r.kind NOT IN ('deliver','assign'))`, groupID, root).Scan(&n)
	return n
}

// GroupUnanswered lists deliver/assign events with no reply yet, whatever the
// round (used after a restart).
func (s *Store) GroupUnanswered(groupID string) ([]*GroupEvent, error) {
	return s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events e
		WHERE e.group_id=? AND e.kind IN ('deliver','assign')
		AND NOT EXISTS (SELECT 1 FROM group_events r WHERE e.task_id<>'' AND r.task_id=e.task_id
			AND r.kind NOT IN ('deliver','assign')) ORDER BY e.seq`, groupID)
}

// GroupEventByRequest finds a user message by its client request id.
func (s *Store) GroupEventByRequest(groupID, requestID string) (*GroupEvent, error) {
	if requestID == "" {
		return nil, sql.ErrNoRows
	}
	return scanGroupEvent(s.DB.QueryRow(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND kind='msg' AND sender='user' AND json_extract(meta,'$.request_id')=?
		ORDER BY seq LIMIT 1`, groupID, requestID))
}

func (s *Store) SetGroupEventRoot(seq, root int64) error {
	_, err := s.DB.Exec(`UPDATE group_events SET root=? WHERE seq=?`, root, seq)
	return err
}

// GroupActiveTargets maps a member name to the statuses of its live tasks.
func (s *Store) GroupActiveTargets(groupID string) (map[string][]string, error) {
	rows, err := s.DB.Query(`SELECT e.target, t.status FROM group_events e JOIN tasks t ON t.id=e.task_id
		WHERE e.group_id=? AND e.kind IN ('deliver','assign') AND e.task_id<>''
		AND t.status IN ('pending','running','waiting_input')`, groupID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string][]string{}
	for rows.Next() {
		var name, st string
		if rows.Scan(&name, &st) == nil {
			out[name] = append(out[name], st)
		}
	}
	return out, rows.Err()
}

// GroupLastRoot is the seq of the newest user message (0 when none).
func (s *Store) GroupLastRoot(groupID string) int64 {
	var n sql.NullInt64
	_ = s.DB.QueryRow(`SELECT MAX(seq) FROM group_events WHERE group_id=? AND kind='msg' AND sender='user'`,
		groupID).Scan(&n)
	return n.Int64
}

// GroupLatestPlan is the newest plan event (nil when none).
func (s *Store) GroupLatestPlan(groupID string) *GroupEvent {
	e, err := scanGroupEvent(s.DB.QueryRow(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND kind='plan' ORDER BY seq DESC LIMIT 1`, groupID))
	if err != nil {
		return nil
	}
	return e
}

// GroupEventsOfKind lists a group's events of one kind, oldest first.
func (s *Store) GroupEventsOfKind(groupID, kind string) ([]*GroupEvent, error) {
	return s.queryGroupEvents(`SELECT `+groupEventCols+` FROM group_events
		WHERE group_id=? AND kind=? ORDER BY seq`, groupID, kind)
}
