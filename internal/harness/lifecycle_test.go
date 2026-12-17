package harness

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"aidlc/internal/workflow"
)

func put(t *testing.T, root, name, text string) {
	t.Helper()
	path := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func projectFiles(t *testing.T, root string, units string) {
	t.Helper()
	put(t, root, "vision.md", "# Visão aprovada\n")
	put(t, root, "tech-env.md", "# Ambiente\n")
	put(t, root, planPath, "# Plano aprovado\n")
	put(t, root, "aidlc-docs/inception/application-design/unit-of-work.md", "# Unidades\n")
	put(t, root, "code/arquivo.go", "package existente\n")
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Units Generation\n- **Status**: Ready for handoff\n\n### 🔵 INCEPTION PHASE\n- [x] Workflow Planning\n- [x] Application Design (Skipped)\n"+units+"\n")
}

func TestExitAndExplicitConstructionAuthorization(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	projectFiles(t, root, "- [ ] Units Generation")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	mode, err := store.Mode()
	if err != nil || mode != "planning" {
		t.Fatalf("incomplete inception: %s %v", mode, err)
	}
	projectFiles(t, root, "- [x] Units Generation")
	mode, err = store.Mode()
	if err != nil || mode != "ready" {
		t.Fatalf("eligible inception: %s %v", mode, err)
	}
	if err = store.AdmitTurn(ctx, false, nil, "Implemente"); err == nil {
		t.Fatal("accepted a regular turn at the exit boundary")
	}
	if err = store.AdmitTurn(ctx, true, nil, "Implemente"); err == nil {
		t.Fatal("accepted construction before authorization")
	}
	state, err := collectArtifacts(root)
	if err != nil {
		t.Fatal(err)
	}
	revision, err := fileRevision(state)
	if err != nil {
		t.Fatal(err)
	}
	exit := Decision{ID: "exit", Action: "exit", Revision: revision}
	if err = store.decide(ctx, exit); err != nil {
		t.Fatal(err)
	}
	store.Close()
	store, err = Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	if err = store.decide(ctx, exit); err != nil {
		t.Fatal("idempotent replay:", err)
	}
	if mode, err = store.Mode(); err != nil || mode != "closed" {
		t.Fatalf("exit did not persist: %s %v", mode, err)
	}
	handoff, err := os.ReadFile(filepath.Join(root, HandoffPath))
	if err != nil || !strings.Contains(string(handoff), "unit-of-work.md") {
		t.Fatalf("missing handoff %q: %v", handoff, err)
	}
	code, err := os.ReadFile(filepath.Join(root, "code/arquivo.go"))
	if err != nil || string(code) != "package existente\n" {
		t.Fatalf("project code changed %q: %v", code, err)
	}
	if err = store.decide(ctx, Decision{ID: "reopen", Action: "reopen", Revision: revision}); err != nil {
		t.Fatal(err)
	}
	if err = store.decide(ctx, Decision{ID: "start", Action: "authorize", Revision: revision}); err != nil {
		t.Fatal(err)
	}
	if err = store.AdmitTurn(ctx, true, nil, "Implemente"); err != nil {
		t.Fatal(err)
	}
	if err = store.AdmitTurn(ctx, false, nil, "Implemente"); err == nil {
		t.Fatal("planning session consumed construction authorization")
	}
	put(t, root, planPath, "# Plano mudou\n")
	if err = store.AdmitTurn(ctx, true, nil, "Implemente"); err == nil {
		t.Fatal("stale authorization was reused")
	}
}

func TestImportedConstructionPlanRequiresReviewOfCurrentRevision(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n"+
		"- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: U3 Orders (3 of 6)\n"+
		"- **Current Stage**: Code Generation (Parte 1 — plano)\n"+
		"- **Status**: Plano da U3 aguardando aprovação\n")
	const current = "aidlc-docs/construction/plans/u3-orders-code-generation-plan.md"
	put(t, root, current, "# Current plan\n")
	put(t, root, "aidlc-docs/construction/plans/u30-other-code-generation-plan.md", "# Unrelated plan\n")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	state, err := workflow.ProjectState(root)
	if err != nil || state.Gate != workflow.ConstructionPlanGate || state.GateDocument != current || state.GateRevision == "" {
		t.Fatalf("pending review: %+v %v", state, err)
	}
	progress, err := store.progress(state)
	if err != nil || progress.Boundary == nil || progress.Boundary.Mode != "ready" {
		t.Fatalf("unexpected mode before authorization: %+v %v", progress.Boundary, err)
	}
	approval := &Intent{ID: "human-review", Gate: state.Gate, Revision: state.GateRevision, Operation: "approve"}
	if err := store.AdmitTurn(ctx, true, approval, "Approved"); err == nil {
		t.Fatal("accepted approval before opening an authorized session")
	}
	if err := store.decide(ctx, Decision{ID: "review-session", Action: "authorize", Revision: progress.Boundary.Revision}); err != nil {
		t.Fatal(err)
	}
	if err := store.AdmitTurn(ctx, true, nil, "Start implementing"); err == nil {
		t.Fatal("the session authorization silently approved the Construction plan")
	}
	adjust := &Intent{ID: "adjust-plan", Gate: state.Gate, Revision: state.GateRevision, Operation: "adjust"}
	if err := store.AdmitTurn(ctx, true, adjust, "Change the plan"); err == nil {
		t.Fatal("accepted a plan adjustment in the writable Construction session")
	}
	put(t, root, current, "# Revised plan\n")
	if err := store.AdmitTurn(ctx, true, approval, "Approved"); err == nil {
		t.Fatal("accepted a stale review after the plan changed")
	}
	state, err = workflow.ProjectState(root)
	if err != nil || state.GateRevision == approval.Revision {
		t.Fatalf("changed plan was not recognized: %+v %v", state, err)
	}
	approval.Revision = state.GateRevision
	if err := store.AdmitTurn(ctx, true, approval, "Approved"); err != nil {
		t.Fatalf("current explicit approval rejected: %v", err)
	}
	if err := store.AdmitTurn(ctx, true, approval, "Approved"); err == nil {
		t.Fatal("dispatched the same Construction approval twice")
	}
	if err := store.ConfirmTurn(approval); err == nil {
		t.Fatal("confirmed approval while the stage still reports it as pending")
	}
	progress, err = store.progress(state)
	if err != nil || !progress.GateApprovalStarted {
		t.Fatalf("an uncertain dispatch must stay visible after reconnecting: %+v %v", progress, err)
	}
	put(t, root, current, "# Revised plan after reviewing audit\n")
	state, err = workflow.ProjectState(root)
	if err != nil {
		t.Fatal(err)
	}
	progress, err = store.progress(state)
	if err != nil || progress.GateApprovalStarted || progress.GateRevision == approval.Revision {
		t.Fatalf("a new plan revision inherited an earlier approval: %+v %v", progress, err)
	}
}

func TestUnresolvedConstructionReviewKeepsUserDirectedRecovery(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n"+
		"- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: Unit 2 - Payments\n"+
		"- **Current Stage**: Code Generation\n- **Status**: Awaiting approval\n")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	state, err := workflow.ProjectState(root)
	if err != nil || state.Gate != "" || state.GateIssue == "" || state.GateRevision != "" {
		t.Fatalf("ambiguous status must surface an issue without approving a document: %+v %v", state, err)
	}
	progress, err := store.progress(state)
	if err != nil || progress.Boundary == nil || progress.Boundary.Mode != "ready" {
		t.Fatalf("missing explicit session authorization: %+v %v", progress, err)
	}
	const clarification = "Identifique o artefato pendente e aguarde a revisão."
	if err := store.AdmitTurn(ctx, true, nil, clarification); err == nil {
		t.Fatal("opened a writable session before authorization")
	}
	authorization := Decision{ID: "read-status", Action: "authorize", Revision: progress.Boundary.Revision}
	if err := store.decide(ctx, authorization); err != nil {
		t.Fatal(err)
	}
	if err := store.AdmitTurn(ctx, true, nil, clarification); err != nil {
		t.Fatalf("the user cannot clarify the ambiguous review in their session: %v", err)
	}
	resume := &Intent{ID: "automatic-start", Gate: "construction", Revision: progress.Boundary.Revision, Operation: resumeConstructionOperation}
	if err := store.AdmitTurn(ctx, true, resume, "Resume"); err == nil {
		t.Fatal("automatically resumed while the current state still reports an unresolved review")
	}
	approval := &Intent{ID: "unknown", Gate: workflow.ConstructionPlanGate, Revision: "unidentified", Operation: "approve"}
	if err := store.AdmitTurn(ctx, true, approval, "Approve"); err == nil {
		t.Fatal("accepted approval for an unidentified revision")
	}
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n"+
		"- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Build and Test\n- **Status**: Ready to proceed\n")
	state, err = workflow.ProjectState(root)
	if err != nil {
		t.Fatal(err)
	}
	progress, err = store.progress(state)
	if err != nil || progress.Boundary == nil || progress.Boundary.Revision != resume.Revision {
		t.Fatalf("a status-only update changed the authorization revision: %+v %v", progress.Boundary, err)
	}
	if err := store.AdmitTurn(ctx, true, resume, "Resume"); err != nil {
		t.Fatalf("failed to resume the authorized phase with no pending review: %v", err)
	}
}

func TestAnswerWriteSharesProjectTurnLease(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n"+
		"- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Units Generation\n- **Status**: Awaiting answers\n")
	const original = "# Plan\n\n## Question 1\nWhat is the scope?\n\nA) Small\nB) Large\n\n[Answer]:\n"
	put(t, root, workflow.UnitsPlanPath, original)
	// A helper killed before v0.2 could leave this file behind.
	put(t, root, "aidlc-docs/inception/plans/.aidlc-question-write/answers", "old interrupted write")
	batch, err := workflow.ProjectQuestions(root)
	if err != nil {
		t.Fatal(err)
	}
	submission := workflow.QuestionSubmission{Document: batch.Document, Revision: batch.Revision,
		Answers: []workflow.QuestionAnswer{{ID: "1", Option: "B"}}}
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	release, err := store.Lease(ctx)
	if err != nil {
		t.Fatal(err)
	}
	_, blocked := SaveAnswers(ctx, root, submission)
	release()
	if blocked == nil || blocked.Error() != "há outro turno AI-DLC em andamento neste projeto" {
		t.Fatalf("expected the current turn lease to block the write, got %v", blocked)
	}
	data, err := os.ReadFile(filepath.Join(root, workflow.UnitsPlanPath))
	if err != nil || string(data) != original {
		t.Fatalf("modified the plan under an active lease: %v", err)
	}
	saved, err := SaveAnswers(ctx, root, submission)
	if err != nil || len(saved.Questions) != 1 || saved.Questions[0].Answer != "B" {
		t.Fatalf("the remaining file from an old process blocked a fresh submission: %+v %v", saved, err)
	}
}

func TestMissingQuestionDocumentAdmitsOnlyRecoveryForTheCurrentStage(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	const status = "# AI-DLC State Tracking\n\n## Current Status\n" +
		"- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: User Stories - Planning\n- **Status**: Waiting for user answers\n"
	const assessment = "aidlc-docs/inception/plans/user-stories-assessment.md"
	put(t, root, statePath, status)
	put(t, root, assessment, "# Assessment\n\nUser Stories is applicable.\n")
	state, err := workflow.ProjectState(root)
	if err != nil || state.Gate != "questions" || state.GateDocument != workflow.StoryPlanPath ||
		state.GateRevision != "" || state.QuestionRecoveryRevision == "" {
		t.Fatalf("the assessment cannot substitute for the missing question document: %+v %v", state, err)
	}
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	recovery := &Intent{ID: "request-story-questions", Gate: "questions", Revision: state.QuestionRecoveryRevision, Operation: PrepareQuestionsOperation}
	if err := store.AdmitTurn(ctx, false, nil, "Continue without answers"); err == nil {
		t.Fatal("the absent questions did not protect the current review")
	}
	answer := *recovery
	answer.Operation = "answer"
	if err := store.AdmitTurn(ctx, false, &answer, "I choose A"); err == nil {
		t.Fatal("a recovery revision was accepted as an answer revision")
	}
	answer.Revision = ""
	if err := store.AdmitTurn(ctx, false, &answer, "I choose A"); err == nil {
		t.Fatal("a missing revision was accepted as an answer revision")
	}
	if err := store.AdmitTurn(ctx, false, recovery, "Prepare the User Stories plan with questions"); err != nil {
		t.Fatalf("the user could not request the missing question document: %v", err)
	}
	if err := store.ConfirmTurn(recovery); err != nil {
		t.Fatal(err)
	}
	planning := t.TempDir()
	const draft = "# Story plan\n\n## Question 1\nWhich persona?\n\nA) Operator\nB) Maintainer\n\n[Answer]:\n"
	put(t, planning, workflow.StoryPlanPath, draft)
	working := &PlanningWorkspace{Path: planning, source: root}
	if err := working.Refresh(); err != nil {
		t.Fatal(err)
	}
	if err := store.PublishPreparedQuestions(planning, recovery.Revision); err == nil {
		t.Fatal("recovery accepted questions from a previous unpublished turn")
	}
	recovery.ID = "request-story-questions-again"
	if err := store.AdmitTurn(ctx, false, recovery, "Prepare the missing questions again"); err != nil {
		t.Fatalf("the user could not retry after an incomplete recovery: %v", err)
	}
	put(t, planning, workflow.StoryPlanPath, strings.Replace(draft, "[Answer]:", "[Answer]: A", 1))
	if err := store.PublishPreparedQuestions(planning, recovery.Revision); err == nil {
		t.Fatal("the agent filled in an answer on behalf of the user")
	}
	put(t, planning, workflow.StoryPlanPath, draft)
	put(t, planning, statePath, "# Unexpected state edit\n")
	put(t, planning, assessment, "# Unexpected assessment edit\n")
	put(t, planning, workflow.AuditPath, "# Unexpected approval\n")
	put(t, root, statePath, strings.Replace(status, "User Stories - Planning", "Units Generation", 1))
	if err := store.AdmitTurn(ctx, false, recovery, "Prepare the old plan"); err == nil {
		t.Fatal("a stale button was allowed to request the previous stage")
	}
	if err := store.PublishPreparedQuestions(planning, recovery.Revision); err == nil {
		t.Fatal("published questions for a stage that changed during the turn")
	}
	put(t, root, statePath, status)
	if err := store.PublishPreparedQuestions(planning, recovery.Revision); err != nil {
		t.Fatalf("could not publish the valid plan: %v", err)
	}
	for name, want := range map[string]string{statePath: status, assessment: "# Assessment\n\nUser Stories is applicable.\n"} {
		got, err := os.ReadFile(filepath.Join(root, name))
		if err != nil || string(got) != want {
			t.Fatalf("recovery modified %s: %v", name, err)
		}
	}
	if _, err := os.Stat(filepath.Join(root, workflow.AuditPath)); !os.IsNotExist(err) {
		t.Fatal("recovery copied an unsolicited approval")
	}
	if err := store.AdmitTurn(ctx, false, recovery, "Overwrite the existing plan"); err == nil {
		t.Fatal("a stale button was allowed to recreate an existing question document")
	}
	batch, err := workflow.ProjectQuestions(root)
	if err != nil || batch.Document != workflow.StoryPlanPath || len(batch.Questions) != 1 {
		t.Fatalf("the recovered document did not open as a question form: %+v %v", batch, err)
	}
	state, err = workflow.ProjectState(root)
	if err != nil || state.Gate != "questions" || state.GateRevision != batch.Revision || state.QuestionRecoveryRevision != "" {
		t.Fatalf("the recovered project did not replace recovery with the current form: %+v %v", state, err)
	}
}

func TestPlanningPublishesOnlyScopedArtifacts(t *testing.T) {
	root, copy := t.TempDir(), t.TempDir()
	projectFiles(t, root, "- [ ] Units Generation")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	working := PlanningWorkspace{Path: copy, source: root, store: store}
	if err := working.Refresh(); err != nil {
		t.Fatal(err)
	}
	put(t, copy, "code/arquivo.go", "nova implementação")
	put(t, copy, planPath, "# Plano revisado")
	if err := working.Publish(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(root, planPath))
	if err != nil || string(data) != "# Plano revisado" {
		t.Fatalf("plan was not published: %q %v", data, err)
	}
	data, err = os.ReadFile(filepath.Join(root, "code/arquivo.go"))
	if err != nil || string(data) != "package existente\n" {
		t.Fatalf("planning published uncontrolled writes: %q %v", data, err)
	}
	if err := working.Refresh(); err != nil {
		t.Fatal(err)
	}
	put(t, copy, planPath, "edição da cópia")
	put(t, root, planPath, "edição da pessoa")
	if err := working.Publish(); err == nil {
		t.Fatal("concurrent artifact edit was overwritten")
	}
	if err := working.Refresh(); err != nil {
		t.Fatal(err)
	}
	put(t, copy, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Build and Test\n- **Status**: Complete\n")
	if err := working.Publish(); err == nil {
		t.Fatal("construction state escaped planning")
	}
}

func TestReviewAttemptAndConfinement(t *testing.T) {
	root := t.TempDir()
	projectFiles(t, root, "- [ ] Units Generation")
	files, err := collectArtifacts(root)
	if err != nil {
		t.Fatal(err)
	}
	revision, err := fileRevision(files)
	if err != nil {
		t.Fatal(err)
	}
	request := ReviewRequest{ID: "review", Revision: revision, Agent: "codex", Category: "consistency"}
	calls := 0
	worker := func(_ context.Context, dir, _ string, ready func() error) (string, error) {
		calls++
		if _, err := os.Stat(filepath.Join(dir, "code")); !errors.Is(err, os.ErrNotExist) {
			t.Fatal("reviewer received canonical implementation")
		}
		if err := ready(); err != nil {
			return "", err
		}
		put(t, dir, planPath, "rascunho do revisor")
		return "RF-01 precisa de uma referência no design.", nil
	}
	first, err := RunReview(t.Context(), root, request, worker)
	if err != nil || first.Status != "completed" {
		t.Fatalf("review: %+v %v", first, err)
	}
	replay, err := RunReview(t.Context(), root, request, worker)
	if err != nil || replay != first || calls != 1 {
		t.Fatalf("duplicate review: %+v calls=%d %v", replay, calls, err)
	}
	data, err := os.ReadFile(filepath.Join(root, planPath))
	if err != nil || string(data) != "# Plano aprovado\n" {
		t.Fatalf("review mutated the original plan: %q %v", data, err)
	}
}

func TestSeparateTurnLease(t *testing.T) {
	store, err := Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	first, err := store.Lease(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if second, err := store.Lease(t.Context()); err == nil {
		second()
		first()
		t.Fatal("accepted a second project writer")
	}
	first()
	another, err := store.Lease(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	another()
}

func TestApprovedUnitChecksCompleteBeforeSynthesis(t *testing.T) {
	root := t.TempDir()
	projectFiles(t, root, "- [x] Units Generation")
	put(t, root, "aidlc-docs/inception/application-design/unit-of-work-dependency.md", "# Dependências aprovadas\n")
	files, err := collectArtifacts(root)
	if err != nil {
		t.Fatal(err)
	}
	revision, err := fileRevision(files)
	if err != nil {
		t.Fatal(err)
	}
	started := make(chan string, 2)
	release := make(chan struct{})
	results := make(chan Review, 1)
	failure := make(chan error, 1)
	go func() {
		result, err := RunReview(t.Context(), root, ReviewRequest{ID: "units", Revision: revision, Agent: "codex", Category: "consistency"},
			func(ctx context.Context, _, focus string, ready func() error) (string, error) {
				if err := ready(); err != nil {
					return "", err
				}
				started <- focus
				select {
				case <-release:
					return "Relatório " + focus, nil
				case <-ctx.Done():
					return "", ctx.Err()
				}
			})
		results <- result
		failure <- err
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		close(release)
		t.Fatal("approved unit checks did not start")
	}
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		close(release)
		t.Fatal("the independent checks did not run concurrently")
	}
	store, err := Open(root)
	if err != nil {
		close(release)
		t.Fatal(err)
	}
	defer store.Close()
	var summary string
	err = store.db.QueryRow("SELECT status FROM review_steps WHERE kind='summary'").Scan(&summary)
	close(release)
	if err != nil || summary != "pending" {
		t.Fatalf("summary advanced before reports: %s %v", summary, err)
	}
	report := <-results
	if err := <-failure; err != nil || report.Status != "completed" ||
		!strings.Contains(report.Report, "Relatório unitsScope") || !strings.Contains(report.Report, "Relatório unitsDependencies") {
		t.Fatalf("incorrect synthesis: %+v %v", report, err)
	}
}

func TestPlanningRejectsArtifactPathsThroughSymlinks(t *testing.T) {
	project, staged := t.TempDir(), t.TempDir()
	put(t, project, "code/keep.txt", "original")
	if err := os.Symlink(filepath.Join(project, "code"), filepath.Join(project, "aidlc-docs")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	working := PlanningWorkspace{Path: staged, source: project}
	if err := working.Refresh(); err == nil {
		t.Fatal("accepted an artifact directory pointing into code")
	}
}

func TestStructuredGateReceiptPreservesAuthority(t *testing.T) {
	root := t.TempDir()
	projectFiles(t, root, "- [ ] Units Generation")
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: Awaiting approval\n")
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	state, err := workflow.ProjectState(root)
	revision := state.GateRevision
	if err != nil || revision == "" {
		t.Fatalf("plan gate missing: %s %v", revision, err)
	}
	ctx := t.Context()
	first := &Intent{ID: "approve-plan", Gate: "plan", Revision: revision, Operation: "approve"}
	if err := store.AdmitTurn(ctx, false, nil, "Aprovo"); err == nil {
		t.Fatal("plain text bypassed the gate")
	}
	if err := store.AdmitTurn(ctx, false, first, "Aprovo o plano"); err != nil {
		t.Fatal(err)
	}
	if err := store.ConfirmTurn(first); err == nil {
		t.Fatal("pending stage accepted without confirmation")
	}
	competing := *first
	competing.ID = "another-approval"
	if err := store.AdmitTurn(ctx, false, &competing, "Aprovo o plano"); err == nil {
		t.Fatal("a second approval took over the same revision")
	}
	if err := store.AdmitTurn(ctx, false, first, "Aprovo o plano"); err != nil {
		t.Fatal("the same uncertain approval must be recoverable:", err)
	}
	put(t, root, planPath, "# Nova revisão\n")
	if err := store.AdmitTurn(ctx, false, first, "Aprovo o plano"); err == nil {
		t.Fatal("stale approval was accepted")
	}
}
