package harness

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"strings"

	"aidlc/internal/workflow"
)

type answerReceipt struct {
	Submission string
	Document   string
	Revision   string
}

func (store *Store) saveJourneyAnswers(ctx context.Context, submission workflow.QuestionSubmission) (workflow.QuestionBatch, error) {
	if submission.Document == "" {
		return workflow.QuestionBatch{}, errors.New("a etapa exige o documento e a revisão do cartão")
	}
	submission.Answers = slices.Clone(submission.Answers)
	for i := range submission.Answers {
		submission.Answers[i].Detail = strings.TrimSpace(submission.Answers[i].Detail)
	}
	slices.SortFunc(submission.Answers, func(a, b workflow.QuestionAnswer) int { return strings.Compare(a.ID, b.ID) })
	payload, err := json.Marshal(submission)
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	id := "write-answers:" + submission.Revision
	fingerprint := fileDigest(payload)
	var data, state string
	err = store.db.QueryRowContext(ctx, "SELECT payload,state FROM decisions WHERE id=? AND kind='write-answers'", id).Scan(&data, &state)
	switch {
	case err == nil:
		var receipt answerReceipt
		if err := json.Unmarshal([]byte(data), &receipt); err != nil {
			return workflow.QuestionBatch{}, err
		}
		if receipt.Submission != fingerprint {
			return workflow.QuestionBatch{}, errors.New("já existe outro envio para a revisão original dessas perguntas")
		}
		batch, err := workflow.ReadQuestionBatch(store.root, receipt.Document)
		if err != nil {
			return workflow.QuestionBatch{}, err
		}
		if batch.Revision == receipt.Revision {
			return batch, store.acceptAnswerReceipt(ctx, id)
		}
		if state == "accepted" || batch.Revision != submission.Revision {
			return workflow.QuestionBatch{}, errors.New("o documento mudou depois do envio das respostas. Confira o cartão atual")
		}
	case !errors.Is(err, sql.ErrNoRows):
		return workflow.QuestionBatch{}, err
	}
	current, err := workflow.InspectState(store.root)
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	progress, err := store.progress(current)
	if err != nil {
		return workflow.QuestionBatch{}, err
	}
	if progress.Journey.Issue != "" || progress.Gate != "questions" || progress.GateRevision != submission.Revision {
		return workflow.QuestionBatch{}, errors.New("a revisão das perguntas mudou. Confira o cartão atual")
	}
	batch, err := workflow.SaveProjectAnswersWithReceipt(store.root, submission, func(result workflow.QuestionBatch) error {
		encoded, err := json.Marshal(answerReceipt{Submission: fingerprint, Revision: result.Revision, Document: result.Document})
		if err != nil {
			return err
		}
		if data != "" && data != string(encoded) {
			return errors.New("o resultado das respostas mudou durante a recuperação")
		}
		_, err = store.db.ExecContext(ctx, "INSERT INTO decisions VALUES(?,?,?,?,?) ON CONFLICT(id) DO NOTHING",
			id, "write-answers", result.Revision, string(encoded), "pending")
		return err
	})
	if err != nil {
		return batch, err
	}
	return batch, store.acceptAnswerReceipt(ctx, id)
}

func (store *Store) acceptAnswerReceipt(ctx context.Context, id string) error {
	_, err := store.db.ExecContext(ctx, "UPDATE decisions SET state='accepted' WHERE id=? AND state='pending'", id)
	return err
}
