package workflow

import (
	"os"
	"path/filepath"
	"slices"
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

func TestQuestionMarkdownPreservesContextAndLabels(t *testing.T) {
	document := []byte("# Perguntas de requisitos\n\n## Contexto geral\nO arquivo será usado pela **operação**.\n\n" +
		"## Question 1\nQual é o **público** para `relatorio.csv`? *Uso interno*.\n\n" +
		"- Considere o [guia](https://example.com/guia).\n\n" +
		"```text\nA) Exemplo que não é uma alternativa\n```\n\n" +
		"A) Equipe **interna**\n**B) Clientes**\nC) **Outro**\n\n" +
		"**Observação:** O formato pode mudar.\n\n[Answer]:\n")
	batch, err := parseQuestions(QuestionsPath, document)
	if err != nil || len(batch.Questions) != 1 {
		t.Fatalf("question batch: %+v, %v", batch, err)
	}
	if batch.Context != "## Contexto geral\nO arquivo será usado pela **operação**." {
		t.Fatalf("document context: %q", batch.Context)
	}
	question := batch.Questions[0]
	const wantText = "Qual é o **público** para `relatorio.csv`? *Uso interno*.\n\n" +
		"- Considere o [guia](https://example.com/guia).\n\n" +
		"```text\nA) Exemplo que não é uma alternativa\n```\n\n" +
		"**Observação:** O formato pode mudar."
	if question.Text != wantText {
		t.Fatalf("question body: %q", question.Text)
	}
	want := []QuestionOption{{ID: "A", Label: "Equipe **interna**"}, {ID: "B", Label: "**Clientes**"}, {ID: "C", Label: "Outro", Other: true}}
	if !slices.Equal(question.Options, want) {
		t.Fatalf("question options: %+v", question.Options)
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
	if err != nil || batch.Revision != digest(questionData) || len(batch.Questions) != 2 ||
		!batch.Questions[0].Options[len(batch.Questions[0].Options)-1].Other {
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
	if _, err := SaveProjectAnswers(workspace, QuestionSubmission{Revision: batch.Revision, Answers: answers}); err == nil {
		t.Fatal("saved requirements answers after the workflow had moved to formal review")
	}
	write(stateSource, []byte("# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis\n- **Status**: Waiting for user answers\n"))
	if _, err := SaveProjectAnswers(workspace, QuestionSubmission{Revision: batch.Revision, Answers: answers[:1]}); err == nil {
		t.Fatal("aceitou lote parcial")
	}
	complete, err := SaveProjectAnswers(workspace, QuestionSubmission{Revision: batch.Revision, Answers: answers})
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
	if _, err := SaveProjectAnswers(workspace, QuestionSubmission{Revision: batch.Revision, Answers: answers}); err == nil {
		t.Fatal("aceitou revisão obsoleta")
	}
	if data, err := os.ReadFile(filepath.Join(workspace, QuestionsPath)); err != nil || string(data) != want {
		t.Fatal("modificou após conflito")
	}
}

func TestInceptionQuestionsFollowTheCurrentPlan(t *testing.T) {
	workspace := t.TempDir()
	raw, err := os.ReadFile("testdata/kiro-v1-requirements-questions.md")
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{QuestionsPath, StoryPlanPath, DesignPlanPath, UnitsPlanPath} {
		writeProjectFile(t, workspace, name, string(raw))
	}
	stage := func(name, status string) State {
		t.Helper()
		writeProjectFile(t, workspace, stateSource, "# AI-DLC State Tracking\n\n## Current Status\n"+
			"- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: "+name+"\n- **Status**: "+status+"\n")
		state, err := ProjectState(workspace)
		if err != nil {
			t.Fatal(err)
		}
		return state
	}
	stories := stage("User Stories", "Waiting for user answers")
	batch, err := ProjectQuestions(workspace)
	if err != nil || stories.Gate != "questions" || batch.Document != StoryPlanPath || stories.GateRevision != batch.Revision {
		t.Fatalf("wrong User Stories target: %+v %+v %v", stories, batch, err)
	}
	answers := []QuestionAnswer{{ID: "1", Option: "A"}, {ID: "2", Option: "X", Detail: "Somente para convidados"}}
	submission := QuestionSubmission{Document: batch.Document, Revision: batch.Revision, Answers: answers}
	design := stage("Application Design", "Awaiting answers; review required afterward")
	current, err := ProjectQuestions(workspace)
	if err != nil || design.Gate != "questions" || current.Document != DesignPlanPath ||
		design.GateRevision != current.Revision || current.Revision == batch.Revision {
		t.Fatalf("same bytes selected the wrong design revision: %+v %+v %v", design, current, err)
	}
	if _, err := SaveProjectAnswers(workspace, submission); err == nil {
		t.Fatal("saved the answers for a different plan")
	}
	submission.Document = current.Document
	if _, err := SaveProjectAnswers(workspace, submission); err == nil {
		t.Fatal("accepted the current path with the previous plan's revision")
	}
	submission.Revision = current.Revision
	saved, err := SaveProjectAnswers(workspace, submission)
	if err != nil || saved.Document != DesignPlanPath || saved.Revision == current.Revision {
		t.Fatalf("failed to save answers to the design plan: %+v %v", saved, err)
	}
	for _, name := range []string{QuestionsPath, StoryPlanPath, DesignPlanPath, UnitsPlanPath} {
		want := string(raw)
		if name == DesignPlanPath {
			want = strings.Replace(want, "[Answer]: \n", "[Answer]: A\n", 1)
			want = strings.Replace(want, "[Answer]: \n", "[Answer]: X - Somente para convidados\n", 1)
		}
		got, err := os.ReadFile(filepath.Join(workspace, name))
		if err != nil || string(got) != want {
			t.Fatalf("changed unrelated bytes in %s: %v", name, err)
		}
	}
	for _, test := range []struct{ name, path string }{
		{"Units Generation", UnitsPlanPath},
		{"Application Design / User Stories", ""},
	} {
		state := stage(test.name, "Waiting for answers; approval gate follows")
		if state.Gate != "questions" || state.GateDocument != test.path || (state.GateRevision != "") != (test.path != "") {
			t.Fatalf("allowed formal approval over unresolved questions: %+v", state)
		}
	}
	for _, status := range []string{
		"Plan complete, no pending answers — awaiting approval",
		"Not currently awaiting answers; review required",
		"Question-answer gate passed. Review required",
	} {
		if state := stage("Units Generation", status); state.Gate != "units" {
			t.Fatalf("an old question marker prevented formal review: %+v", state)
		}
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
	writeProjectFile(t, workspace, ".git/vision.hidden", "skip")
	writeProjectFile(t, workspace, "docs/Visão 🌱.md", "local")
	if found, err := SearchProjectFiles(t.Context(), workspace, "visão"); err != nil ||
		len(found) != 1 || found[0].Path != "docs/Visão 🌱.md" {
		t.Fatalf("search: %+v %v", found, err)
	}
	if found, err := SearchProjectFiles(t.Context(), workspace, "private"); err != nil || len(found) != 0 {
		t.Fatalf("search followed a symlink: %+v %v", found, err)
	}
	if err := ValidateProjectReferences(workspace, []string{"docs/Visão 🌱.md"}); err != nil {
		t.Fatal(err)
	}
	for _, paths := range [][]string{{"escape/private.txt"}, {".git/vision.hidden"}, {"../private.txt"}} {
		if err := ValidateProjectReferences(workspace, paths); err == nil {
			t.Fatalf("accepted invalid references: %v", paths)
		}
	}
	if err := os.RemoveAll(filepath.Join(workspace, "docs")); err != nil {
		t.Fatal(err)
	}
	if err := ValidateProjectReferences(workspace, []string{"docs/Visão 🌱.md"}); err == nil {
		t.Fatal("kept a removed reference")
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
			_, err := SaveProjectAnswers(workspace, QuestionSubmission{Revision: batch.Revision, Answers: []QuestionAnswer{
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
