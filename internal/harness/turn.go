package harness

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"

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
	if boundary := progress.Boundary; boundary != nil {
		switch boundary.Mode {
		case "closed":
			return errors.New("o AI-DLC foi encerrado. Reabra o fluxo para executar outro turno")
		case "ready":
			return errors.New("Inception está concluída. Encerre com artefatos ou autorize Construction")
		case "authorized", "construction":
			if !construction {
				return errors.New("abra a sessão de Construction autorizada na interface")
			}
		}
	} else if construction {
		return errors.New("a autorização de Construction perdeu a validade. Revise os artefatos")
	}
	if intent != nil && intent.Operation == resumeConstructionOperation {
		if !construction || intent.Gate != "construction" || intent.ID == "" || progress.Boundary == nil ||
			intent.Revision != progress.Boundary.Revision || state.Gate != "" || state.GateIssue != "" {
			return errors.New("o andamento de Construction mudou. Confira a decisão atual antes de retomar")
		}
		return nil
	}
	if intent != nil && intent.Operation == PrepareQuestionsOperation {
		if construction || intent.Gate != "questions" || state.Gate != "questions" || intent.ID == "" ||
			state.QuestionRecoveryRevision == "" || intent.Revision != state.QuestionRecoveryRevision {
			return errors.New("a etapa de perguntas mudou. Atualize o andamento para conferir o documento atual")
		}
		return nil
	}
	if state.Gate == "" && intent == nil {
		return nil
	}
	if intent == nil || intent.ID == "" || intent.Gate != state.Gate || intent.Revision == "" || intent.Revision != state.GateRevision {
		return errors.New("use a ação do cartão para decidir sobre a revisão atual do AI-DLC")
	}
	switch intent.Operation {
	case "answer":
		if intent.Gate != "questions" {
			return errors.New("o gate atual exige revisão dos artefatos")
		}
	case "approve", "adjust":
		if intent.Gate == "questions" {
			return errors.New("o gate atual exige respostas")
		}
		if intent.Gate == workflow.ConstructionPlanGate && intent.Operation == "adjust" {
			return errors.New("ajuste o plano antes de autorizar sua execução")
		}
	default:
		return errors.New("decisão de etapa desconhecida")
	}
	record := struct {
		Intent   *Intent
		Text     string
		Document string `json:",omitempty"`
		Unit     string `json:",omitempty"`
	}{Intent: intent, Text: text}
	if intent.Gate == workflow.ConstructionPlanGate && intent.Operation == "approve" {
		record.Document, record.Unit = state.GateDocument, state.GateUnit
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
	if err == nil {
		if stored != string(payload) {
			return errors.New("o pedido já foi utilizado para outro conteúdo")
		}
		if status == "accepted" {
			return errors.New("a decisão já foi confirmada")
		}
		if intent.Gate == workflow.ConstructionPlanGate && intent.Operation == "approve" {
			return errors.New("o envio da aprovação deste plano já foi iniciado. Confira a auditoria e o andamento")
		}
		return nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if intent.Operation == "approve" {
		err = tx.QueryRowContext(ctx, "SELECT id FROM decisions WHERE kind=? AND revision=? AND state IN ('pending','accepted')",
			"approve-"+intent.Gate, intent.Revision).Scan(&stored)
		if err == nil {
			return errors.New("há uma aprovação registrada para esta revisão. Retome a entrega original")
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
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
	if intent.Operation == "approve" && state.Gate == intent.Gate && state.GateRevision == intent.Revision &&
		(intent.Gate != "design" || state.VisualReview == nil || !state.VisualReview.Approved) {
		return fmt.Errorf("a aprovação foi enviada. A etapa %s ainda aguarda confirmação", state.Stage)
	}
	_, err = store.db.Exec("UPDATE decisions SET state='accepted' WHERE id=? AND state='pending'", intent.ID)
	return err
}
