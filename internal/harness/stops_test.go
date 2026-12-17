package harness

import (
	"encoding/json"
	"testing"

	"aidlc/internal/workflow"
)

func TestInceptionStopsAdmitDecisionsForTheCurrentRevision(t *testing.T) {
	for _, test := range []struct {
		gate, stage, document string
		files                 map[string]string
	}{
		{workflow.ReverseEngineeringGate, "Reverse Engineering", workflow.ReverseEngineeringPath,
			map[string]string{workflow.ReverseEngineeringPath: "# Business overview\n"}},
		{workflow.StoriesGate, "User Stories - Part 2 Generation", workflow.StoriesPath,
			map[string]string{workflow.StoriesPath: "# Stories\n", workflow.PersonasPath: "# Personas\n"}},
		{"design", "Application Design", workflow.ApplicationDesignPath,
			map[string]string{workflow.ApplicationDesignPath: "# Design\n"}},
	} {
		t.Run(test.gate, func(t *testing.T) {
			root := t.TempDir()
			put(t, root, "vision.md", "# Visão\n")
			put(t, root, "tech-env.md", "# Ambiente\n")
			for name, text := range test.files {
				put(t, root, name, text)
			}
			put(t, root, statePath, journeyState(test.stage, "Awaiting approval"))
			store, err := Open(root)
			if err != nil {
				t.Fatal(err)
			}
			defer store.Close()
			state, err := workflow.ProjectState(root)
			if err != nil || state.Gate != test.gate || state.GateDocument != test.document || state.GateRevision == "" {
				t.Fatalf("stop: %+v %v", state, err)
			}
			if err := store.AdmitTurn(t.Context(), false, nil, "Continue"); err == nil {
				t.Fatal("an untyped turn bypassed the stop")
			}
			stale := &Intent{ID: "stale", Gate: test.gate, Revision: "old", Operation: "approve"}
			if err := store.AdmitTurn(t.Context(), false, stale, "Approve"); err == nil {
				t.Fatal("a stale revision was approved")
			}
			wrong := &Intent{ID: "wrong", Gate: "plan", Revision: state.GateRevision, Operation: "approve"}
			if err := store.AdmitTurn(t.Context(), false, wrong, "Approve"); err == nil {
				t.Fatal("approval for another stop was admitted")
			}
			approve := &Intent{ID: "approve", Gate: test.gate, Revision: state.GateRevision, Operation: "approve"}
			if err := store.AdmitTurn(t.Context(), false, approve, "Approve"); err != nil {
				t.Fatal(err)
			}
			var payload string
			if err := store.db.QueryRow("SELECT payload FROM decisions WHERE id='approve'").Scan(&payload); err != nil {
				t.Fatal(err)
			}
			var receipt turnReceipt
			if err := json.Unmarshal([]byte(payload), &receipt); err != nil {
				t.Fatal(err)
			}
			legacy := test.gate == "design"
			if legacy != (receipt.Document == "") || legacy != (receipt.Stage == "") {
				t.Fatalf("receipt scope: %s", payload)
			}
			if !legacy && (receipt.Document != test.document || receipt.Stage != test.stage) {
				t.Fatalf("receipt scope: %s", payload)
			}
			put(t, root, test.document, "# Changed after approval\n")
			if err := store.AdmitTurn(t.Context(), false, &Intent{ID: "again", Gate: test.gate, Revision: state.GateRevision, Operation: "approve"}, "Approve"); err == nil {
				t.Fatal("approved a revision that no longer exists")
			}
		})
	}
}

func constructionStatus(unit, stage, status string) string {
	text := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n"
	if unit != "" {
		text += "- **Current Unit**: " + unit + "\n"
	}
	return text + "- **Current Stage**: " + stage + "\n- **Status**: " + status + "\n"
}

// Would fail before the stop catalog: an authorized project at a design stop
// reopened as planning and lost the Construction role.
func TestAuthorizedProjectKeepsConstructionRoleAtEveryStop(t *testing.T) {
	const folder = "aidlc-docs/construction/u1-orders/"
	for _, test := range []struct {
		gate, unit, stage string
		files             map[string]string
		document          string
	}{
		{"functional-design", "u1-orders", "Functional Design", map[string]string{
			folder + "functional-design/business-logic-model.md": "# Model\n"}, folder + "functional-design/business-logic-model.md"},
		{"nfr-requirements", "u1-orders", "NFR Requirements", map[string]string{
			folder + "nfr-requirements/nfr-requirements.md": "# NFR\n"}, folder + "nfr-requirements/nfr-requirements.md"},
		{"nfr-design", "u1-orders", "NFR Design", map[string]string{
			folder + "nfr-design/nfr-design-patterns.md": "# Patterns\n"}, folder + "nfr-design/nfr-design-patterns.md"},
		{"infrastructure-design", "u1-orders", "Infrastructure Design", map[string]string{
			folder + "infrastructure-design/infrastructure-design.md": "# Infra\n"}, folder + "infrastructure-design/infrastructure-design.md"},
		{workflow.CodeGate, "u1-orders", "Code Generation - Part 2", map[string]string{
			folder + "code/summary.md": "# Summary\n"}, folder + "code/summary.md"},
		{"build-and-test", "", "Build and Test", map[string]string{
			workflow.BuildAndTestPath: "# Results\n"}, workflow.BuildAndTestPath},
	} {
		t.Run(test.gate, func(t *testing.T) {
			ctx := t.Context()
			root := t.TempDir()
			projectFiles(t, root, "- [x] Units Generation")
			store, err := Open(root)
			if err != nil {
				t.Fatal(err)
			}
			defer store.Close()
			status := func() (Progress, error) {
				state, err := workflow.ProjectState(root)
				if err != nil {
					return Progress{}, err
				}
				return store.progress(state)
			}
			ready, err := status()
			if err != nil || ready.Boundary == nil || ready.Boundary.Mode != "ready" {
				t.Fatalf("handoff: %+v %v", ready.Boundary, err)
			}
			if err := store.decide(ctx, Decision{"authorize", "authorize", ready.Boundary.Revision}); err != nil {
				t.Fatal(err)
			}
			if err := store.AdmitTurn(ctx, true, nil, "Implement"); err != nil {
				t.Fatal(err)
			}
			if err := store.MarkConstructionStarted(); err != nil {
				t.Fatal(err)
			}
			for name, text := range test.files {
				put(t, root, name, text)
			}
			put(t, root, statePath, constructionStatus(test.unit, test.stage, "Awaiting approval"))
			if mode, err := store.Mode(); err != nil || mode != "construction" {
				t.Fatalf("the stop dropped the Construction role: %q %v", mode, err)
			}
			progress, err := status()
			if err != nil || progress.Gate != test.gate || progress.GateDocument != test.document || progress.GateRevision == "" ||
				progress.Boundary == nil || progress.Boundary.Mode != "construction" || progress.Journey != nil {
				t.Fatalf("stop: %+v %v", progress, err)
			}
			if err := store.AdmitTurn(ctx, true, nil, "Keep going"); err == nil {
				t.Fatal("an untyped turn bypassed the stop")
			}
			if err := store.AdmitTurn(ctx, false, &Intent{"planning", test.gate, progress.GateRevision, "approve"}, "Approve"); err == nil {
				t.Fatal("the planning role approved a Construction stop")
			}
			if err := store.AdmitTurn(ctx, true, &Intent{"wrong", workflow.ConstructionPlanGate, progress.GateRevision, "approve"}, "Approve"); err == nil {
				t.Fatal("approval for another stop was admitted")
			}
			if err := store.AdmitTurn(ctx, true, &Intent{"stale", test.gate, "old", "approve"}, "Approve"); err == nil {
				t.Fatal("a stale revision was approved")
			}
			adjust := &Intent{"adjust", test.gate, progress.GateRevision, "adjust"}
			if err := store.AdmitTurn(ctx, true, adjust, "Adjust"); err != nil {
				t.Fatalf("adjustment refused: %v", err)
			}
			approve := &Intent{"approve", test.gate, progress.GateRevision, "approve"}
			if err := store.AdmitTurn(ctx, true, approve, "Approve"); err != nil {
				t.Fatal(err)
			}
			var payload string
			if err := store.db.QueryRow("SELECT payload FROM decisions WHERE id='approve'").Scan(&payload); err != nil {
				t.Fatal(err)
			}
			var receipt turnReceipt
			if err := json.Unmarshal([]byte(payload), &receipt); err != nil || receipt.Document != test.document ||
				receipt.Unit != test.unit || receipt.Stage != test.stage {
				t.Fatalf("receipt: %s %v", payload, err)
			}
			if err := store.ConfirmTurn(approve); err == nil {
				t.Fatal("confirmed while the stop is still pending")
			}
			put(t, root, statePath, constructionStatus(test.unit, "Code Generation", "In progress"))
			if err := store.ConfirmTurn(approve); err != nil {
				t.Fatal(err)
			}
			if mode, err := store.Mode(); err != nil || mode != "construction" {
				t.Fatalf("role after the stop: %q %v", mode, err)
			}
		})
	}
}

func TestAmbiguousUnitOffersNoConstructionApproval(t *testing.T) {
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	put(t, root, "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md", "# Model\n")
	put(t, root, "aidlc-docs/construction/u1-legacy/functional-design/business-logic-model.md", "# Old\n")
	put(t, root, statePath, constructionStatus("u1", "Functional Design", "Awaiting approval"))
	state, err := workflow.InspectState(root)
	if err != nil || state.Gate != "functional-design" || state.GateRevision != "" || state.GateIssue == "" {
		t.Fatalf("ambiguous unit: %+v %v", state, err)
	}
}
