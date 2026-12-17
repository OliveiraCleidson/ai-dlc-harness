package agents

import (
	"context"
	"strings"
	"testing"

	"aidlc/internal/harness"
	"aidlc/internal/workflow"
)

func TestCoordinatorGuidesEveryStopWithoutChangingTheProfileRevision(t *testing.T) {
	root := t.TempDir()
	store, err := harness.Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	base := workflow.Profile{ID: "execution", Revision: "profile-v1", Prompt: "Base."}
	for _, test := range []struct {
		role     projectRole
		planning bool
		want     []string
	}{
		{planning, true, []string{"Units Generation - Part 2 Generation", "'Status: Awaiting approval'", "EXECUTE ou SKIP",
			"'US-01'", workflow.UnitDependenciesPath, "'Depends on'", workflow.UnitStoryMapPath}},
		{construction, false, []string{"'Current Unit'", "Code Generation - Part 2 Generation", "{unidade}-{etapa}-plan.md",
			"'Status: Waiting for user answers'", "'- [x]'", "/code/"}},
	} {
		session := &coordinatorSession{store: store, role: test.role}
		if test.planning {
			session.planning = &harness.PlanningWorkspace{Path: root}
		}
		profile := coordinatorProfile(context.WithValue(context.Background(), turnScopeKey{}, session), base)
		for _, text := range test.want {
			if !strings.Contains(profile.Prompt, text) {
				t.Errorf("%s prompt misses %q", test.role, text)
			}
		}
		want := base.Revision
		if test.role != construction {
			want = "shared-v1:" + string(test.role) + ":" + base.Revision
		}
		if profile.Revision != want {
			t.Errorf("%s profile revision changed: %q", test.role, profile.Revision)
		}
	}
	consult := coordinatorProfile(context.WithValue(context.Background(), turnScopeKey{}, &coordinatorSession{store: store, role: consultation}), base)
	if strings.Contains(consult.Prompt, "Awaiting approval") {
		t.Error("the read-only consultation received the stop guide")
	}
}
