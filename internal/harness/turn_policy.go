package harness

import (
	"errors"
	"fmt"

	"aidlc/internal/workflow"
)

// Preserve the receipt encoding used by decisions already recorded in projects.
type turnReceipt struct {
	Intent   *Intent
	Text     string
	Document string `json:",omitempty"`
	Unit     string `json:",omitempty"`
	Stage    string `json:",omitempty"`
}

type turnReceiptStatus struct {
	payload string
	state   string
}

// planTurn decides whether the caller may run the turn and whether it needs a receipt.
func planTurn(state workflow.State, boundary *Boundary, construction bool, intent *Intent, text string) (*turnReceipt, error) {
	if boundary != nil {
		switch boundary.Mode {
		case "closed":
			return nil, errors.New("o AI-DLC foi encerrado. Reabra o fluxo para executar outro turno")
		case "ready":
			return nil, errors.New("Inception está concluída. Encerre com artefatos ou autorize Construction")
		case "authorized", "construction":
			if !construction {
				return nil, errors.New("abra a sessão de Construction autorizada na interface")
			}
		}
	} else if construction {
		return nil, errors.New("a autorização de Construction perdeu a validade. Revise os artefatos")
	}
	if intent != nil && intent.Operation == resumeConstructionOperation {
		if !construction || intent.Gate != "construction" || intent.ID == "" || boundary == nil ||
			intent.Revision != boundary.Revision || state.Gate != "" || state.GateIssue != "" {
			return nil, errors.New("o andamento de Construction mudou. Confira a decisão atual antes de retomar")
		}
		return nil, nil
	}
	if intent != nil && intent.Operation == PrepareQuestionsOperation {
		// Construction batches are prepared by the Construction session, Inception batches by planning.
		if construction != (state.Phase == "construction") || intent.Gate != "questions" || state.Gate != "questions" || intent.ID == "" ||
			state.QuestionRecoveryRevision == "" || intent.Revision != state.QuestionRecoveryRevision {
			return nil, errors.New("a etapa de perguntas mudou. Atualize o andamento para conferir o documento atual")
		}
		return nil, nil
	}
	if intent != nil && intent.Operation == PrepareReviewOperation {
		if construction != (state.Phase == "construction") || intent.ID == "" || intent.Gate != state.Gate ||
			state.GateRecoveryRevision == "" || intent.Revision != state.GateRecoveryRevision {
			return nil, errors.New("o documento da revisão mudou. Atualize o andamento para conferir a etapa atual")
		}
		return nil, nil
	}
	if state.Gate == "" && intent == nil {
		return nil, nil
	}
	if intent == nil || intent.ID == "" || intent.Gate != state.Gate || intent.Revision == "" || intent.Revision != state.GateRevision {
		return nil, errors.New("use a ação do cartão para decidir sobre a revisão atual do AI-DLC")
	}
	switch intent.Operation {
	case "answer", resumeAnswersOperation:
		if intent.Gate != "questions" {
			return nil, errors.New("o gate atual exige revisão dos artefatos")
		}
	case "approve", "adjust":
		if intent.Gate == "questions" {
			return nil, errors.New("o gate atual exige respostas")
		}
		if intent.Gate == workflow.ConstructionPlanGate && intent.Operation == "adjust" {
			return nil, errors.New("ajuste o plano antes de autorizar sua execução")
		}
	default:
		return nil, errors.New("decisão de etapa desconhecida")
	}
	record := &turnReceipt{Intent: intent, Text: text}
	if intent.Gate == workflow.ConstructionPlanGate && intent.Operation == "approve" {
		record.Document, record.Unit = state.GateDocument, state.GateUnit
	} else if !workflow.LegacyGate(intent.Gate) && intent.Operation == "approve" {
		record.Document, record.Unit, record.Stage = state.GateDocument, state.GateUnit, state.Stage
	}
	return record, nil
}

func reserveTurnReceipt(record turnReceipt, payload string, existing *turnReceiptStatus, approvalExists bool) (bool, error) {
	if existing != nil {
		if existing.payload != payload {
			return false, errors.New("o pedido já foi utilizado para outro conteúdo")
		}
		if existing.state == "accepted" {
			return false, errors.New("a decisão já foi confirmada")
		}
		if record.Intent.Gate == workflow.ConstructionPlanGate && record.Intent.Operation == "approve" {
			return false, errors.New("o envio da aprovação deste plano já foi iniciado. Confira a auditoria e o andamento")
		}
		return false, nil
	}
	if approvalExists {
		return false, errors.New("há uma aprovação registrada para esta revisão. Retome a entrega original")
	}
	return true, nil
}

func confirmTurnReceipt(state workflow.State, intent Intent) error {
	if intent.Operation == "approve" && state.Gate == intent.Gate && state.GateRevision == intent.Revision &&
		(intent.Gate != "design" || state.VisualReview == nil || !state.VisualReview.Approved) {
		return fmt.Errorf("a aprovação foi enviada. A etapa %s ainda aguarda confirmação", state.Stage)
	}
	if (intent.Operation == "answer" || intent.Operation == resumeAnswersOperation) &&
		state.Gate == "questions" && state.GateRevision == intent.Revision {
		return errors.New("as respostas permanecem gravadas. O agente ainda não publicou a próxima revisão")
	}
	return nil
}
