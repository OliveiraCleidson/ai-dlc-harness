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
	PrepareQuestionsOperation   = "prepare-questions"
)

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
	return workflow.SaveProjectAnswers(store.root, submission)
}

func (store *Store) PublishPreparedQuestions(planningPath, revision string) error {
	return workflow.PublishQuestionDocument(store.root, planningPath, revision)
}

func (store *Store) AdmitTurn(ctx context.Context, construction bool, intent *Intent, text string) error {
	state, err := workflow.ProjectState(store.root)
	if err != nil {
		return err
	}
	progress, err := store.progress(state)
	if err != nil {
		return err
	}
	record, err := planTurn(state, progress.Boundary, construction, intent, text)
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
	if intent == nil || intent.Operation == resumeConstructionOperation || intent.Operation == PrepareQuestionsOperation {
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
