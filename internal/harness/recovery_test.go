package harness

import (
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"aidlc/internal/workflow"
)

func copyStopFixture(t *testing.T, name string) string {
	t.Helper()
	source := filepath.Join("..", "workflow", "testdata", "stops", name)
	target := t.TempDir()
	err := filepath.WalkDir(source, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		relative, err := filepath.Rel(source, path)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		put(t, target, filepath.ToSlash(relative), string(data))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return target
}

// Every synthetic stop, with or without its main document, admits at least
// one action: a decision, an answer, a preparation request, or a free turn.
func TestEveryStopHasAnAdmittedAction(t *testing.T) {
	entries, err := os.ReadDir(filepath.Join("..", "workflow", "testdata", "stops"))
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		for _, missing := range []bool{false, true} {
			name := entry.Name()
			if missing {
				name += "/missing"
			}
			t.Run(name, func(t *testing.T) {
				root := copyStopFixture(t, entry.Name())
				state, err := workflow.InspectState(root)
				if err != nil {
					t.Fatal(err)
				}
				if missing {
					if state.GateDocument == "" {
						t.Skip("the stop names no document")
					}
					if err := os.Remove(filepath.Join(root, filepath.FromSlash(state.GateDocument))); err != nil {
						t.Fatal(err)
					}
					if state, err = workflow.InspectState(root); err != nil {
						t.Fatal(err)
					}
				}
				construction := state.Phase == "construction"
				var boundary *Boundary
				if construction {
					boundary = &Boundary{Mode: "construction", Revision: "inputs"}
				}
				candidates := []*Intent{nil}
				if state.GateRevision != "" {
					operation := "approve"
					if state.Gate == "questions" {
						operation = "answer"
					}
					candidates = append(candidates, &Intent{"decide", state.Gate, state.GateRevision, operation})
				}
				if state.QuestionRecoveryRevision != "" {
					candidates = append(candidates, &Intent{"prepare", state.Gate, state.QuestionRecoveryRevision, PrepareQuestionsOperation})
				}
				if state.GateRecoveryRevision != "" {
					candidates = append(candidates, &Intent{"prepare", state.Gate, state.GateRecoveryRevision, PrepareReviewOperation})
				}
				admitted := 0
				for _, intent := range candidates {
					if _, err := planTurn(state, boundary, construction, intent, "Continue"); err == nil {
						admitted++
					}
				}
				if admitted == 0 {
					t.Fatalf("no action admitted at %+v", state)
				}
				if state.Gate != "" && state.GateRevision == "" && state.GateRecoveryRevision == "" && state.QuestionRecoveryRevision == "" {
					t.Fatalf("stop without review or recovery: %+v", state)
				}
			})
		}
	}
}

func TestPrepareReviewPublishesOnlyAtTheSameStage(t *testing.T) {
	root, store := startJourney(t)
	put(t, root, "vision.md", "# Visão\n")
	put(t, root, "tech-env.md", "# Ambiente\n")
	put(t, root, statePath, journeyState("Workflow Planning", "Awaiting approval"))
	state, err := workflow.InspectState(root)
	if err != nil {
		t.Fatal(err)
	}
	checkpoint, _ := marshalCheckpoint(journeyCheckpoint{}.withState(state))
	if _, err := store.db.Exec("UPDATE journey SET step=?,checkpoint=?", journeyInception, checkpoint); err != nil {
		t.Fatal(err)
	}
	progress, err := Status(root)
	if err != nil || progress.Gate != "plan" || progress.GateRevision != "" || progress.GateRecoveryRevision == "" {
		t.Fatalf("missing plan: %+v %v", progress, err)
	}
	approve := &Intent{"approve", "plan", progress.GateRecoveryRevision, "approve"}
	if err := store.AdmitTurn(t.Context(), false, approve, "Approve"); err == nil {
		t.Fatal("the recovery revision approved the stop")
	}
	prepare := &Intent{"prepare", "plan", progress.GateRecoveryRevision, PrepareReviewOperation}
	if err := store.AdmitTurn(t.Context(), false, prepare, "Prepare the plan"); err != nil {
		t.Fatal(err)
	}
	workspace, err := store.OpenPlanningArtifacts()
	if err != nil {
		t.Fatal(err)
	}
	defer workspace.Close()
	if err := workspace.Refresh(); err != nil {
		t.Fatal(err)
	}
	put(t, workspace.Path, planPath, "# Plano\n")
	put(t, workspace.Path, statePath, journeyState("Units Generation", "Awaiting approval"))
	if err := workspace.PublishTurn(false, prepare); err == nil {
		t.Fatal("the preparation moved to another stage")
	}
	put(t, workspace.Path, statePath, journeyState("Workflow Planning", "Awaiting approval"))
	if err := workspace.PublishTurn(false, prepare); err != nil {
		t.Fatal(err)
	}
	ready, err := Status(root)
	if err != nil || ready.Gate != "plan" || ready.GateRevision == "" || ready.GateRecoveryRevision != "" {
		t.Fatalf("prepared plan: %+v %v", ready, err)
	}
	var receipts int
	if err := store.db.QueryRow("SELECT count(*) FROM decisions WHERE id IN ('prepare','approve')").Scan(&receipts); err != nil || receipts != 0 {
		t.Fatalf("the preparation created a receipt: %d %v", receipts, err)
	}
}
