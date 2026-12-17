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
