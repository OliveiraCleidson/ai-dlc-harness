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
	default:
		return errors.New("decisão de etapa desconhecida")
	}
	payload, err := json.Marshal(struct {
		Intent *Intent
		Text   string
	}{intent, text})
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
	if intent == nil {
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
