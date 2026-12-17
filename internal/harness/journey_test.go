package harness

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"aidlc/internal/workflow"
)

const initialQuestions = "# Perguntas\n\n## Question 1\nQual é o público?\n\nA) Interno\nX) Outro\n\n[Answer]:\n"

func startJourney(t *testing.T) (string, *Store) {
	t.Helper()
	root := t.TempDir()
	if err := workflow.Prepare(root); err != nil {
		t.Fatal(err)
	}
	legacy, err := Status(root)
	if err != nil || legacy.Journey != nil {
		t.Fatalf("legacy: %+v %v", legacy.Journey, err)
	}
	start, err := Decide(t.Context(), root, Decision{"journey:preparation", "start-preparation", "initial"})
	if err != nil || start.Journey == nil || start.Journey.Step != journeyPreparation || start.Journey.PreparationRevision != "" {
		t.Fatalf("preparation: %+v %v", start.Journey, err)
	}
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(store.Close)
	return root, store
}

func TestJourneyFromIncrementalPreparationThroughOperations(t *testing.T) {
	root, store := startJourney(t)
	workspace, err := store.OpenPlanningArtifacts()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(workspace.Close)
	refresh := func() {
		t.Helper()
		if err := workspace.Refresh(); err != nil {
			t.Fatal(err)
		}
	}
	status := func() Progress {
		t.Helper()
		got, err := Status(root)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	refresh()
	put(t, workspace.Path, workflow.VisionPath, "# Visão em elaboração")
	if err := workspace.PublishTurn(true, nil); err != nil {
		t.Fatal(err)
	}
	if p := status(); p.Journey.Step != journeyPreparation || !p.Vision || p.Environment || p.Journey.PreparationRevision != "" {
		t.Fatalf("partial preparation: %+v", p)
	}
	refresh()
	if got, err := os.ReadFile(filepath.Join(workspace.Path, workflow.VisionPath)); err != nil || !strings.Contains(string(got), "elaboração") {
		t.Fatalf("preparation lost: %s %v", got, err)
	}
	put(t, workspace.Path, workflow.EnvironmentPath, "# Ambiente em elaboração")
	if err := workspace.PublishTurn(true, nil); err != nil {
		t.Fatal(err)
	}
	revision := status().Journey.PreparationRevision
	put(t, root, workflow.VisionPath, "# Visão revisada no projeto")
	if _, err := Decide(t.Context(), root, Decision{"stale", "confirm-preparation", revision}); err == nil {
		t.Fatal("accepted an obsolete preparation")
	}
	confirm := Decision{"current", "confirm-preparation", status().Journey.PreparationRevision}
	started, err := Decide(t.Context(), root, confirm)
	if err != nil || started.Journey.Step != journeyFirstQuestions || started.GateRevision != "" || started.QuestionRecoveryRevision == "" {
		t.Fatalf("start questions: %+v %v", started, err)
	}
	if _, err := Decide(t.Context(), root, confirm); err != nil {
		t.Fatalf("confirmation replay: %v", err)
	}
	if err := store.AdmitTurn(t.Context(), false, nil, "Siga para Construction"); err == nil {
		t.Fatal("untyped turn could skip questions")
	}
	recovery := &Intent{"first", "questions", started.QuestionRecoveryRevision, PrepareQuestionsOperation}
	for _, malformed := range []string{"", "# Perguntas sem perguntas"} {
		refresh()
		if malformed != "" {
			put(t, workspace.Path, workflow.QuestionsPath, malformed)
		}
		if err := workspace.PublishTurn(false, recovery); err == nil || status().QuestionRecoveryRevision != started.QuestionRecoveryRevision {
			t.Fatalf("missing or invalid output escaped the pending stage: %v", err)
		}
	}
	if err := store.AdmitTurn(t.Context(), false, recovery, "Prepare the questions"); err != nil {
		t.Fatal(err)
	}
	refresh()
	put(t, workspace.Path, workflow.QuestionsPath, initialQuestions)
	if err := workspace.PublishTurn(false, recovery); err != nil {
		t.Fatal(err)
	}
	batch, err := workflow.ProjectQuestions(root)
	if err != nil || status().GateRevision != batch.Revision || len(batch.Questions) != 1 {
		t.Fatalf("batch not projected: %+v %v", batch, err)
	}
	submission := workflow.QuestionSubmission{Document: batch.Document, Revision: batch.Revision,
		Answers: []workflow.QuestionAnswer{{ID: "1", Option: "X", Detail: "Equipe própria"}}}
	saved, err := SaveAnswers(t.Context(), root, submission)
	if err != nil {
		t.Fatal(err)
	}
	replayed, err := SaveAnswers(t.Context(), root, submission)
	if err != nil || replayed.Revision != saved.Revision || status().GateRevision != saved.Revision ||
		status().Journey.AnswerDelivery != "written" {
		t.Fatalf("receipt did not replay: %+v %v", replayed, err)
	}
	reused := submission
	reused.Answers = []workflow.QuestionAnswer{{ID: "1", Option: "A"}}
	if _, err := SaveAnswers(t.Context(), root, reused); err == nil {
		t.Fatal("different answers replaced a saved submission")
	}
	answer := &Intent{"answers", "questions", saved.Revision, "answer"}
	if err := store.AdmitTurn(t.Context(), false, answer, "Read saved answers"); err != nil {
		t.Fatal(err)
	}
	if err := store.AdmitTurn(t.Context(), false, answer, "Read saved answers"); err == nil {
		t.Fatal("uncertain delivery was dispatched twice")
	}
	duplicate := &Intent{"another-window", "questions", saved.Revision, "answer"}
	if store.AdmitTurn(t.Context(), false, duplicate, "Read saved answers") == nil {
		t.Fatal("a second receipt ID dispatched the same saved revision")
	}
	if p := status(); p.Journey.AnswerDelivery != "uncertain" || p.Journey.Action != "continue-with-answers" {
		t.Fatalf("uncertain delivery not recoverable: %+v", p.Journey)
	}
	resume := &Intent{"resume", "questions", saved.Revision, resumeAnswersOperation}
	if err := store.AdmitTurn(t.Context(), false, resume, "Resume the stage using the existing file"); err != nil {
		t.Fatal(err)
	}
	refresh()
	put(t, workspace.Path, workflow.RequirementsPath, "# Requisitos para revisão")
	put(t, workspace.Path, statePath, journeyState("Requirements Analysis - Formal Review", "Review required"))
	if err := workspace.PublishTurn(false, nil); err == nil {
		t.Fatal("requirements review admitted without a delivery intent")
	}
	if err := workspace.PublishTurn(false, resume); err != nil {
		t.Fatal(err)
	}
	p := status()
	if p.Journey.Step != journeyInception || p.Gate != "review" || p.GateRevision == "" {
		t.Fatalf("review not restored: %+v", p)
	}
	put(t, root, statePath, journeyState("Workflow Planning", "Ready to proceed"))
	if p := status(); p.Journey.Issue == "" || p.Gate != "" || p.Stage != "Requirements Analysis - Formal Review" {
		t.Fatalf("external edit moved the operational checkpoint: %+v", p)
	}
	put(t, root, statePath, journeyState("Requirements Analysis - Formal Review", "Review required"))
	refresh()
	checkpoint := status()
	requirements := &Intent{"approve-requirements", "review", checkpoint.GateRevision, "approve"}
	if err := store.AdmitTurn(t.Context(), false, requirements, "Approve current requirements"); err != nil {
		t.Fatal(err)
	}
	put(t, workspace.Path, planPath, "# Plano para revisão")
	put(t, workspace.Path, statePath, journeyState("Workflow Planning", "Awaiting user approval"))
	if err := workspace.PublishTurn(false, requirements); err != nil {
		t.Fatal(err)
	}
	review := status()
	if review.Gate != "plan" || review.GateRevision == "" {
		t.Fatalf("workflow plan not restored: %+v", review)
	}
	refresh()
	completed := journeyState("Inception", "Ready for handoff") +
		"\n### Inception Phase\n- [x] Requirements Analysis\n- [x] Workflow Planning\n- [x] Units Generation (skipped)\n"
	put(t, workspace.Path, statePath, completed)
	if err := workspace.PublishTurn(false, nil); err == nil {
		t.Fatal("handoff bypassed the plan approval")
	}
	plan := &Intent{"approve-plan", "plan", review.GateRevision, "approve"}
	if err := store.AdmitTurn(t.Context(), false, plan, "Approve current plan"); err != nil {
		t.Fatal(err)
	}
	if err := workspace.PublishTurn(false, plan); err != nil {
		t.Fatal(err)
	}
	ready := status()
	if ready.Boundary == nil || ready.Boundary.Mode != "ready" || ready.Journey.Action != "authorize-or-exit" {
		t.Fatalf("Inception decision lost after reopen: %+v", ready)
	}
	if err := store.AdmitTurn(t.Context(), true, nil, "Implement"); err == nil {
		t.Fatal("Construction started before authorization")
	}
	if _, err := Decide(t.Context(), root, Decision{"exit", "exit", ready.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if closed := status(); closed.Journey.Action != "reopen" || closed.Boundary.Mode != "closed" {
		t.Fatalf("exit not restored: %+v", closed)
	}
	if _, err := Decide(t.Context(), root, Decision{"reopen", "reopen", ready.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if _, err := Decide(t.Context(), root, Decision{"stale-authorization", "authorize", "stale"}); err == nil {
		t.Fatal("Construction accepted a stale revision")
	}
	if _, err := Decide(t.Context(), root, Decision{"authorize", "authorize", ready.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if err := store.AdmitTurn(t.Context(), true, nil, "Implement approved plan"); err != nil {
		t.Fatal(err)
	}
	if err := store.MarkConstructionStarted(); err != nil {
		t.Fatal(err)
	}
	construction := strings.Replace(journeyState("Build and Test", "Ready to proceed"), "INCEPTION", "CONSTRUCTION", 1)
	put(t, root, statePath, construction)
	if err := store.ConfirmConstructionProgress(nil); err != nil {
		t.Fatal(err)
	}
	if p := status(); p.Phase != "construction" || p.Journey.Issue != "" || p.Boundary.Mode != "construction" {
		t.Fatalf("construction progress not restored: %+v", p)
	}
	operations := strings.Replace(journeyState("Operations", "Complete"), "INCEPTION", "OPERATIONS", 1) +
		"\n### Construction Phase\n- [x] Build and Test\n\n### Operations Phase\n- [x] Verify delivery\n"
	put(t, root, statePath, operations)
	if err := store.ConfirmConstructionProgress(nil); err != nil {
		t.Fatal(err)
	}
	if p := status(); p.Phase != "operations" || p.Journey.Action != "exit" {
		t.Fatalf("operations progress not restored: %+v", p)
	}
	var approvals int
	if err := store.db.QueryRow(`SELECT count(*) FROM journey_decision_audit a
JOIN decisions d ON d.id=a.decision_id WHERE a.requested_by='person' AND a.confirmed_at IS NOT NULL
AND d.kind IN ('confirm-preparation','approve-review','approve-plan','authorize','exit')`).Scan(&approvals); err != nil || approvals != 5 {
		t.Fatalf("human decisions missing from the local audit: %d %v", approvals, err)
	}
}

func TestJourneyPublicationRecoversBeforeAndAfterFileWrites(t *testing.T) {
	for _, written := range []bool{false, true} {
		name := "before"
		if written {
			name = "after"
		}
		t.Run(name, func(t *testing.T) {
			root, store := startJourney(t)
			data := []byte("# Visão recuperável")
			pending, err := json.Marshal(journeyPublication{
				Step: journeyPreparation, Checkpoint: journeyCheckpoint{Phase: "preparation"},
				Files: map[string]journeyFile{
					workflow.VisionPath: {After: data}, workflow.EnvironmentPath: {After: []byte("# Ambiente recuperável")},
				},
			})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := store.db.Exec("UPDATE journey SET pending=?", pending); err != nil {
				t.Fatal(err)
			}
			if written {
				put(t, root, workflow.VisionPath, string(data))
			}
			store.Close()
			restored, err := Status(root)
			if err != nil || !restored.Vision || !restored.Environment || restored.Journey.Issue != "" {
				t.Fatalf("publication after reopening: %+v %v", restored, err)
			}
		})
	}
}

func journeyState(stage, status string) string {
	return "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: " +
		stage + "\n- **Status**: " + status + "\n"
}
