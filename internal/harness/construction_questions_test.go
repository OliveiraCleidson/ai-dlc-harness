package harness

import (
	"bytes"
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"aidlc/internal/workflow"
)

const unitQuestions = "aidlc-docs/construction/plans/u1-orders-functional-design-plan.md"

const unitBatch = "# Functional Design Plan\r\n\r\nContext for **u1-orders**.\r\n\r\n" +
	"## Question 1\nHow are discounts applied?\n\nA) Per order\nB) Per item\n\n[Answer]:\n\n" +
	"## Question 2\nWho approves refunds?\n\nA) Support\nX) Other\n\n[Answer]: \n\nTrailing notes stay.\n"

// questionsAtUnit starts a managed Construction session waiting for the unit batch.
func questionsAtUnit(t *testing.T) (string, *Store, Progress) {
	t.Helper()
	root, store, _ := managedConstruction(t)
	put(t, root, unitQuestions, unitBatch)
	put(t, root, statePath, constructionState("Functional Design", "Waiting for user answers"))
	if err := store.ConfirmConstructionProgress(nil); err != nil {
		t.Fatal(err)
	}
	progress, err := Status(root)
	if err != nil || progress.Gate != "questions" || progress.GateDocument != unitQuestions || progress.GateRevision == "" ||
		progress.GateUnit != "u1-orders" || progress.Boundary == nil || progress.Boundary.Mode != "construction" {
		t.Fatalf("unit questions: %+v %v", progress, err)
	}
	return root, store, progress
}

func TestConstructionAnswersRoundTripOutsideAnswerFields(t *testing.T) {
	root, _, progress := questionsAtUnit(t)
	batch, err := workflow.ProjectQuestions(root)
	if err != nil || batch.Document != unitQuestions || batch.Revision != progress.GateRevision || len(batch.Questions) != 2 {
		t.Fatalf("batch: %+v %v", batch, err)
	}
	submission := workflow.QuestionSubmission{Document: unitQuestions, Revision: batch.Revision, Answers: []workflow.QuestionAnswer{
		{ID: "2", Option: "X", Detail: "Finance team"}, {ID: "1", Option: "B"}}}
	if _, err := SaveAnswers(t.Context(), root, submission); err != nil {
		t.Fatal(err)
	}
	saved, err := os.ReadFile(filepath.Join(root, unitQuestions))
	if err != nil {
		t.Fatal(err)
	}
	answers := regexp.MustCompile(`\[Answer\]:[^\n]*`)
	if !bytes.Equal(answers.ReplaceAll(saved, nil), answers.ReplaceAll([]byte(unitBatch), nil)) {
		t.Fatalf("bytes outside [Answer] changed:\n%q", saved)
	}
	if !bytes.Contains(saved, []byte("[Answer]: B\n")) || !bytes.Contains(saved, []byte("[Answer]: X - Finance team\n")) {
		t.Fatalf("answers not written: %q", saved)
	}
}

func TestConstructionAnswersSurviveACrashBeforeTheNotice(t *testing.T) {
	root, store, progress := questionsAtUnit(t)
	submission := workflow.QuestionSubmission{Document: unitQuestions, Revision: progress.GateRevision,
		Answers: []workflow.QuestionAnswer{{ID: "1", Option: "A"}, {ID: "2", Option: "A"}}}
	saved, err := SaveAnswers(t.Context(), root, submission)
	if err != nil {
		t.Fatal(err)
	}
	// Two submissions of the same revision: the same answers replay, others are refused.
	if again, err := SaveAnswers(t.Context(), root, submission); err != nil || again.Revision != saved.Revision {
		t.Fatalf("same submission did not replay: %+v %v", again, err)
	}
	other := submission
	other.Answers = []workflow.QuestionAnswer{{ID: "1", Option: "B"}, {ID: "2", Option: "A"}}
	if _, err := SaveAnswers(t.Context(), root, other); err == nil {
		t.Fatal("a second submission replaced the saved answers")
	}
	// The app stops after the write and before notifying the agent.
	store.Close()
	reopened, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	restored, err := Status(root)
	if err != nil || restored.Journey.AnswerDelivery != "written" || restored.GateRevision != saved.Revision {
		t.Fatalf("written answers not visible after reopening: %+v %v", restored.Journey, err)
	}
	if err := reopened.AdmitTurn(t.Context(), false, &Intent{"planning", "questions", saved.Revision, "answer"}, "Read"); err == nil {
		t.Fatal("a planning session delivered Construction answers")
	}
	answer := &Intent{"answers", "questions", saved.Revision, "answer"}
	if err := reopened.AdmitTurn(t.Context(), true, answer, "Read the saved answers"); err != nil {
		t.Fatal(err)
	}
	// The turn ends without a new revision: the answers stay saved, the receipt stays pending,
	// and the compatible progress is still confirmed.
	put(t, root, statePath, constructionState("Functional Design", "Waiting for user answers (reviewing)"))
	if err := reopened.ConfirmConstructionProgress(answer); err == nil {
		t.Fatal("the same revision confirmed the delivery")
	}
	if p, err := Status(root); err != nil || p.Journey.Issue != "" || p.Journey.AnswerDelivery != "uncertain" {
		t.Fatalf("delivery state after an unchanged turn: %+v %v", p.Journey, err)
	}
	resume := &Intent{"resume", "questions", saved.Revision, resumeAnswersOperation}
	if err := reopened.AdmitTurn(t.Context(), true, resume, "Resume with saved answers"); err != nil {
		t.Fatal(err)
	}
	put(t, root, "aidlc-docs/construction/u1-orders/functional-design/business-logic-model.md", "# Model\n")
	put(t, root, statePath, constructionState("Functional Design", "Awaiting approval"))
	if err := reopened.ConfirmConstructionProgress(resume); err != nil {
		t.Fatal(err)
	}
	var state string
	if err := reopened.db.QueryRow("SELECT state FROM decisions WHERE id='resume'").Scan(&state); err != nil || state != "accepted" {
		t.Fatalf("resume receipt: %q %v", state, err)
	}
	if p, err := Status(root); err != nil || p.Gate != "functional-design" || p.Boundary == nil || p.Boundary.Mode != "construction" {
		t.Fatalf("design stop after answers: %+v %v", p, err)
	}
}
