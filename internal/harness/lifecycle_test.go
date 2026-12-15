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

func TestPlanningPublishesOnlyScopedArtifacts(t *testing.T) {
	root, copy := t.TempDir(), t.TempDir()
	projectFiles(t, root, "- [ ] Units Generation")
	working := PlanningWorkspace{Path: copy, source: root}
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
