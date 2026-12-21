package store

import (
	"encoding/json"
	"testing"
)

func newGroupFixture(t *testing.T) (*Store, *Group) {
	t.Helper()
	st, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	g := &Group{Title: "g", Cwd: "/tmp", Phase: "discuss", Host: "claude"}
	err = st.CreateGroup(g, []*GroupMember{
		{Name: "claude", Agent: "claude", SessionID: "s1", Role: "host"},
		{Name: "codex", Agent: "codex", SessionID: "s2"},
	})
	if err != nil {
		t.Fatal(err)
	}
	return st, g
}

func TestGroupCRUD(t *testing.T) {
	st, g := newGroupFixture(t)
	got, err := st.GetGroup(g.ID)
	if err != nil || got.Title != "g" || got.Phase != "discuss" || got.Settings != "{}" {
		t.Fatalf("%+v %v", got, err)
	}
	mem, _ := st.GroupMembers(g.ID)
	if len(mem) != 2 || mem[0].Name != "claude" || mem[0].Role != "host" || mem[1].Role != "member" {
		t.Fatalf("members = %+v", mem)
	}
	if err := st.AddGroupMember(&GroupMember{GroupID: g.ID, Name: "codex", Agent: "codex", SessionID: "x"}); err == nil {
		t.Fatal("duplicate member name accepted")
	}
	got.Phase, got.NeedsYou = "execute", true
	if err := st.SaveGroup(got); err != nil {
		t.Fatal(err)
	}
	if again, _ := st.GetGroup(g.ID); again.Phase != "execute" || !again.NeedsYou {
		t.Fatalf("%+v", again)
	}
	_ = st.SetMemberSeen(g.ID, "codex", 7)
	_ = st.SetMemberSeen(g.ID, "codex", 3) // never moves back
	if mem, _ := st.GroupMembers(g.ID); mem[1].LastSeenSeq != 7 {
		t.Fatalf("last_seen_seq = %d", mem[1].LastSeenSeq)
	}
	if list, _ := st.ListGroups(); len(list) != 1 {
		t.Fatal("list")
	}
	if _, err := st.InsertGroupEvent(&GroupEvent{GroupID: g.ID, Kind: "msg", Sender: "user", Body: "x"}); err != nil {
		t.Fatal(err)
	}
	if err := st.DeleteGroup(g.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := st.GetGroup(g.ID); err == nil {
		t.Fatal("group survived delete")
	}
	if mem, _ := st.GroupMembers(g.ID); len(mem) != 0 {
		t.Fatal("members survived delete")
	}
	if st.GroupLastSeq(g.ID) != 0 {
		t.Fatal("events survived delete")
	}
}

func TestGroupDeliverOnce(t *testing.T) {
	st, g := newGroupFixture(t)
	mk := func(kind, target string, hop int) *GroupEvent {
		return &GroupEvent{GroupID: g.ID, Kind: kind, Root: 5, Sender: "user", Target: target, Hop: hop}
	}
	ok, err := st.InsertGroupEvent(mk("deliver", "codex", 1))
	if err != nil || !ok {
		t.Fatalf("first deliver: %v %v", ok, err)
	}
	if ok, _ := st.InsertGroupEvent(mk("deliver", "codex", 1)); ok {
		t.Fatal("same delivery inserted twice")
	}
	for _, e := range []*GroupEvent{mk("deliver", "claude", 1), mk("deliver", "codex", 2), mk("assign", "codex", 1)} {
		if ok, _ := st.InsertGroupEvent(e); !ok {
			t.Fatalf("distinct delivery rejected: %+v", e)
		}
	}
	// the constraint is only for deliveries: messages repeat freely
	for i := 0; i < 2; i++ {
		if ok, _ := st.InsertGroupEvent(&GroupEvent{GroupID: g.ID, Kind: "msg", Root: 5, Sender: "codex", Hop: 1}); !ok {
			t.Fatal("msg rejected")
		}
	}
}

func TestGroupEventPagingUnreadAndOutstanding(t *testing.T) {
	st, g := newGroupFixture(t)
	var seqs []int64
	for i := 0; i < 5; i++ {
		e := &GroupEvent{GroupID: g.ID, Kind: "msg", Sender: "codex", Body: "m"}
		if i == 4 {
			e.Meta = json.RawMessage(`{"quiet":true}`)
		}
		if _, err := st.InsertGroupEvent(e); err != nil {
			t.Fatal(err)
		}
		seqs = append(seqs, e.Seq)
	}
	after, _ := st.GroupEventsAfter(g.ID, seqs[1], 10)
	if len(after) != 3 || after[0].Seq != seqs[2] {
		t.Fatalf("after = %d", len(after))
	}
	before, _ := st.GroupEventsBefore(g.ID, seqs[4], 2)
	if len(before) != 2 || before[0].Seq != seqs[2] || before[1].Seq != seqs[3] {
		t.Fatalf("before = %+v", before)
	}
	newest, _ := st.GroupEventsBefore(g.ID, 0, 2)
	if len(newest) != 2 || newest[1].Seq != seqs[4] {
		t.Fatal("newest page")
	}
	if n := st.GroupUnread(g); n != 4 { // the quiet one does not count
		t.Fatalf("unread = %d", n)
	}
	_ = st.MarkGroupRead(g.ID, seqs[2])
	g2, _ := st.GetGroup(g.ID)
	if n := st.GroupUnread(g2); n != 1 {
		t.Fatalf("unread after read = %d", n)
	}

	d := &GroupEvent{GroupID: g.ID, Kind: "deliver", Root: 9, Sender: "user", Target: "codex", Hop: 1}
	_, _ = st.InsertGroupEvent(d)
	if st.GroupOutstanding(g.ID, 9) != 1 {
		t.Fatal("unlaunched delivery is outstanding")
	}
	_ = st.SetGroupEventTask(d.Seq, "t1")
	if st.GroupOutstanding(g.ID, 9) != 1 {
		t.Fatal("delivery without reply is outstanding")
	}
	if found, err := st.GroupDeliveryByTask("t1"); err != nil || found.Seq != d.Seq {
		t.Fatalf("by task: %v", err)
	}
	if st.GroupHasReply("t1") {
		t.Fatal("no reply yet")
	}
	_, _ = st.InsertGroupEvent(&GroupEvent{GroupID: g.ID, Kind: "msg", Root: 9, Sender: "codex", TaskID: "t1"})
	if st.GroupOutstanding(g.ID, 9) != 0 || !st.GroupHasReply("t1") {
		t.Fatal("reply should resolve the delivery")
	}
}

func TestGroupRequestIDLookupAndFinishHook(t *testing.T) {
	st, g := newGroupFixture(t)
	e := &GroupEvent{GroupID: g.ID, Kind: "msg", Sender: "user", Meta: json.RawMessage(`{"request_id":"r1"}`)}
	_, _ = st.InsertGroupEvent(e)
	if got, err := st.GroupEventByRequest(g.ID, "r1"); err != nil || got.Seq != e.Seq {
		t.Fatalf("lookup: %v", err)
	}
	if _, err := st.GroupEventByRequest(g.ID, "nope"); err == nil {
		t.Fatal("unknown request id found")
	}

	var finished []string
	st.OnTaskFinished = func(id string) { finished = append(finished, id) }
	task := &Task{SessionID: "s", Agent: "codex", Cwd: "/", Prompt: "p"}
	_ = st.CreateTask(task)
	_ = st.FinishTask(task.ID, StatusCompleted, nil, "", "")
	t2 := &Task{SessionID: "s", Agent: "codex", Cwd: "/", Prompt: "p"}
	_ = st.CreateTask(t2)
	if ok, _ := st.FinishTaskIfPending(t2.ID, StatusCancelled, "x"); !ok {
		t.Fatal("pending cancel")
	}
	if len(finished) != 2 || finished[0] != task.ID || finished[1] != t2.ID {
		t.Fatalf("hook calls = %v", finished)
	}
	if got := st.LastAssistantText(task.ID); got != "" {
		t.Fatalf("no assistant text expected, got %q", got)
	}
	p, _ := json.Marshal(map[string]string{"text": "final"})
	_, _ = st.InsertEvent(&Event{SessionID: "s", TaskID: task.ID, TaskSeq: 1, TS: "t", Kind: "assistant", Payload: p})
	if got := st.LastAssistantText(task.ID); got != "final" {
		t.Fatalf("assistant text = %q", got)
	}
}
