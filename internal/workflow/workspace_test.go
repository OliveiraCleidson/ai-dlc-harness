package workflow

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func TestPhaseOutcomesRequireConfirmedChecklist(t *testing.T) {
	state := "### INCEPTION PHASE\n- [x] Requirements Analysis\n- [ ] User Stories (skipped; greenfield)\n" +
		"### CONSTRUCTION PHASE\n- [ ] Build and Test\n### OPERATIONS PHASE\n- [ ] Operations (skip approved)\n"
	got := readPhaseOutcomes(state)
	if got["inception"] != "complete" || got["operations"] != "skipped" || got["construction"] != "" {
		t.Fatalf("andamento das fases: %v", got)
	}
}

func TestProjectGateRecognizesFormalHumanReview(t *testing.T) {
	state := State{
		Phase: "inception", Stage: "Requirements Analysis",
		Status:    "Awaiting formal human review and explicit approval of requirements",
		Artifacts: []Artifact{{Path: RequirementsPath}},
	}
	if got := projectGate(state); got != "review" {
		t.Fatalf("got gate %q, want review", got)
	}
	state.Artifacts = nil
	if got := projectGate(state); got != "" {
		t.Fatalf("got gate %q without requirements file", got)
	}
}

func TestQuestionRoundTripAndWorkflowGate(t *testing.T) {
	workspace := t.TempDir()
	write := func(relative string, data []byte) {
		t.Helper()
		file := filepath.Join(workspace, filepath.FromSlash(relative))
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	questionData, err := os.ReadFile("testdata/kiro-v1-requirements-questions.md")
	if err != nil {
		t.Fatal(err)
	}
	write(QuestionsPath, questionData)
	batch, err := ProjectQuestions(workspace)
	if err != nil || len(batch.Questions) != 2 || !batch.Questions[0].Options[len(batch.Questions[0].Options)-1].Other {
		t.Fatalf("lote real não reconhecido: %+v %v", batch, err)
	}
	state := State{Phase: "inception", Stage: "Requirements Analysis - Awaiting answers", Status: "Blocked at the question-answer gate"}
	if projectGate(state) != "questions" {
		t.Fatal("pausa real não reconhecida")
	}
	state.Stage, state.Status = "Requirements Analysis - Questions", "Waiting for user answers; requirements document intentionally not created"
	if projectGate(state) != "questions" {
		t.Fatal("a segunda forma de pausa do Kiro não foi reconhecida")
	}
	state.Stage, state.Status = "Requirements Analysis - Formal Review", "Review required"
	state.Artifacts = []Artifact{{Path: RequirementsPath}}
	if projectGate(state) != "review" {
		t.Fatal("revisão real não reconhecida")
	}
	state.Stage, state.Status = "Requirements Analysis review", "Requirements document complete; awaiting explicit human approval"
	if projectGate(state) != "review" {
		t.Fatal("a revisão do Kiro observada na interface não foi reconhecida")
	}
	write(RequirementsPath, []byte("# Requirements\n"))
	write(AuditPath, []byte("# Audit\n\n## Requirements Analysis - Formal Review Prompt\n**AI Response**: Add User Stories\n"))
	write(stateSource, []byte("# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis - Formal Review\n- **Status**: Review required\n"))
	review, err := ProjectState(workspace)
	if err != nil || review.Gate != "review" || review.GateRevision != digest([]byte("# Requirements\n")) || !review.OffersStories {
		t.Fatalf("revisão não vinculada ao artefato e à oferta da auditoria: %+v %v", review, err)
	}
	state.Stale = true
	if projectGate(state) != "" {
		t.Fatal("estado desatualizado habilitou decisão")
	}

	answers := []QuestionAnswer{{ID: "1", Option: "A"}, {ID: "2", Option: "X", Detail: "Somente para convidados"}}
	if _, err := SaveProjectAnswers(workspace, QuestionSubmission{batch.Revision, answers[:1]}); err == nil {
		t.Fatal("aceitou lote parcial")
	}
	complete, err := SaveProjectAnswers(workspace, QuestionSubmission{batch.Revision, answers})
	if err != nil || complete.Questions[0].Answer != "A" || complete.Questions[1].Answer != "X - Somente para convidados" {
		t.Fatalf("respostas: %+v %v", complete, err)
	}
	saved, err := os.ReadFile(filepath.Join(workspace, QuestionsPath))
	if err != nil {
		t.Fatal(err)
	}
	want := strings.Replace(string(questionData), "[Answer]: \n", "[Answer]: A\n", 1)
	want = strings.Replace(want, "[Answer]: \n", "[Answer]: X - Somente para convidados\n", 1)
	if string(saved) != want {
		t.Fatalf("alterou o texto fora dos campos de resposta")
	}
	if _, err := SaveProjectAnswers(workspace, QuestionSubmission{batch.Revision, answers}); err == nil {
		t.Fatal("aceitou revisão obsoleta")
	}
	if data, err := os.ReadFile(filepath.Join(workspace, QuestionsPath)); err != nil || string(data) != want {
		t.Fatal("modificou após conflito")
	}
}

func TestWorkspaceFileBoundaries(t *testing.T) {
	workspace := t.TempDir()
	outside := t.TempDir()
	if err := os.WriteFile(filepath.Join(outside, "private.txt"), []byte("outside"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(workspace, "escape")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(workspace, "vision.md"), []byte("# Visão"), 0o600); err != nil {
		t.Fatal(err)
	}
	page, err := ProjectFiles(workspace, ".", 0)
	if err != nil || len(page.Entries) != 1 || page.Entries[0].Path != "vision.md" {
		t.Fatalf("árvore: %+v %v", page, err)
	}
	for _, path := range []string{"escape/private.txt", "../private.txt", "/tmp/private.txt", ".git/config", "file:private.txt"} {
		if _, err := ReadProjectFile(workspace, path); err == nil {
			t.Fatalf("aceitou %s", path)
		}
	}
	if file, err := ReadProjectFile(workspace, "vision.md"); err != nil || string(file.Data) != "# Visão" {
		t.Fatalf("leitura: %+v %v", file, err)
	}
	other := t.TempDir()
	writeProjectFile(t, other, "vision.md", "# Visão B")
	if file, err := ReadProjectFile(other, "vision.md"); err != nil || string(file.Data) != "# Visão B" {
		t.Fatalf("outro projeto: %+v %v", file, err)
	}
	if err := os.Remove(filepath.Join(workspace, "vision.md")); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadProjectFile(workspace, "vision.md"); err == nil {
		t.Fatal("apresentou a prévia de um arquivo removido")
	}
}

func TestQuestionsAcceptOneSubmissionForSameRevision(t *testing.T) {
	workspace := t.TempDir()
	raw, err := os.ReadFile("testdata/kiro-v1-requirements-questions.md")
	if err != nil {
		t.Fatal(err)
	}
	writeProjectFile(t, workspace, QuestionsPath, string(raw))
	batch, err := ProjectQuestions(workspace)
	if err != nil {
		t.Fatal(err)
	}
	calls := make(chan error, 2)
	var callers sync.WaitGroup
	for _, chosen := range []string{"A", "B"} {
		callers.Go(func() {
			_, err := SaveProjectAnswers(workspace, QuestionSubmission{batch.Revision, []QuestionAnswer{
				{ID: "1", Option: chosen}, {ID: "2", Option: "A"},
			}})
			calls <- err
		})
	}
	callers.Wait()
	close(calls)
	var successes int
	for err := range calls {
		if err == nil {
			successes++
		}
	}
	if successes != 1 {
		t.Fatalf("%d gravações para a mesma revisão", successes)
	}
}
