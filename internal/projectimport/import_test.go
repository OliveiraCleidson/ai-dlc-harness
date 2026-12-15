package projectimport

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"aidlc/internal/workflow"
)

const state = "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Build and Test\n- **Status**: Ready to proceed\n"

func put(t *testing.T, root, name, text string) {
	t.Helper()
	destination := filepath.Join(root, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(destination), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(destination, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, root, name string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(name)))
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func fixture(t *testing.T, root string) {
	t.Helper()
	put(t, root, workflow.AdoptionState, state)
	put(t, root, workflow.AuditPath, "# Auditoria\n\nDecisão original.\n")
	put(t, root, workflow.VisionPath, "# Visão existente\n")
	put(t, root, workflow.EnvironmentPath, "# Ambiente existente\n")
	put(t, root, "source/codigo.txt", "Original\n")
}

func gitFixture(t *testing.T) string {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("Git unavailable")
	}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	fixture(t, root)
	for _, args := range [][]string{{"init", "-q", "-b", "principal"}, {"config", "user.email", "fixture@example.test"},
		{"config", "user.name", "Fixture"}, {"add", "."}, {"commit", "-qm", "Seed"}} {
		if _, err := gitText(t.Context(), root, args...); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func requestFor(plan Plan, strategy, branch string) Request {
	return Request{ID: "confirmed", Fingerprint: plan.Fingerprint, Mapping: plan.Mapping, Strategy: strategy, Branch: branch}
}

func TestPreviewAndImportOnNewBranch(t *testing.T) {
	root := gitFixture(t)
	storage := filepath.Join(t.TempDir(), "receipts")
	index := read(t, root, ".git/index")
	plan, err := inspect(t.Context(), root, "")
	if err != nil || plan.Kind != "adopt" || plan.Git == nil || plan.Git.Suggested == "" {
		t.Fatalf("preview: %+v %v", plan, err)
	}
	if read(t, root, ".git/index") != index {
		t.Fatal("preview changed the Git index")
	}
	if _, err := os.Stat(filepath.Join(root, ".aidlc-interface")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("preview created harness files")
	}
	refs, err := gitText(t.Context(), root, "branch", "--list", plan.Git.Suggested)
	if err != nil || refs != "" {
		t.Fatalf("preview changed branches: %q %v", refs, err)
	}
	req := requestFor(plan, "branch", plan.Git.Suggested)
	result, err := apply(t.Context(), root, storage, req)
	if err != nil || !result.Complete {
		t.Fatalf("apply: %+v %v", result, err)
	}
	if len(result.Applied) != len(plan.Changes) {
		t.Fatalf("receipt omitted files: %v", result.Applied)
	}
	if branch, _ := gitText(t.Context(), root, "branch", "--show-current"); branch != req.Branch {
		t.Fatalf("branch = %v", branch)
	}
	if head, _ := gitText(t.Context(), root, "rev-parse", "HEAD"); head != plan.Git.Head {
		t.Fatal("import created a project commit")
	}
	if read(t, root, workflow.AdoptionState) != state || read(t, root, workflow.AuditPath) != "# Auditoria\n\nDecisão original.\n" ||
		read(t, root, "source/codigo.txt") != "Original\n" {
		t.Fatal("import changed canonical project files")
	}
	again, err := apply(t.Context(), root, storage, req)
	if err != nil || !again.Complete || !slices.Equal(again.Applied, result.Applied) {
		t.Fatalf("replay: %+v %v", again, err)
	}
	next, err := inspect(t.Context(), root, "")
	if err != nil || next.Kind != "compatible" || next.State.Phase != "construction" {
		t.Fatalf("historical phase not preserved: %+v %v", next, err)
	}
}

func TestRejectsStalePreviewAndDirtyTargets(t *testing.T) {
	root := gitFixture(t)
	plan, err := inspect(t.Context(), root, "")
	if err != nil {
		t.Fatal(err)
	}
	put(t, root, workflow.AuditPath, "Decisão mudou")
	if _, err = apply(t.Context(), root, t.TempDir(), requestFor(plan, "branch", plan.Git.Suggested)); err == nil {
		t.Fatal("accepted changed evidence")
	}
	next, err := inspect(t.Context(), root, "")
	if err != nil || next.Git.Suggested != "" {
		t.Fatalf("dirty preview: %+v %v", next, err)
	}
	if result, err := apply(t.Context(), root, t.TempDir(), requestFor(next, "current", "")); err != nil || !result.Complete {
		t.Fatalf("unrelated edits should be preserved: %+v %v", result, err)
	}
	if read(t, root, workflow.AuditPath) != "Decisão mudou" {
		t.Fatal("lost local audit change")
	}
}

func TestBranchCollisionAndPartialReplay(t *testing.T) {
	root := gitFixture(t)
	plan, err := inspect(t.Context(), root, "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := gitText(t.Context(), root, "branch", "ocupada"); err != nil {
		t.Fatal(err)
	}
	if _, err = apply(t.Context(), root, t.TempDir(), requestFor(plan, "branch", "ocupada")); err == nil {
		t.Fatal("reused a branch")
	}
	req := requestFor(plan, "branch", "aidlc/adocao")
	dir := t.TempDir()
	if err := saveReceipt(dir, Receipt{Request: req, Plan: plan}); err != nil {
		t.Fatal(err)
	}
	if _, err := gitText(t.Context(), root, "switch", "-c", req.Branch); err != nil {
		t.Fatal(err)
	}
	planned, err := workflow.InspectAdoption(root, "")
	if err != nil || len(planned.Changes) < 2 {
		t.Fatalf("resource plan: %+v %v", planned, err)
	}
	if err := workflow.PublishAdoption(root, planned.Changes[:1]); err != nil {
		t.Fatal(err)
	}
	result, err := apply(t.Context(), root, dir, req)
	if err != nil || !result.Complete || result.Branch != req.Branch {
		t.Fatalf("partial replay: %+v %v", result, err)
	}
}

func TestImportRequiresFreshGitHeadAndExplicitDetachedBranch(t *testing.T) {
	root := gitFixture(t)
	plan, err := inspect(t.Context(), root, "")
	if err != nil || plan.Git == nil {
		t.Fatalf("preview: %+v %v", plan, err)
	}
	if _, err := gitText(t.Context(), root, "commit", "--allow-empty", "-qm", "Move HEAD"); err != nil {
		t.Fatal(err)
	}
	if _, err := apply(t.Context(), root, t.TempDir(), requestFor(plan, "branch", plan.Git.Suggested)); err == nil {
		t.Fatal("accepted a different Git HEAD")
	}
	if _, err := gitText(t.Context(), root, "switch", "--detach"); err != nil {
		t.Fatal(err)
	}
	detached, err := inspect(t.Context(), root, "")
	if err != nil || detached.Git == nil || detached.Git.Branch != "" || detached.Git.Head == plan.Git.Head {
		t.Fatalf("detached preview: %+v %v", detached, err)
	}
	dir := t.TempDir()
	if _, err := apply(t.Context(), root, dir, requestFor(detached, "current", "")); err == nil {
		t.Fatal("accepted a detached checkout without an explicit branch")
	}
	result, err := apply(t.Context(), root, dir, requestFor(detached, "branch", "aidlc/confirmada"))
	if err != nil || !result.Complete || result.Branch != "aidlc/confirmada" {
		t.Fatalf("explicit branch: %+v %v", result, err)
	}
}

func TestMissingGitDoesNotTreatRepositoryAsLocalFolder(t *testing.T) {
	repository := gitFixture(t)
	local := t.TempDir()
	fixture(t, local)
	t.Setenv("PATH", t.TempDir())
	plan, err := inspect(t.Context(), repository, "")
	if err != nil || plan.Kind != "ambiguous" || !strings.Contains(plan.Issue, "verificar o Git") {
		t.Fatalf("Git missing with repository: %+v %v", plan, err)
	}
	plan, err = inspect(t.Context(), local, "")
	if err != nil || plan.Kind != "adopt" || plan.Git != nil {
		t.Fatalf("Git missing with local folder: %+v %v", plan, err)
	}
}

func TestSupportedAlternativeAndConcurrentConfirmations(t *testing.T) {
	root := t.TempDir()
	fixture(t, root)
	if err := os.Rename(filepath.Join(root, workflow.AdoptionState), filepath.Join(root, "aidlc-state.md")); err != nil {
		t.Fatal(err)
	}
	first, err := inspect(t.Context(), root, "")
	if err != nil || first.Kind != "ambiguous" || len(first.Candidates) != 1 {
		t.Fatalf("candidates: %+v %v", first, err)
	}
	proposal, err := Analyze(t.Context(), root, first.Fingerprint, func(_ context.Context, staging, prompt string) (string, error) {
		if _, err := os.Stat(filepath.Join(staging, "source")); !errors.Is(err, os.ErrNotExist) {
			t.Fatal("assistant received code")
		}
		if !strings.Contains(prompt, "Adotar um projeto AI-DLC") {
			t.Fatal("assistant did not load the dedicated skill")
		}
		return `{"stateSource":"aidlc-state.md","observations":[{"path":"aidlc-state.md","text":"Construction registrada."}],"pending":[]}`, nil
	})
	if err != nil || proposal.Plan == nil || proposal.Plan.Kind != "adopt" {
		t.Fatalf("analysis: %+v %v", proposal, err)
	}
	if _, err := os.Stat(filepath.Join(root, workflow.AdoptionState)); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("assistant applied a proposal")
	}
	dir := t.TempDir()
	req := requestFor(*proposal.Plan, "local", "")
	var wg sync.WaitGroup
	for range 2 {
		wg.Go(func() {
			result, err := apply(t.Context(), root, dir, req)
			if err != nil || !result.Complete {
				t.Errorf("concurrent confirmation: %+v %v", result, err)
			}
		})
	}
	wg.Wait()
	if read(t, root, workflow.AdoptionState) != state || read(t, root, "aidlc-state.md") != state {
		t.Fatal("state mapping changed evidence")
	}
	for _, output := range []string{
		`{"stateSource":"../escape.md","observations":[],"pending":[]}`,
		`{"stateSource":"aidlc-state.md","observations":[],"pending":[],"approval":true}`,
		`{"observations":[{"path":"source/codigo.txt","text":"inventado"}]}`,
	} {
		if _, err := parseAnalysis(output, []string{"aidlc-state.md"}, []string{"aidlc-state.md"}); err == nil {
			t.Fatalf("accepted unsafe analysis: %s", output)
		}
	}
}

func TestStaleAssistedAnalysisDiscardsSnapshotAndProposal(t *testing.T) {
	root := t.TempDir()
	put(t, root, "aidlc-state.md", state)
	plan, err := inspect(t.Context(), root, "")
	if err != nil || plan.Kind != "ambiguous" {
		t.Fatalf("preview: %+v %v", plan, err)
	}
	var staged string
	callback := func(_ context.Context, folder, _ string) (string, error) {
		staged = folder
		put(t, root, "aidlc-state.md", state+"\nMudança do usuário durante a análise.\n")
		return `{"stateSource":"aidlc-state.md","observations":[],"pending":[]}`, nil
	}
	result, err := Analyze(t.Context(), root, plan.Fingerprint, callback)
	if err == nil || result.Plan != nil || staged == "" {
		t.Fatalf("accepted a stale proposal: %+v %v", result, err)
	}
	if _, err := os.Stat(staged); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("analysis snapshot was left behind: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, workflow.AdoptionState)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("analysis published a canonical state: %v", err)
	}
}

func TestOrdinaryFolderAndUnsafeEvidence(t *testing.T) {
	root := t.TempDir()
	put(t, root, "notes.md", "Uma pasta comum")
	plan, err := inspect(t.Context(), root, "")
	if err != nil || plan.Kind != "plain" {
		t.Fatalf("ordinary folder: %+v %v", plan, err)
	}
	if err := os.Mkdir(filepath.Join(root, "aidlc-docs"), 0o755); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(t.TempDir(), "outside.md")
	if err := os.WriteFile(outside, []byte(state), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(root, workflow.AdoptionState)); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if _, err := inspect(t.Context(), root, ""); err == nil {
		t.Fatal("accepted evidence outside the workspace")
	}
}

func TestHistoricalReviewsSurviveAdoption(t *testing.T) {
	scenarios := []struct{ stage, gate, document string }{
		{"Requirements Analysis", "review", workflow.RequirementsPath},
		{"Application Design", "design", "aidlc-docs/inception/application-design/components.md"},
	}
	for _, scenario := range scenarios {
		t.Run(scenario.gate, func(t *testing.T) {
			root := t.TempDir()
			fixture(t, root)
			old := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: " + scenario.stage + "\n- **Status**: Awaiting approval\n"
			put(t, root, workflow.AdoptionState, old)
			put(t, root, scenario.document, "# Documento histórico\n")
			pre, err := inspect(t.Context(), root, "")
			if err != nil || pre.Kind != "adopt" {
				t.Fatalf("historical preview: %+v %v", pre, err)
			}
			result, err := apply(t.Context(), root, t.TempDir(), requestFor(pre, "local", ""))
			if err != nil || !result.Complete {
				t.Fatalf("historical adoption: %+v %v", result, err)
			}
			state, err := workflow.ProjectState(root)
			if err != nil || state.Stage != scenario.stage || state.Gate != scenario.gate || state.GateRevision == "" {
				t.Fatalf("historical gate lost: %+v %v", state, err)
			}
			if scenario.gate == "design" && (state.VisualReview == nil || state.VisualReview.Approved ||
				!slices.Contains(state.VisualReview.Documents, scenario.document)) {
				t.Fatalf("historical design review: %+v", state.VisualReview)
			}
			if read(t, root, workflow.AdoptionState) != old {
				t.Fatal("changed historical state")
			}
		})
	}
}

func TestNestedGitRootAndResourceConflict(t *testing.T) {
	repository := gitFixture(t)
	folder := filepath.Join(repository, "apps", "existing")
	fixture(t, folder)
	if _, err := gitText(t.Context(), repository, "add", "."); err != nil {
		t.Fatal(err)
	}
	if _, err := gitText(t.Context(), repository, "commit", "-qm", "Add nested project"); err != nil {
		t.Fatal(err)
	}
	plan, err := inspect(t.Context(), folder, "")
	if err != nil || plan.Git == nil || plan.Git.Root != repository || plan.Folder != folder {
		t.Fatalf("nested workspace: %+v %v", plan, err)
	}
	conflicting := ".aidlc/aidlc-rules/aws-aidlc-rules/core-workflow.md"
	put(t, folder, conflicting, "Regra local")
	conflict, err := inspect(t.Context(), folder, "")
	if err != nil || conflict.Kind != "ambiguous" || !strings.Contains(conflict.Issue, conflicting) {
		t.Fatalf("resource conflict: %+v %v", conflict, err)
	}
	if read(t, folder, conflicting) != "Regra local" {
		t.Fatal("replaced the custom rules")
	}
}
