package console

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"rymesh/internal/agent"
	"rymesh/internal/group"
	"rymesh/internal/store"
)

// Group collaboration API (docs/group-design.md §10). The scheduler lives in
// internal/group; these handlers only translate HTTP.

func (s *Server) initGroups() {
	s.groups = group.New(group.Deps{
		Store: s.store, Log: s.logger,
		Kick: func() { s.schedule() },
		CancelTask: func(t *store.Task) {
			if !taskTerminal(t.Status) {
				s.stopTask(t)
			}
		},
		AgentAvailable: func(name string) bool {
			a, ok := s.agents.Get(name)
			return ok && a.Available
		},
		ValidProfile:  agent.ValidProfile,
		AllowedCWD:    func(cwd string) (string, error) { return s.config().AllowedCWD(cwd) },
		DeleteSession: s.removeSession,
	})
	// A member's turn is an ordinary task; its end brings the reply back.
	s.store.OnTaskFinished = func(id string) { go s.groups.OnTaskEnd(id) }
}

// removeSession deletes a conversation the way the delete endpoint does, minus
// the confirmation: native data goes to the trash, rows and task dirs go away.
func (s *Server) removeSession(id string) {
	sess, err := s.store.GetSession(id)
	if err != nil {
		return
	}
	if _, err := s.trashNative(sess); err != nil {
		s.logger.Printf("trash session %s: %v", id, err)
	}
	tasks, _ := s.store.TasksForSession(id, 1000)
	if err := s.store.DeleteSessionRow(id); err != nil {
		s.logger.Printf("delete session %s: %v", id, err)
		return
	}
	for _, t := range tasks {
		if store.ValidID(t.ID) {
			_ = os.RemoveAll(filepath.Join(s.config().DataDir, "tasks", t.ID))
		}
	}
}

func (s *Server) groupRoutes() {
	m := s.mux
	m.HandleFunc("GET /api/groups", s.authed(s.handleListGroups))
	m.HandleFunc("POST /api/groups", s.authed(s.handleCreateGroup))
	m.HandleFunc("GET /api/groups/{id}", s.authed(s.handleGetGroup))
	m.HandleFunc("PATCH /api/groups/{id}", s.authed(s.handlePatchGroup))
	m.HandleFunc("DELETE /api/groups/{id}", s.authed(s.handleDeleteGroup))
	m.HandleFunc("GET /api/groups/{id}/events", s.authed(s.handleGroupEvents))
	m.HandleFunc("GET /api/groups/{id}/stream", s.authed(s.handleGroupStream))
	m.HandleFunc("POST /api/groups/{id}/messages", s.authed(s.handleGroupMessage))
	m.HandleFunc("POST /api/groups/{id}/plan", s.authed(s.handleGroupPlan))
	m.HandleFunc("POST /api/groups/{id}/approve", s.authed(s.handleGroupApprove))
	m.HandleFunc("POST /api/groups/{id}/continue", s.authed(s.groupAction((*group.Scheduler).Continue)))
	m.HandleFunc("POST /api/groups/{id}/stop", s.authed(s.groupAction((*group.Scheduler).Stop)))
	m.HandleFunc("POST /api/groups/{id}/resume", s.authed(s.groupAction((*group.Scheduler).Resume)))
	m.HandleFunc("POST /api/groups/{id}/merge", s.authed(s.handleGroupMerge))
	m.HandleFunc("GET /api/groups/{id}/export", s.authed(s.handleGroupExport))
}

func (s *Server) handleGroupMerge(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Branches []string `json:"branches"`
	}
	if r.ContentLength != 0 {
		if err := decodeJSON(w, r, &req); err != nil {
			return
		}
	}
	g, err := s.groups.MergeBranches(r.PathValue("id"), req.Branches)
	if err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"group": g})
}

func groupErr(w http.ResponseWriter, err error) {
	var ge *group.Error
	if errors.As(err, &ge) {
		writeErr(w, ge.Code, ge.Msg)
		return
	}
	writeErr(w, 500, err.Error())
}

func (s *Server) handleListGroups(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, map[string]any{"groups": s.groups.List()})
}

func (s *Server) handleCreateGroup(w http.ResponseWriter, r *http.Request) {
	var req group.CreateReq
	if err := decodeJSON(w, r, &req); err != nil {
		return
	}
	g, err := s.groups.Create(req)
	if err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 201, map[string]any{"group": g})
}

func (s *Server) handleGetGroup(w http.ResponseWriter, r *http.Request) {
	g, err := s.groups.View(r.PathValue("id"))
	if err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"group": g})
}

func (s *Server) handlePatchGroup(w http.ResponseWriter, r *http.Request) {
	var req group.PatchReq
	if err := decodeJSON(w, r, &req); err != nil {
		return
	}
	g, err := s.groups.Patch(r.PathValue("id"), req)
	if err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"group": g})
}

func (s *Server) handleDeleteGroup(w http.ResponseWriter, r *http.Request) {
	if err := s.groups.Delete(r.PathValue("id")); err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true})
}

func (s *Server) handleGroupEvents(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, err := s.store.GetGroup(id); err != nil {
		writeErr(w, 404, "群不存在")
		return
	}
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 {
		limit = 200
	}
	if limit > 500 {
		limit = 500
	}
	var evs []*store.GroupEvent
	var err error
	var more bool
	switch {
	case q.Get("after") != "":
		after, _ := strconv.ParseInt(q.Get("after"), 10, 64)
		evs, err = s.store.GroupEventsAfter(id, after, limit+1)
		if len(evs) > limit {
			evs, more = evs[:limit], true
		}
	default:
		before, _ := strconv.ParseInt(q.Get("before"), 10, 64)
		evs, err = s.store.GroupEventsBefore(id, before, limit+1)
		if len(evs) > limit {
			evs, more = evs[1:], true
		}
	}
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if evs == nil {
		evs = []*store.GroupEvent{}
	}
	if q.Get("after") == "" && q.Get("before") == "" && len(evs) > 0 {
		// Opening the group: what is shown counts as read.
		s.groups.MarkRead(id, evs[len(evs)-1].Seq)
	}
	writeJSON(w, 200, map[string]any{"events": evs, "has_more": more})
}

func (s *Server) handleGroupMessage(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Text      string `json:"text"`
		RequestID string `json:"request_id"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		return
	}
	ev, dup, err := s.groups.Send(r.PathValue("id"), req.Text, req.RequestID)
	if err != nil {
		groupErr(w, err)
		return
	}
	code := 202
	if dup {
		code = 200
	}
	writeJSON(w, code, map[string]any{"event": ev})
}

func (s *Server) handleGroupPlan(w http.ResponseWriter, r *http.Request) {
	if err := s.groups.RequestPlan(r.PathValue("id")); err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true})
}

func (s *Server) handleGroupApprove(w http.ResponseWriter, r *http.Request) {
	var req group.ApproveReq
	if err := decodeJSON(w, r, &req); err != nil {
		return
	}
	g, err := s.groups.Approve(r.PathValue("id"), req)
	if err != nil {
		groupErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"group": g})
}

func (s *Server) groupAction(fn func(*group.Scheduler, string) (*group.GroupView, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		g, err := fn(s.groups, r.PathValue("id"))
		if err != nil {
			groupErr(w, err)
			return
		}
		writeJSON(w, 200, map[string]any{"group": g})
	}
}

func (s *Server) handleGroupExport(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, err := s.store.GetGroup(id); err != nil {
		writeErr(w, 404, "群不存在")
		return
	}
	w.Header().Set("Content-Type", "application/x-ndjson; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="group-%s.jsonl"`, id))
	enc := json.NewEncoder(w)
	var after int64
	for {
		evs, err := s.store.GroupEventsAfter(id, after, 500)
		if err != nil || len(evs) == 0 {
			return
		}
		for _, e := range evs {
			if enc.Encode(e) != nil {
				return
			}
			after = e.Seq
		}
	}
}

// handleGroupStream is the live link of one group: new events, plus the
// group's state (phase, members' states, flags) whenever it changes.
func (s *Server) handleGroupStream(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, err := s.store.GetGroup(id); err != nil {
		writeErr(w, 404, "群不存在")
		return
	}
	cursor := int64(0)
	explicit := false
	if v := r.URL.Query().Get("after"); v != "" {
		cursor, _ = strconv.ParseInt(v, 10, 64)
		explicit = true
	}
	if v := r.Header.Get("Last-Event-ID"); v != "" {
		n, _ := strconv.ParseInt(v, 10, 64)
		if n > cursor {
			cursor = n
		}
		explicit = true
	}
	if !explicit {
		cursor = s.store.GroupLastSeq(id)
	}
	fl, ok := w.(http.Flusher)
	if !ok {
		writeErr(w, 500, "streaming unsupported")
		return
	}
	select {
	case s.streamSem <- struct{}{}:
		defer func() { <-s.streamSem }()
	default:
		writeErr(w, http.StatusServiceUnavailable, "实时连接数已达上限，请稍后重试")
		return
	}
	h := w.Header()
	h.Set("Content-Type", "text/event-stream; charset=utf-8")
	h.Set("Cache-Control", "no-cache, no-transform")
	h.Set("Connection", "keep-alive")
	h.Set("X-Accel-Buffering", "no")
	w.WriteHeader(200)
	fmt.Fprintf(w, "retry: 2000\n\n")
	latest := s.store.GroupLastSeq(id)
	if cursor > latest {
		latest = cursor
	}
	fmt.Fprintf(w, "event: hello\ndata: {\"group_id\":%q,\"last_seq\":%d}\n\n", id, latest)
	fl.Flush()

	ctx := r.Context()
	lastView := ""
	lastBeat := time.Now()
	idle := 0
	for {
		select {
		case <-ctx.Done():
			return
		default:
		}
		wake := s.store.Changed()
		evs, err := s.store.GroupEventsAfter(id, cursor, 400)
		if err != nil {
			s.logger.Printf("group stream %s: %v", id, err)
			fmt.Fprintf(w, "event: error\ndata: {\"error\":\"event stream interrupted\"}\n\n")
			fl.Flush()
			return
		}
		for _, e := range evs {
			b, _ := json.Marshal(e)
			fmt.Fprintf(w, "id: %d\nevent: message\ndata: %s\n\n", e.Seq, b)
			cursor = e.Seq
		}
		if len(evs) > 0 {
			s.groups.MarkRead(id, cursor)
		}
		gv, err := s.groups.View(id)
		if err != nil {
			fmt.Fprintf(w, "event: error\ndata: {\"error\":\"group deleted\"}\n\n")
			fl.Flush()
			return
		}
		vb, _ := json.Marshal(map[string]any{"group": gv})
		if fp := string(vb); fp != lastView {
			lastView = fp
			fmt.Fprintf(w, "event: group\ndata: %s\n\n", vb)
			lastBeat = time.Now()
		}
		if len(evs) > 0 || time.Since(lastBeat) < time.Second {
			fl.Flush()
		}
		if time.Since(lastBeat) > 20*time.Second {
			fmt.Fprintf(w, ": ping\n\n")
			fl.Flush()
			lastBeat = time.Now()
		}
		if len(evs) > 0 {
			idle = 0
		} else if idle < 6 {
			idle++
		}
		delay := 350 * time.Millisecond
		switch idle {
		case 3:
			delay = 700 * time.Millisecond
		case 4:
			delay = 1400 * time.Millisecond
		case 5:
			delay = 2500 * time.Millisecond
		case 6:
			delay = 3 * time.Second
		}
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-wake:
			timer.Stop()
			time.Sleep(30 * time.Millisecond)
		case <-timer.C:
		}
	}
}
