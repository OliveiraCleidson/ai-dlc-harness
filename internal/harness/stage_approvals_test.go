package harness

import (
	"encoding/json"
	"strings"
	"testing"

	"aidlc/internal/workflow"
)

func TestStatusRecordsApprovalsFromAcceptedReceipts(t *testing.T) {
	root := t.TempDir()
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Stage Progress\n### INCEPTION PHASE\n"+
		"- [x] Requirements Analysis\n- [x] Workflow Planning\n- [x] Units Generation\n"+
		"### CONSTRUCTION PHASE\n- [x] Functional Design - u2-billing\n"+
		"\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u2-billing\n"+
		"- **Current Stage**: NFR Requirements\n- **Status**: In progress\n")
	receipts := []struct{ id, kind, state string }{
		{"legacy", "approve-review", "accepted"},
		{"pending", "approve-plan", "pending"},
		{"other-unit", "approve-functional-design", "accepted"},
	}
	for _, receipt := range receipts {
		payload, _ := json.Marshal(turnReceipt{Intent: &Intent{ID: receipt.id}, Text: "texto sigiloso enviado ao agente",
			Unit: "u1-orders", Stage: "Functional Design"})
		if receipt.kind == "approve-review" {
			payload = []byte(`{"Intent":{"ID":"legacy"},"Text":"texto sigiloso enviado ao agente"}`)
		}
		if _, err := store.db.Exec("INSERT INTO decisions VALUES (?,?,?,?,?)", receipt.id, receipt.kind, "rev", string(payload), receipt.state); err != nil {
			t.Fatal(err)
		}
	}
	state, err := workflow.InspectState(root)
	if err != nil {
		t.Fatal(err)
	}
	progress, err := store.progress(state)
	if err != nil {
		t.Fatal(err)
	}
	approvals := map[string]string{}
	for _, stage := range progress.Stages {
		approvals[stage.ID] = stage.Approval
	}
	for id, want := range map[string]string{
		"requirements-analysis": "recorded", "workflow-planning": "missing",
		"units-generation": "missing", "functional-design": "missing",
	} {
		if approvals[id] != want {
			t.Errorf("%s approval = %q, want %q", id, approvals[id], want)
		}
	}
	encoded, err := json.Marshal(progress)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(encoded), "sigiloso") {
		t.Fatal("project status exposed the text sent to the agent")
	}
}
