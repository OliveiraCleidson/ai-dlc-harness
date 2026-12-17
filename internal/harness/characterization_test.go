package harness

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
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

// A Construction turn that changed the state file and ended without end_turn
// leaves the project diverging. Before accept-progress, no action led out of it.
func TestCancelledConstructionTurnOffersAcceptProgress(t *testing.T) {
	root, store, ready := managedConstruction(t)
	put(t, root, statePath, constructionState("Functional Design", "In progress"))
	progress, err := Status(root)
	if err != nil {
		t.Fatal(err)
	}
	if progress.Journey.Issue == "" || progress.Journey.Action != "reconcile" || progress.Boundary != nil ||
		progress.Journey.ReconcileRevision == "" || progress.Journey.ObservedPhase != "construction" ||
		progress.Journey.ObservedStage != "Functional Design" {
		t.Fatalf("expected a reviewable divergence after the cancelled turn: %+v", progress.Journey)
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
	if _, err := Decide(t.Context(), root, Decision{"stale-accept", AcceptProgressAction, "shown-before"}); err == nil {
		t.Fatal("accepted a divergence the person did not see")
	}
	before, err := os.ReadFile(filepath.Join(root, statePath))
	if err != nil {
		t.Fatal(err)
	}
	accept := Decision{"accept", AcceptProgressAction, progress.Journey.ReconcileRevision}
	accepted, err := Decide(t.Context(), root, accept)
	if err != nil || accepted.Journey.Issue != "" || accepted.Phase != "construction" || accepted.Boundary == nil ||
		accepted.Boundary.Mode != "construction" {
		t.Fatalf("accepting the divergence: %+v %v", accepted, err)
	}
	if _, err := Decide(t.Context(), root, accept); err != nil {
		t.Fatalf("replaying the acceptance: %v", err)
	}
	after, err := os.ReadFile(filepath.Join(root, statePath))
	if err != nil || !bytes.Equal(before, after) {
		t.Fatalf("accepting changed the state file: %v", err)
	}
	var person string
	if err := store.db.QueryRow(`SELECT a.requested_by FROM journey_decision_audit a JOIN decisions d ON d.id=a.decision_id
WHERE d.kind='accept-progress' AND a.confirmed_at IS NOT NULL`).Scan(&person); err != nil || person != "person" {
		t.Fatalf("acceptance missing from the Harness audit: %q %v", person, err)
	}
	if err := store.AdmitTurn(t.Context(), true, resume, "Resume"); err != nil {
		t.Fatalf("Construction did not resume after accepting: %v", err)
	}
}

func TestAcceptProgressRefusals(t *testing.T) {
	t.Run("phase regression", func(t *testing.T) {
		root, store, _ := managedConstruction(t)
		put(t, root, statePath, constructionState("Functional Design", "In progress"))
		if err := store.ConfirmConstructionProgress(nil); err != nil {
			t.Fatal(err)
		}
		put(t, root, statePath, journeyState("Workflow Planning", "Awaiting approval"))
		expectAcceptRefused(t, root, "fase anterior")
	})
	t.Run("Construction without authorization", func(t *testing.T) {
		root, store := startJourney(t)
		projectFiles(t, root, "- [x] Units Generation")
		state, err := workflow.InspectState(root)
		if err != nil {
			t.Fatal(err)
		}
		checkpoint, _ := json.Marshal(journeyCheckpoint{}.withState(state))
		if _, err := store.db.Exec("UPDATE journey SET step=?,checkpoint=?", journeyInception, string(checkpoint)); err != nil {
			t.Fatal(err)
		}
		put(t, root, statePath, constructionState("Functional Design", "In progress"))
		expectAcceptRefused(t, root, "sem autorização")
	})
	t.Run("unreadable progress", func(t *testing.T) {
		root, _, _ := managedConstruction(t)
		put(t, root, statePath, "# Not the state tracking file\n")
		expectAcceptRefused(t, root, "não pode ser lido")
	})
	t.Run("pending publication", func(t *testing.T) {
		root, store, _ := managedConstruction(t)
		put(t, root, statePath, constructionState("Functional Design", "In progress"))
		shown, err := Status(root)
		if err != nil || shown.Journey.ReconcileRevision == "" {
			t.Fatalf("divergence: %+v %v", shown.Journey, err)
		}
		pending, _ := json.Marshal(journeyPublication{Step: journeyInception, Files: map[string]journeyFile{
			workflow.VisionPath: {Before: "changed-elsewhere", After: []byte("# Other")}}})
		if _, err := store.db.Exec("UPDATE journey SET pending=?", pending); err != nil {
			t.Fatal(err)
		}
		if _, err := Decide(t.Context(), root, Decision{"accept", AcceptProgressAction, shown.Journey.ReconcileRevision}); err == nil {
			t.Fatal("accepted while a publication is pending")
		}
	})
}

func expectAcceptRefused(t *testing.T, root, reason string) {
	t.Helper()
	progress, err := Status(root)
	if err != nil || progress.Journey.ReconcileRevision == "" {
		t.Fatalf("divergence: %+v %v", progress.Journey, err)
	}
	_, err = Decide(t.Context(), root, Decision{"accept", AcceptProgressAction, progress.Journey.ReconcileRevision})
	if err == nil || !strings.Contains(err.Error(), reason) {
		t.Fatalf("expected refusal %q, got %v", reason, err)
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

func marshalCheckpoint(checkpoint journeyCheckpoint) (string, error) {
	data, err := json.Marshal(checkpoint)
	return string(data), err
}
