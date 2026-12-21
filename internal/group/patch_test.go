package group

import (
	"testing"

	"rymesh/internal/store"
)

func ip(n int) *int { return &n }

func TestPatchLimitsValidation(t *testing.T) {
	w := newWorld(t)
	g := w.newGroup(twoMembers()...)
	for _, bad := range []SettingsPatch{{MaxHops: ip(0)}, {MaxHops: ip(21)}, {MaxParallel: ip(9)}, {MaxDepth: ip(4)}, {MaxRework: ip(-1)}} {
		b := bad
		if _, err := w.s.Patch(g.ID, PatchReq{Settings: &b}); err == nil || err.(*Error).Code != 400 {
			t.Fatalf("patch %+v: want 400, got %v", bad, err)
		}
	}
	v, err := w.s.Patch(g.ID, PatchReq{Settings: &SettingsPatch{MaxHops: ip(7), MaxParallel: ip(8)}})
	if err != nil || v.Settings.MaxHops != 7 || v.Settings.MaxParallel != 8 {
		t.Fatalf("patch: %v %+v", err, v)
	}
	if hasSys(w.events(g.ID), "settings_changed") == nil {
		t.Fatal("missing settings_changed event")
	}
}

func TestPatchHost(t *testing.T) {
	w := newWorld(t)
	g := w.newGroup(twoMembers()...)
	h := "nobody"
	if _, err := w.s.Patch(g.ID, PatchReq{Host: &h}); err == nil || err.(*Error).Code != 404 {
		t.Fatalf("unknown host: %v", err)
	}
	h = "codex"
	v, err := w.s.Patch(g.ID, PatchReq{Host: &h})
	if err != nil || v.Host != "codex" {
		t.Fatalf("host: %v %+v", err, v)
	}
	for _, m := range v.Members {
		if (m.Name == "codex") != (m.Role == "host") {
			t.Fatalf("roles = %+v", v.Members)
		}
	}
	if hasSys(w.events(g.ID), "host_changed") == nil {
		t.Fatal("missing host_changed event")
	}
	// The old host can now be removed.
	if _, err := w.s.Patch(g.ID, PatchReq{RemoveMembers: []string{"claude"}}); err != nil {
		t.Fatal(err)
	}
	// Not during execution.
	g2 := w.newGroup(twoMembers()...)
	c, _ := w.s.load(g2.ID)
	c.g.Phase = PhaseExecute
	w.s.save(c)
	h = "codex"
	if _, err := w.s.Patch(g2.ID, PatchReq{Host: &h}); err == nil || err.(*Error).Code != 409 {
		t.Fatalf("execute phase: %v", err)
	}
}

func TestMemberSettingsReachTasks(t *testing.T) {
	w := newWorld(t)
	g := w.newGroup(twoMembers()...)
	v, err := w.s.Patch(g.ID, PatchReq{MemberSettings: map[string]MemberSettings{"codex": {Model: "gpt-x", Effort: "high"}}})
	if err != nil {
		t.Fatal(err)
	}
	if v.Members[1].Settings.Model != "gpt-x" || v.Members[1].Settings.Effort != "high" {
		t.Fatalf("members = %+v", v.Members)
	}
	if _, err := w.s.Patch(g.ID, PatchReq{MemberSettings: map[string]MemberSettings{"ghost": {Model: "m"}}}); err == nil {
		t.Fatal("unknown member must fail")
	}
	w.script = func(_ *world, _ string, p string, _ *store.Task) string {
		if isPlanReq(p) {
			return planReply
		}
		return "ok"
	}
	if _, _, err := w.s.Send(g.ID, "@codex hi", "r1"); err != nil {
		t.Fatal(err)
	}
	pend, _ := w.st.PendingTasks(10)
	if len(pend) != 1 {
		t.Fatalf("pending = %d", len(pend))
	}
	if st := w.st.GetSessionSettings(pend[0].SessionID); st.Model != "gpt-x" || st.Effort != "high" {
		t.Fatalf("task session settings = %+v", st)
	}
	// Changing it again applies to the next task.
	w.run(g.ID)
	if _, err := w.s.Patch(g.ID, PatchReq{MemberSettings: map[string]MemberSettings{"codex": {Model: "gpt-y"}}}); err != nil {
		t.Fatal(err)
	}
	if _, _, err := w.s.Send(g.ID, "@codex again", "r2"); err != nil {
		t.Fatal(err)
	}
	pend, _ = w.st.PendingTasks(10)
	if st := w.st.GetSessionSettings(pend[0].SessionID); st.Model != "gpt-y" || st.Effort != "" {
		t.Fatalf("second task settings = %+v", st)
	}
}
