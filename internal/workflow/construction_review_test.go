package workflow

import (
	"testing"
)

func TestConstructionPlanReviewDistinguishesPlanningFromExecution(t *testing.T) {
	cases := []struct {
		stage, status     string
		pending, planning bool
	}{
		{"Code Generation Part 1", "Awaiting approval", true, true},
		{"Code Generation", "Plano da U3 aguardando aprovação", true, true},
		{"Code Generation", "Awaiting approval", true, false},
		{"Code Generation — Plan Execution", "Awaiting approval", false, false},
		{"Code Generation", "Code review required", false, false},
		{"Code Generation", "Part 2: generation complete; awaiting approval", false, false},
		{"Geração de código", "Execução do plano aguardando aprovação", false, false},
		{"Build and Test", "Ready to proceed", false, false},
	}
	for _, test := range cases {
		t.Run(test.stage+"/"+test.status, func(t *testing.T) {
			state := State{Phase: "construction", Stage: test.stage, Status: test.status}
			pending, planning := awaitingConstructionPlan(state)
			if pending != test.pending || planning != test.planning {
				t.Fatalf("pending=%t planning=%t; want pending=%t planning=%t", pending, planning, test.pending, test.planning)
			}
		})
	}
}

func TestConstructionReviewRecognizesTheDocumentedUnitName(t *testing.T) {
	root := t.TempDir()
	const plan = constructionPlans + "/payment-service" + codePlanSuffix
	writeProjectFile(t, root, plan, "# Payment Service\n")
	writeProjectFile(t, root, constructionPlans+"/u20-payment-service"+codePlanSuffix, "# Different unit\n")
	writeProjectFile(t, root, constructionPlans+"/payments-api"+codePlanSuffix, "# Similar name without matching identity\n")
	writeProjectFile(t, root, constructionPlans+"/unit"+codePlanSuffix, "# No unit identity\n")
	for _, test := range []struct{ unit, expected string }{
		{"Payment Service", plan},
		{"Unit 2 — Payment Service", plan},
		{"Unidade 2: Payment Service (2 de 6)", plan},
		{"Payment", ""},
		{"Payments", ""},
		{"U2", ""},
		{"Unit", ""},
	} {
		t.Run(test.unit, func(t *testing.T) {
			writeProjectFile(t, root, stateSource, "# AI-DLC State Tracking\n\n## Current Status\n"+
				"- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Code Generation Part 1\n"+
				"- **Current Unit**: "+test.unit+"\n- **Status**: Awaiting approval\n")
			state, err := ProjectState(root)
			if err != nil || state.GateDocument != test.expected || (state.GateRevision != "") != (test.expected != "") {
				t.Fatalf("wrong unit review: %+v %v", state, err)
			}
		})
	}
}

func TestConstructionReviewUsesOnlyTheCurrentUnitsPlan(t *testing.T) {
	root := t.TempDir()
	const plan = "# Identical template\n"
	const u1 = constructionPlans + "/u1-previous" + codePlanSuffix
	const u3 = constructionPlans + "/u3-current" + codePlanSuffix
	writeProjectFile(t, root, u1, plan)
	writeState := func(unitLine, stage string) {
		writeProjectFile(t, root, stateSource, "# AI-DLC State Tracking\n\n## Current Status\n"+
			"- **Lifecycle Phase**: CONSTRUCTION\n"+unitLine+
			"- **Current Stage**: "+stage+"\n"+
			"- **Status**: Awaiting approval\n")
	}
	writeState("", "Code-Generation Part 1")
	state, err := ProjectState(root)
	if err != nil || state.Gate != "" || state.GateIssue == "" || state.GateRevision != "" {
		t.Fatalf("selected a previous plan without a unit: %+v %v", state, err)
	}
	writeState("- **Current Unit:** U1 Previous\n", "Code Generation (Part 1 — planning)")
	previous, err := ProjectState(root)
	if err != nil || previous.GateDocument != u1 || previous.GateRevision == "" {
		t.Fatalf("missing exact current plan: %+v %v", previous, err)
	}
	writeState("- **Current Unit**: U3 Current\n", "Code Generation (Part 1 — planning)")
	state, err = ProjectState(root)
	if err != nil || state.Gate != "" || state.GateIssue == "" || state.GateRevision != "" {
		t.Fatalf("selected a plan for a different unit: %+v %v", state, err)
	}
	writeProjectFile(t, root, u3, plan)
	state, err = ProjectState(root)
	if err != nil || state.GateDocument != u3 || state.GateRevision == previous.GateRevision ||
		state.GateDocumentDigest != previous.GateDocumentDigest {
		t.Fatalf("identity did not bind the active path and bytes: %+v %v", state, err)
	}
	writeProjectFile(t, root, constructionPlans+"/u3-duplicate"+codePlanSuffix, "# Other possible revision\n")
	state, err = ProjectState(root)
	if err != nil || state.Gate != "" || state.GateIssue == "" || state.GateRevision != "" {
		t.Fatalf("selected one of two ambiguous plans: %+v %v", state, err)
	}
	writeState("- **Current Unit**: U3 Current\n", "Code Generation Part 2 (Plan Execution)")
	state, err = ProjectState(root)
	if err != nil || state.Gate == ConstructionPlanGate {
		t.Fatalf("part two was mistaken for a plan review: %+v %v", state, err)
	}
}
