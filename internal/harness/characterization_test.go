package harness

import (
	"encoding/json"
	"strings"
	"testing"

	"aidlc/internal/workflow"
)

// managedConstruction returns a managed journey whose Construction session is
// authorized and started, with the checkpoint matching the state file.
func managedConstruction(t *testing.T) (string, *Store, Progress) {
	t.Helper()
	root, store := startJourney(t)
	projectFiles(t, root, "- [x] Units Generation")
	state, err := workflow.InspectState(root)
	if err != nil {
		t.Fatal(err)
	}
	checkpoint, err := json.Marshal(journeyCheckpoint{}.withState(state))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.db.Exec("UPDATE journey SET step=?,checkpoint=?", journeyInception, string(checkpoint)); err != nil {
		t.Fatal(err)
	}
	ready, err := Status(root)
	if err != nil || ready.Boundary == nil || ready.Boundary.Mode != "ready" || ready.Journey.Issue != "" {
		t.Fatalf("Inception handoff: %+v %v", ready, err)
	}
	if _, err := Decide(t.Context(), root, Decision{"authorize", "authorize", ready.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if err := store.AdmitTurn(t.Context(), true, nil, "Implement"); err != nil {
		t.Fatal(err)
	}
	if err := store.MarkConstructionStarted(); err != nil {
		t.Fatal(err)
	}
	return root, store, ready
}

func constructionState(stage, status string) string {
	return "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u1-orders\n" +
		"- **Current Stage**: " + stage + "\n- **Status**: " + status + "\n"
}

// Hypothesis from the plan: a Construction turn that changes the state file and
// then ends without end_turn (cancelled or failed) leaves the project diverging
// from the confirmed checkpoint, with no action that leads out of it.
func TestCancelledConstructionTurnDivergesWithoutExitCharacterization(t *testing.T) {
	root, store, ready := managedConstruction(t)
	put(t, root, statePath, constructionState("Functional Design", "In progress"))
	// The coordinator confirms progress only after end_turn. A cancelled turn skips it.
	progress, err := Status(root)
	if err != nil {
		t.Fatal(err)
	}
	if progress.Journey.Issue == "" || progress.Journey.Action != "reconcile" || progress.Boundary != nil {
		t.Fatalf("expected divergence after the cancelled turn: %+v", progress)
	}
	if progress.Phase != "inception" {
		t.Fatalf("divergence should present the confirmed checkpoint: %+v", progress.State)
	}
	if err := store.AdmitTurn(t.Context(), true, nil, "Continue"); err == nil || !strings.Contains(err.Error(), "diverge") {
		t.Fatalf("a new Construction turn was admitted while diverging: %v", err)
	}
	resume := &Intent{ID: "resume", Gate: "construction", Revision: ready.Boundary.Revision, Operation: resumeConstructionOperation}
	if err := store.AdmitTurn(t.Context(), true, resume, "Resume"); err == nil {
		t.Fatal("resume was admitted while diverging")
	}
	for _, action := range []string{"exit", "authorize", "reopen"} {
		if _, err := Decide(t.Context(), root, Decision{"after-cancel-" + action, action, ready.Boundary.Revision}); err == nil {
			t.Fatalf("%s left the divergence", action)
		}
	}
	// Only an external edit that restores the confirmed bytes clears the issue today.
	projectFiles(t, root, "- [x] Units Generation")
	if restored, err := Status(root); err != nil || restored.Journey.Issue != "" {
		t.Fatalf("restoring the confirmed state did not clear the divergence: %+v %v", restored.Journey, err)
	}
}

// Any stop inside Construction keeps the authorization. Before the stop
// catalog, every gate other than construction-plan dropped it.
func TestConstructionStopKeepsAuthorization(t *testing.T) {
	authorized := &Boundary{Mode: "authorized", Revision: "inputs"}
	for _, test := range []struct {
		phase, gate string
		kept        bool
	}{
		{"construction", "", true},
		{"construction", workflow.ConstructionPlanGate, true},
		{"construction", "functional-design", true},
		{"construction", "questions", true},
		{"operations", "build-and-test", true},
		{"inception", "plan", false},
	} {
		t.Run(test.phase+"/"+test.gate, func(t *testing.T) {
			state := workflow.State{Vision: true, Environment: true, Phase: test.phase, Stage: "Functional Design",
				Status: "Awaiting approval", Gate: test.gate, GateRevision: "gate-revision"}
			if boundaryEligible(state) != test.kept {
				t.Fatalf("eligibility for %q: %t", test.gate, !test.kept)
			}
			var current *Boundary
			if boundaryEligible(state) {
				current = authorized
			}
			boundary := projectBoundary(state, current, nil, "authorized", authorized.Revision, true)
			if (boundary != nil && boundary.Mode == "construction") != test.kept {
				t.Fatalf("boundary for %q: %+v", test.gate, boundary)
			}
		})
	}
}

// Receipts already stored in projects keep their exact encoding.
func TestHistoricalTurnReceiptEncodingCharacterization(t *testing.T) {
	for _, recorded := range []string{
		`{"Intent":{"id":"r1","gate":"review","revision":"rev","operation":"approve"},"Text":"Aprovo"}`,
		`{"Intent":{"id":"r2","gate":"plan","revision":"rev","operation":"adjust"},"Text":"Ajuste"}`,
		`{"Intent":{"id":"r3","gate":"design","revision":"rev","operation":"approve"},"Text":"Aprovo"}`,
		`{"Intent":{"id":"r4","gate":"units","revision":"rev","operation":"approve"},"Text":"Aprovo"}`,
		`{"Intent":{"id":"r5","gate":"questions","revision":"rev","operation":"answer"},"Text":"Respostas"}`,
		`{"Intent":{"id":"r6","gate":"construction-plan","revision":"rev","operation":"approve"},"Text":"Aprovo","Document":"plan.md","Unit":"u1"}`,
	} {
		var receipt turnReceipt
		if err := json.Unmarshal([]byte(recorded), &receipt); err != nil {
			t.Fatal(err)
		}
		encoded, err := json.Marshal(receipt)
		if err != nil || string(encoded) != recorded {
			t.Fatalf("receipt encoding changed:\n%s\n%s (%v)", recorded, encoded, err)
		}
		if reserve, err := reserveTurnReceipt(receipt, recorded, &turnReceiptStatus{payload: recorded, state: "accepted"}, false); reserve || err == nil {
			t.Fatalf("accepted receipt was not recognized: %s", recorded)
		}
	}
}
