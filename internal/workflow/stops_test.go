package workflow

import (
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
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
	{"reverse-engineering", ReverseEngineeringPath,
		stopBehavior{gate: ReverseEngineeringGate, document: ReverseEngineeringPath},
		stopBehavior{gate: ReverseEngineeringGate, document: ReverseEngineeringPath, issue: true}},
	{"requirements", RequirementsPath,
		stopBehavior{gate: "review"}, stopBehavior{}},
	{"stories-plan", StoryPlanPath,
		stopBehavior{gate: StoriesGate, document: StoryPlanPath}, stopBehavior{gate: StoriesGate, document: StoryPlanPath, issue: true}},
	{"stories", StoriesPath,
		stopBehavior{gate: StoriesGate, document: StoriesPath}, stopBehavior{gate: StoriesGate, document: StoriesPath, issue: true}},
	{"workflow-planning", ExecutionPlanPath,
		stopBehavior{gate: "plan", document: ExecutionPlanPath}, stopBehavior{gate: "plan", document: ExecutionPlanPath, issue: true}},
	{"application-design", ApplicationDesignPath,
		stopBehavior{gate: "design", document: ApplicationDesignPath}, stopBehavior{gate: "design", document: ApplicationDesignPath, issue: true}},
	{"units-plan", UnitsPlanPath,
		stopBehavior{gate: "units", document: UnitsPlanPath}, stopBehavior{gate: "units", document: UnitsPlanPath, issue: true}},
	// Part 2 no longer falls back to the approved plan when unit-of-work.md is missing.
	{"units", UnitsPath,
		stopBehavior{gate: "units", document: UnitsPath}, stopBehavior{gate: "units", document: UnitsPath, issue: true}},
	{"functional-design", "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md",
		stopBehavior{gate: "functional-design", document: "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md"}, stopBehavior{gate: "functional-design", document: "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md", issue: true}},
	// A missing Construction batch keeps the questions stop with recovery.
	{"functional-design-questions", "aidlc-docs/construction/plans/u1-orders-functional-design-plan.md",
		stopBehavior{gate: "questions", document: "aidlc-docs/construction/plans/u1-orders-functional-design-plan.md"},
		stopBehavior{gate: "questions", document: "aidlc-docs/construction/plans/u1-orders-functional-design-plan.md", issue: true}},
	{"nfr-requirements", "aidlc-docs/construction/u1-orders/nfr-requirements/nfr-requirements.md",
		stopBehavior{gate: "nfr-requirements", document: "aidlc-docs/construction/u1-orders/nfr-requirements/nfr-requirements.md"}, stopBehavior{gate: "nfr-requirements", document: "aidlc-docs/construction/u1-orders/nfr-requirements/nfr-requirements.md", issue: true}},
	{"nfr-design", "aidlc-docs/construction/u1-orders/nfr-design/nfr-design-patterns.md",
		stopBehavior{gate: "nfr-design", document: "aidlc-docs/construction/u1-orders/nfr-design/nfr-design-patterns.md"}, stopBehavior{gate: "nfr-design", document: "aidlc-docs/construction/u1-orders/nfr-design/nfr-design-patterns.md", issue: true}},
	{"infrastructure-design", "aidlc-docs/construction/u1-orders/infrastructure-design/infrastructure-design.md",
		stopBehavior{gate: "infrastructure-design", document: "aidlc-docs/construction/u1-orders/infrastructure-design/infrastructure-design.md"}, stopBehavior{gate: "infrastructure-design", document: "aidlc-docs/construction/u1-orders/infrastructure-design/infrastructure-design.md", issue: true}},
	{"code-plan", "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md",
		stopBehavior{gate: ConstructionPlanGate, document: "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md"},
		stopBehavior{issue: true}},
	// Without a summary, the code stop reviews the approved plan.
	{"code", "aidlc-docs/construction/u1-orders/code/code-summary.md",
		stopBehavior{gate: CodeGate, document: "aidlc-docs/construction/u1-orders/code/code-summary.md"},
		stopBehavior{gate: CodeGate, document: "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md"}},
	{"build-and-test", BuildAndTestPath,
		stopBehavior{gate: "build-and-test", document: BuildAndTestPath}, stopBehavior{gate: "build-and-test", document: BuildAndTestPath, issue: true}},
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

// The units revision covers the units, their dependencies, and the story map.
func TestUnitsRevisionCoversDependenciesAndStoryMap(t *testing.T) {
	root := copyStop(t, "units")
	before, err := InspectState(root)
	if err != nil || before.Gate != "units" {
		t.Fatalf("units gate: %+v %v", before, err)
	}
	for _, name := range []string{UnitDependenciesPath, UnitStoryMapPath} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("# Changed "+name+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		after, err := InspectState(root)
		if err != nil || after.GateRevision == before.GateRevision || after.GateRevision == "" {
			t.Fatalf("revision ignored %s: %q → %q, %v", name, before.GateRevision, after.GateRevision, err)
		}
		before = after
	}
	if !slices.Equal(before.reviewDocuments, []string{UnitsPath, UnitDependenciesPath, UnitStoryMapPath}) {
		t.Fatalf("units documents: %v", before.reviewDocuments)
	}
}

func setStatus(t *testing.T, root, stage, status string) {
	t.Helper()
	state := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n" +
		"- **Current Stage**: " + stage + "\n- **Status**: " + status + "\n"
	if err := os.WriteFile(filepath.Join(root, stateSource), []byte(state), 0o600); err != nil {
		t.Fatal(err)
	}
}

// Each Inception stop is recognized in English and Portuguese, and two-part
// stages pick the plan or the generated documents from the situation.
func TestInceptionStopsByLanguageAndPart(t *testing.T) {
	for _, test := range []struct {
		fixture, stage, status string
		gate, document         string
		documents              []string
	}{
		{"reverse-engineering", "Reverse Engineering", "Awaiting approval", ReverseEngineeringGate, ReverseEngineeringPath,
			[]string{"aidlc-docs/inception/reverse-engineering/architecture.md", ReverseEngineeringPath}},
		{"reverse-engineering", "Engenharia Reversa", "Aguardando aprovação", ReverseEngineeringGate, ReverseEngineeringPath, nil},
		{"stories", "User Stories - Part 1 Planning", "Awaiting approval", StoriesGate, StoryPlanPath, []string{StoryPlanPath}},
		{"stories", "Histórias de Usuário - Parte 1", "Aguardando aprovação do plano", StoriesGate, StoryPlanPath, nil},
		{"stories", "User Stories - Part 2 Generation", "Awaiting approval", StoriesGate, StoriesPath, []string{StoriesPath, PersonasPath}},
		{"stories", "Histórias de Usuário - Parte 2", "Aguardando revisão", StoriesGate, StoriesPath, nil},
		{"stories", "User Stories", "Awaiting approval", StoriesGate, StoriesPath, nil},
		{"stories-plan", "User Stories", "Awaiting approval", StoriesGate, StoryPlanPath, nil},
		{"application-design", "Application Design", "Awaiting approval", "design", ApplicationDesignPath,
			[]string{ApplicationDesignPath, "aidlc-docs/inception/application-design/components.md"}},
		{"application-design", "Design da Aplicação", "Aguardando aprovação", "design", ApplicationDesignPath, nil},
		{"units", "Units Generation - Part 1 Planning", "Awaiting approval", "units", UnitsPlanPath, []string{UnitsPlanPath}},
		{"units", "Geração de Unidades - Parte 2", "Aguardando aprovação", "units", UnitsPath, nil},
		{"units", "Units Generation", "Awaiting approval", "units", UnitsPath, nil},
		{"units-plan", "Units Generation", "Awaiting approval", "units", UnitsPlanPath, nil},
	} {
		t.Run(test.stage+"/"+test.fixture, func(t *testing.T) {
			root := copyStop(t, test.fixture)
			setStatus(t, root, test.stage, test.status)
			state, err := InspectState(root)
			if err != nil || state.Gate != test.gate || state.GateDocument != test.document || state.GateIssue != "" || state.GateRevision == "" {
				t.Fatalf("stop: %+v %v", state, err)
			}
			if test.documents != nil && !slices.Equal(state.reviewDocuments, test.documents) {
				t.Fatalf("documents: %v", state.reviewDocuments)
			}
			for _, document := range state.reviewDocuments {
				if !slices.ContainsFunc(state.Artifacts, func(artifact Artifact) bool { return artifact.Path == document }) {
					t.Fatalf("%s missing from artifacts", document)
				}
			}
		})
	}
}

// Revisions of stops that existed before the catalog stay byte-for-byte.
func TestExistingStopRevisionsAreUnchanged(t *testing.T) {
	for _, test := range []struct{ fixture, document string }{
		{"requirements", RequirementsPath},
		{"workflow-planning", ExecutionPlanPath},
		{"units-plan", UnitsPlanPath},
	} {
		root := copyStop(t, test.fixture)
		state, err := InspectState(root)
		data, readErr := os.ReadFile(filepath.Join(root, test.document))
		if err != nil || readErr != nil || state.GateRevision != digest(data) {
			t.Fatalf("%s revision changed: %+v %v %v", test.fixture, state, err, readErr)
		}
	}
	root := copyStop(t, "code-plan")
	state, err := InspectState(root)
	data, readErr := os.ReadFile(filepath.Join(root, state.GateDocument))
	if err != nil || readErr != nil || state.GateRevision != ConstructionPlanRevision(state.GateDocument, data) {
		t.Fatalf("construction plan revision changed: %+v %v %v", state, err, readErr)
	}
}

func setConstructionStatus(t *testing.T, root, unit, stage, status string) {
	t.Helper()
	state := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n"
	if unit != "" {
		state += "- **Current Unit**: " + unit + "\n"
	}
	state += "- **Current Stage**: " + stage + "\n- **Status**: " + status + "\n"
	if err := os.WriteFile(filepath.Join(root, stateSource), []byte(state), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestConstructionStopsLocateTheUnitDocuments(t *testing.T) {
	const folder = "aidlc-docs/construction/u1-orders/"
	for _, test := range []struct {
		fixture, unit, stage, status string
		gate, document, issue        string
		documents                    []string
	}{
		{fixture: "functional-design", unit: "u1-orders", stage: "Functional Design", status: "Awaiting approval",
			gate: "functional-design", document: folder + "functional-design/business-logic-model.md",
			documents: []string{folder + "functional-design/business-logic-model.md", folder + "functional-design/business-rules.md"}},
		{fixture: "functional-design", unit: "Unit 1 - Orders", stage: "Design Funcional", status: "Aguardando aprovação",
			gate: "functional-design", document: folder + "functional-design/business-logic-model.md"},
		{fixture: "functional-design", stage: "Functional Design", status: "Awaiting approval",
			gate: "functional-design", issue: "Identifique a unidade atual"},
		{fixture: "infrastructure-design", unit: "u1", stage: "Infrastructure Design", status: "Awaiting approval",
			gate: "infrastructure-design", document: folder + "infrastructure-design/infrastructure-design.md",
			documents: []string{folder + "infrastructure-design/deployment-architecture.md", folder + "infrastructure-design/infrastructure-design.md",
				"aidlc-docs/construction/shared-infrastructure.md"}},
		{fixture: "nfr-design", unit: "u1-orders", stage: "NFR Design", status: "Aguardando revisão",
			gate: "nfr-design", document: folder + "nfr-design/nfr-design-patterns.md"},
		{fixture: "nfr-requirements", unit: "u1-orders", stage: "NFR Requirements", status: "Awaiting approval",
			gate: "nfr-requirements", document: folder + "nfr-requirements/nfr-requirements.md"},
		{fixture: "code", unit: "u1-orders", stage: "Code Generation - Part 2", status: "Awaiting code review",
			gate: CodeGate, document: folder + "code/code-summary.md",
			documents: []string{folder + "code/code-summary.md", "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md"}},
		{fixture: "code", unit: "u1-orders", stage: "Geração de Código - Parte 2", status: "Aguardando aprovação",
			gate: CodeGate, document: folder + "code/code-summary.md"},
		// An ambiguous Code Generation review keeps today's guidance without a stop.
		{fixture: "code", unit: "u1-orders", stage: "Code Generation", status: "Awaiting approval", issue: "Confira Current Stage"},
		{fixture: "build-and-test", stage: "Build and Test", status: "Awaiting approval", gate: "build-and-test",
			document: BuildAndTestPath, documents: []string{BuildAndTestPath, "aidlc-docs/construction/build-and-test/unit-test-instructions.md"}},
		{fixture: "build-and-test", stage: "Build and Test", status: "In progress"},
	} {
		t.Run(test.stage+"/"+test.unit, func(t *testing.T) {
			root := copyStop(t, test.fixture)
			setConstructionStatus(t, root, test.unit, test.stage, test.status)
			state, err := InspectState(root)
			if err != nil || state.Gate != test.gate || state.GateDocument != test.document {
				t.Fatalf("stop: %+v %v", state, err)
			}
			if test.issue != "" {
				if !strings.Contains(state.GateIssue, test.issue) || state.GateRevision != "" {
					t.Fatalf("issue: %+v", state)
				}
				return
			}
			if test.gate != "" && (state.GateIssue != "" || state.GateRevision == "") {
				t.Fatalf("stop without revision: %+v", state)
			}
			if test.documents != nil && !slices.Equal(state.reviewDocuments, test.documents) {
				t.Fatalf("documents: %v", state.reviewDocuments)
			}
			if test.gate == "build-and-test" && state.GateUnit != "" || test.gate == "functional-design" && state.GateUnit != test.unit {
				t.Fatalf("unit: %q", state.GateUnit)
			}
		})
	}
	t.Run("two candidate folders", func(t *testing.T) {
		root := copyStop(t, "functional-design")
		if err := os.MkdirAll(filepath.Join(root, "aidlc-docs/construction/u1-legacy/functional-design"), 0o755); err != nil {
			t.Fatal(err)
		}
		setConstructionStatus(t, root, "u1", "Functional Design", "Awaiting approval")
		state, err := InspectState(root)
		if err != nil || state.Gate != "functional-design" || state.GateRevision != "" || !strings.Contains(state.GateIssue, "mais de uma pasta") {
			t.Fatalf("ambiguous unit: %+v %v", state, err)
		}
	})
}
