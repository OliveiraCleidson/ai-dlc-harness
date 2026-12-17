package workflow

import (
	"io/fs"
	"os"
	"path/filepath"
	"testing"
)

// copyStop copies a synthetic project from testdata/stops so a test can change it.
func copyStop(t *testing.T, name string) string {
	t.Helper()
	source := filepath.Join("testdata", "stops", name)
	target := t.TempDir()
	err := filepath.WalkDir(source, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(source, path)
		if err != nil || entry.IsDir() {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		destination := filepath.Join(target, relative)
		if err := os.MkdirAll(filepath.Dir(destination), 0o755); err != nil {
			return err
		}
		return os.WriteFile(destination, data, 0o600)
	})
	if err != nil {
		t.Fatal(err)
	}
	return target
}

type stopBehavior struct {
	gate     string
	document string
	issue    bool
}

// Each synthetic project waits at one human stop of AI-DLC v1. The table
// characterizes the gate the Harness offers for it, and what happens when the
// stage's main document is missing.
var humanStops = []struct {
	name    string
	main    string
	present stopBehavior
	missing stopBehavior
}{
	{"reverse-engineering", "aidlc-docs/inception/reverse-engineering/business-overview.md",
		stopBehavior{}, stopBehavior{}},
	{"requirements", RequirementsPath,
		stopBehavior{gate: "review"}, stopBehavior{}},
	{"stories-plan", StoryPlanPath,
		stopBehavior{}, stopBehavior{}},
	{"stories", "aidlc-docs/inception/user-stories/stories.md",
		stopBehavior{}, stopBehavior{}},
	{"workflow-planning", ExecutionPlanPath,
		stopBehavior{gate: "plan", document: ExecutionPlanPath}, stopBehavior{gate: "plan", document: ExecutionPlanPath, issue: true}},
	{"application-design", "aidlc-docs/inception/application-design/application-design.md",
		stopBehavior{}, stopBehavior{}},
	{"units-plan", UnitsPlanPath,
		stopBehavior{gate: "units", document: UnitsPlanPath}, stopBehavior{gate: "units", document: UnitsPlanPath, issue: true}},
	// Without unit-of-work.md the units gate falls back to the plan, which is already approved.
	{"units", UnitsPath,
		stopBehavior{gate: "units", document: UnitsPath}, stopBehavior{gate: "units", document: UnitsPlanPath}},
	{"functional-design", "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md",
		stopBehavior{}, stopBehavior{}},
	{"functional-design-questions", "aidlc-docs/construction/plans/u1-orders-functional-design-plan.md",
		stopBehavior{}, stopBehavior{}},
	{"nfr-requirements", "aidlc-docs/construction/u1-orders/nfr-requirements/nfr-requirements.md",
		stopBehavior{}, stopBehavior{}},
	{"nfr-design", "aidlc-docs/construction/u1-orders/nfr-design/nfr-design-patterns.md",
		stopBehavior{}, stopBehavior{}},
	{"infrastructure-design", "aidlc-docs/construction/u1-orders/infrastructure-design/infrastructure-design.md",
		stopBehavior{}, stopBehavior{}},
	{"code-plan", "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md",
		stopBehavior{gate: ConstructionPlanGate, document: "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md"},
		stopBehavior{issue: true}},
	{"code", "aidlc-docs/construction/u1-orders/code/code-summary.md",
		stopBehavior{}, stopBehavior{}},
	{"build-and-test", "aidlc-docs/construction/build-and-test/build-and-test-summary.md",
		stopBehavior{}, stopBehavior{}},
}

func TestHumanStopMatrixCharacterization(t *testing.T) {
	check := func(t *testing.T, root string, want stopBehavior) {
		t.Helper()
		state, err := InspectState(root)
		if err != nil {
			t.Fatal(err)
		}
		if state.Stale {
			t.Fatalf("fixture state was not recognized: %+v", state)
		}
		if state.Gate != want.gate || state.GateDocument != want.document || (state.GateIssue != "") != want.issue {
			t.Fatalf("gate %q document %q issue %q, want %+v", state.Gate, state.GateDocument, state.GateIssue, want)
		}
		if state.Gate != "" && !want.issue && state.GateRevision == "" {
			t.Fatalf("gate %s without a revision", state.Gate)
		}
	}
	for _, stop := range humanStops {
		t.Run(stop.name, func(t *testing.T) {
			root := copyStop(t, stop.name)
			check(t, root, stop.present)
			if err := os.Remove(filepath.Join(root, filepath.FromSlash(stop.main))); err != nil {
				t.Fatal(err)
			}
			t.Run("missing document", func(t *testing.T) { check(t, root, stop.missing) })
		})
	}
}

// The units revision covers only unit-of-work.md today. Dependencies and the
// story map can change without invalidating an approval in progress.
func TestUnitsRevisionCharacterization(t *testing.T) {
	root := copyStop(t, "units")
	before, err := InspectState(root)
	if err != nil || before.Gate != "units" {
		t.Fatalf("units gate: %+v %v", before, err)
	}
	for _, name := range []string{"unit-of-work-dependency.md", "unit-of-work-story-map.md"} {
		path := filepath.Join(root, "aidlc-docs/inception/application-design", name)
		if err := os.WriteFile(path, []byte("# Changed\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	after, err := InspectState(root)
	if err != nil || after.GateRevision != before.GateRevision {
		t.Fatalf("revision changed with dependencies or story map: %q → %q, %v", before.GateRevision, after.GateRevision, err)
	}
}
