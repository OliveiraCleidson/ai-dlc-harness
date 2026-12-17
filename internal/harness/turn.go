package harness

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"

	"aidlc/internal/workflow"
)

type Intent struct {
	ID        string `json:"id"`
	Gate      string `json:"gate"`
	Revision  string `json:"revision"`
	Operation string `json:"operation"`
}

const (
	resumeConstructionOperation = "resume-construction"
	resumeAnswersOperation      = "resume-answers"
	PrepareQuestionsOperation   = "prepare-questions"
	PrepareReviewOperation      = "prepare-review"
)

// preparing reports recovery turns that ask the agent for a missing document.
// They carry no receipt and never approve anything.
func preparing(intent *Intent) bool {
	return intent != nil && (intent.Operation == PrepareQuestionsOperation || intent.Operation == PrepareReviewOperation)
}

func SaveAnswers(ctx context.Context, workspace string, submission workflow.QuestionSubmission) (workflow.QuestionBatch, error) {
	store, err := Open(workspace)
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	defer store.Close()
	release, err := store.Lease(ctx)
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	defer release()
	if err := store.recoverPublication(); err != nil {
		return workflow.QuestionBatch{}, err
	}
	managed, err := store.ManagedJourney()
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	if managed {
		return store.saveJourneyAnswers(ctx, submission)
	}
	return workflow.SaveProjectAnswers(store.root, submission)
}

func (store *Store) PublishPreparedQuestions(planningPath, revision string) error {
	return workflow.PublishQuestionDocument(store.root, planningPath, revision)
}

func (store *Store) AdmitTurn(ctx context.Context, construction bool, intent *Intent, text string) error {
	if err := store.recoverPublication(); err != nil {
		return err
	}
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return err
	}
	progress, err := store.progress(state)
	if err != nil {
		return err
	}
	if progress.Journey != nil && progress.Journey.Issue != "" {
		return errors.New(progress.Journey.Issue)
	}
	record, err := planTurn(progress.State, progress.Boundary, construction, intent, text)
	if err != nil || record == nil {
		return err
	}
	payload, err := json.Marshal(record)
	if err != nil {
		return err
	}
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var stored, status string
	err = tx.QueryRowContext(ctx, "SELECT payload,state FROM decisions WHERE id=?", intent.ID).Scan(&stored, &status)
	var existing *turnReceiptStatus
	if err == nil {
		existing = &turnReceiptStatus{payload: stored, state: status}
	} else if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if progress.Journey != nil && (intent.Operation == "answer" || intent.Operation == resumeAnswersOperation) {
		// The checked gate revision fingerprints the exact document bytes.
		// A crash between writing the file and committing its receipt is safe to reconcile here.
		var written bool
		err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM decisions WHERE revision=? AND
			(kind='write-answers' OR kind='adopt-answers' AND ?='resume-answers'))`, intent.Revision, intent.Operation).Scan(&written)
		if err != nil {
			return err
		}
		if !written {
			return errors.New("grave as respostas do cartão antes de continuar")
		}
		if _, err := tx.ExecContext(ctx, "UPDATE decisions SET state='accepted' WHERE kind='write-answers' AND revision=? AND state='pending'", intent.Revision); err != nil {
			return err
		}
		if intent.Operation == "answer" {
			var dispatched bool
			err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM decisions WHERE kind='answer-questions' AND revision=?)", intent.Revision).Scan(&dispatched)
			if err != nil {
				return err
			}
			if dispatched {
				return errors.New("a entrega anterior pode ter chegado ao agente. Confira o andamento antes de reenviar")
			}
		}
	} else if intent.Operation == resumeAnswersOperation {
		return errors.New("a retomada de respostas exige uma jornada gerenciada")
	}
	approvalExists := false
	if existing == nil && intent.Operation == "approve" {
		err = tx.QueryRowContext(ctx, "SELECT id FROM decisions WHERE kind=? AND revision=? AND state IN ('pending','accepted')",
			"approve-"+intent.Gate, intent.Revision).Scan(&stored)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		approvalExists = err == nil
	}
	reserve, err := reserveTurnReceipt(*record, string(payload), existing, approvalExists)
	if err != nil || !reserve {
		return err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?)", intent.ID,
		intent.Operation+"-"+intent.Gate, intent.Revision, string(payload), "pending"); err != nil {
		return err
	}
	return tx.Commit()
}

func (store *Store) ConfirmTurn(intent *Intent) error {
	if intent == nil || intent.Operation == resumeConstructionOperation || preparing(intent) {
		return nil
	}
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return err
	}
	if err := confirmTurnReceipt(state, *intent); err != nil {
		return err
	}
	_, err = store.db.Exec("UPDATE decisions SET state='accepted' WHERE id=? AND state='pending'", intent.ID)
	return err
}
