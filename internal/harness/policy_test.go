package harness

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"aidlc/internal/workflow"
)

func TestTurnPolicy(t *testing.T) {
	plan := workflow.State{Gate: workflow.ConstructionPlanGate, GateRevision: "plan-v2", GateDocument: "plan.md", GateUnit: "unit-2"}
	authorized := &Boundary{Mode: "authorized", Revision: "inputs-v1"}
	approve := &Intent{ID: "approval", Gate: plan.Gate, Revision: plan.GateRevision, Operation: "approve"}
	for _, test := range []struct {
		name         string
		state        workflow.State
		boundary     *Boundary
		construction bool
		intent       *Intent
		wantReceipt  bool
		wantError    string
	}{
		{name: "ordinary turn"},
		{name: "Inception finished", boundary: &Boundary{Mode: "ready"}, wantError: "autorize Construction"},
		{name: "workflow closed", boundary: &Boundary{Mode: "closed"}, wantError: "foi encerrado"},
		{name: "authorization lost", construction: true, wantError: "perdeu a validade"},
		{name: "wrong session", boundary: authorized, wantError: "sessão de Construction"},
		{name: "approval required", state: plan, boundary: authorized, construction: true, wantError: "revisão atual"},
		{name: "stale approval", state: plan, boundary: authorized, construction: true,
			intent: &Intent{ID: "old", Gate: plan.Gate, Revision: "plan-v1", Operation: "approve"}, wantError: "revisão atual"},
		{name: "approval captures document and unit", state: plan, boundary: authorized, construction: true, intent: approve, wantReceipt: true},
		{name: "new stop receipt records document, stage, and unit",
			state: workflow.State{Phase: "inception", Stage: "User Stories - Part 2", Gate: workflow.StoriesGate, GateRevision: "stories-v1",
				GateDocument: workflow.StoriesPath},
			intent: &Intent{ID: "stories", Gate: workflow.StoriesGate, Revision: "stories-v1", Operation: "approve"}, wantReceipt: true},
		{name: "prepare Construction questions in the Construction session", boundary: authorized, construction: true,
			state:  workflow.State{Phase: "construction", Gate: "questions", QuestionRecoveryRevision: "missing"},
			intent: &Intent{ID: "prepare", Gate: "questions", Revision: "missing", Operation: PrepareQuestionsOperation}},
		{name: "prepare Inception questions only in planning", construction: true, boundary: authorized,
			state:  workflow.State{Phase: "inception", Gate: "questions", QuestionRecoveryRevision: "missing"},
			intent: &Intent{ID: "prepare", Gate: "questions", Revision: "missing", Operation: PrepareQuestionsOperation}, wantError: "etapa de perguntas mudou"},
		{name: "resume current Construction", boundary: authorized, construction: true,
			intent: &Intent{ID: "resume", Gate: "construction", Revision: authorized.Revision, Operation: resumeConstructionOperation}},
	} {
		t.Run(test.name, func(t *testing.T) {
			receipt, err := planTurn(test.state, test.boundary, test.construction, test.intent, "Continue")
			if test.wantError != "" {
				if err == nil || !strings.Contains(err.Error(), test.wantError) || receipt != nil {
					t.Fatalf("expected %q, got %+v, %v", test.wantError, receipt, err)
				}
				return
			}
			if err != nil || (receipt != nil) != test.wantReceipt {
				t.Fatalf("unexpected admission: %+v, %v", receipt, err)
			}
			if receipt != nil && receipt.Intent.Gate == workflow.StoriesGate {
				payload, err := json.Marshal(receipt)
				const recorded = `{"Intent":{"id":"stories","gate":"stories","revision":"stories-v1","operation":"approve"},"Text":"Continue",` +
					`"Document":"aidlc-docs/inception/user-stories/stories.md","Stage":"User Stories - Part 2"}`
				if err != nil || string(payload) != recorded {
					t.Fatalf("new stop receipt: %s, %v", payload, err)
				}
				return
			}
			if receipt != nil && (receipt.Document != plan.GateDocument || receipt.Unit != plan.GateUnit || receipt.Text != "Continue") {
				t.Fatalf("unexpected receipt: %+v", receipt)
			}
			if receipt != nil {
				payload, err := json.Marshal(receipt)
				const recorded = `{"Intent":{"id":"approval","gate":"construction-plan","revision":"plan-v2","operation":"approve"},"Text":"Continue","Document":"plan.md","Unit":"unit-2"}`
				if err != nil || string(payload) != recorded {
					t.Fatalf("incompatible receipt encoding: %s, %v", payload, err)
				}
			}
		})
	}
}

func TestTurnReceiptPolicy(t *testing.T) {
	for _, test := range []struct {
		name        string
		gate        string
		existing    *turnReceiptStatus
		hasApproval bool
		wantReserve bool
		wantError   bool
	}{
		{name: "new approval", wantReserve: true},
		{name: "replay pending Inception", gate: "plan", existing: &turnReceiptStatus{payload: "same", state: "pending"}},
		{name: "Construction approval needs explicit review", gate: workflow.ConstructionPlanGate,
			existing: &turnReceiptStatus{payload: "same", state: "pending"}, wantError: true},
		{name: "confirmed", existing: &turnReceiptStatus{payload: "same", state: "accepted"}, wantError: true},
		{name: "changed payload", existing: &turnReceiptStatus{payload: "different"}, wantError: true},
		{name: "competing approval", hasApproval: true, wantError: true},
	} {
		t.Run(test.name, func(t *testing.T) {
			receipt := turnReceipt{Intent: &Intent{ID: "approval", Gate: test.gate, Operation: "approve"}}
			reserve, err := reserveTurnReceipt(receipt, "same", test.existing, test.hasApproval)
			if reserve != test.wantReserve || (err != nil) != test.wantError {
				t.Fatalf("unexpected reservation: %v, %v", reserve, err)
			}
		})
	}
}

func TestLifecyclePolicy(t *testing.T) {
	for _, test := range []struct {
		name, mode, action, revision string
		previous                     *string
		want                         lifecycleChange
		wantError                    bool
	}{
		{name: "exit ready", mode: "ready", action: "exit", revision: "current", want: lifecycleExit},
		{name: "exit Construction", mode: "construction", action: "exit", revision: "current", want: lifecycleExit},
		{name: "authorize", mode: "ready", action: "authorize", revision: "current", want: lifecycleAuthorize},
		{name: "reopen", mode: "closed", action: "reopen", revision: "current", want: lifecycleReopen},
		{name: "wrong mode", mode: "closed", action: "authorize", revision: "current", wantError: true},
		{name: "stale", mode: "ready", action: "authorize", revision: "old", wantError: true},
		{name: "same receipt after the boundary changed", mode: "closed", action: "exit", revision: "old", previous: new("same")},
		{name: "receipt reused for a new decision", mode: "ready", action: "authorize", revision: "current", previous: new("other"), wantError: true},
	} {
		t.Run(test.name, func(t *testing.T) {
			change, err := planLifecycleDecision(&Boundary{Mode: test.mode, Revision: "current"},
				Decision{ID: "request", Action: test.action, Revision: test.revision}, "same", test.previous)
			if change != test.want || (err != nil) != test.wantError {
				t.Fatalf("unexpected decision: %q, %v", change, err)
			}
		})
	}
	boundary := Boundary{Revision: "current", Files: []workflow.Artifact{{Path: "aidlc-docs/inception/revisão 1.md", Title: "Revisão"}}}
	report := string(renderHandoff(boundary, workflow.State{Phase: "inception"}, time.Unix(0, 0)))
	if !strings.Contains(report, "1970-01-01T00:00:00Z") || !strings.Contains(report, "[Revisão](inception/revis%C3%A3o%201.md)") {
		t.Fatalf("unexpected handoff: %s", report)
	}
}

func TestConcurrentConstructionAuthorizationPreservesOneReceipt(t *testing.T) {
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	state, err := workflow.ProjectState(root)
	if err != nil {
		t.Fatal(err)
	}
	progress, err := store.progress(state)
	if err != nil || progress.Boundary == nil || progress.Boundary.Mode != "ready" {
		t.Fatalf("expected open boundary: %+v, %v", progress.Boundary, err)
	}
	request := Decision{Action: "authorize", Revision: progress.Boundary.Revision}
	results := make(chan error, 2)
	start := make(chan struct{})
	for _, id := range []string{"first", "second"} {
		go func() {
			<-start
			decision := request
			decision.ID = id
			_, err := Decide(t.Context(), root, decision)
			results <- err
		}()
	}
	close(start)
	if first, second := <-results, <-results; (first == nil) == (second == nil) {
		t.Fatalf("expected exactly one authorization: %v, %v", first, second)
	}
	var payload string
	if err := store.db.QueryRow("SELECT payload FROM decisions WHERE kind='authorize' AND state='accepted'").Scan(&payload); err != nil {
		t.Fatal(err)
	}
	var accepted Decision
	if err := json.Unmarshal([]byte(payload), &accepted); err != nil {
		t.Fatal(err)
	}
	if progress, err := Decide(t.Context(), root, accepted); err != nil || progress.Boundary == nil || progress.Boundary.Mode != "authorized" {
		t.Fatalf("accepted receipt did not replay: %+v, %v", progress.Boundary, err)
	}
	var count int
	if err := store.db.QueryRow("SELECT count(*) FROM decisions WHERE kind='authorize'").Scan(&count); err != nil || count != 1 {
		t.Fatalf("expected one persisted receipt, got %d: %v", count, err)
	}
}
