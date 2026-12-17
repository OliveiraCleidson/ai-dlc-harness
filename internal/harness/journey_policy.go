package harness

import (
	"errors"
	"strings"

	"aidlc/internal/workflow"
)

func planPreparation(step string, state workflow.State, checkpoint journeyCheckpoint, revision string, decision Decision) (string, error) {
	if !state.Installed || state.Stale || state.Phase != "preparation" || state.SourceRevision != checkpoint.StateDigest {
		return "", errors.New("o projeto já possui andamento ou recursos pendentes. Confira a etapa atual")
	}
	if decision.Action == "start-preparation" && step == "" && decision.Revision == "initial" {
		return journeyPreparation, nil
	}
	if decision.Action == "confirm-preparation" && (step == journeyPreparation || step == journeyFirstQuestions) &&
		revision != "" && decision.Revision == revision {
		return journeyFirstQuestions, nil
	}
	return "", errors.New("a revisão da visão e do ambiente técnico mudou. Confira os arquivos atuais antes de iniciar Inception")
}

func planJourneyPublication(step string, before, after workflow.State, intent *Intent) (string, error) {
	if intent != nil && intent.Operation == PrepareReviewOperation &&
		(after.Phase != before.Phase || after.Stage != before.Stage || after.Gate != before.Gate) {
		return "", errors.New("a preparação do documento precisa continuar na mesma etapa. Confira o andamento no chat")
	}
	if intent != nil && (intent.Operation == "answer" || intent.Operation == resumeAnswersOperation) &&
		after.Gate == "questions" && after.GateRevision == before.GateRevision {
		return "", errors.New("as respostas permanecem gravadas. O agente ainda não publicou a próxima revisão")
	}
	switch step {
	case journeyPreparation:
		if after.Phase == "preparation" {
			return step, nil
		}
	case journeyFirstQuestions:
		if after.Phase == "inception" && strings.HasPrefix(strings.ToLower(after.Stage), "requirements analysis") {
			if after.Gate == "questions" && after.GateRevision != "" {
				return step, nil
			}
			if after.Gate == "review" && after.GateRevision != "" && intent != nil && (intent.Operation == "answer" || intent.Operation == resumeAnswersOperation) &&
				intent.Revision == before.GateRevision {
				return journeyInception, nil
			}
		}
	case journeyInception:
		if boundaryEligible(after) && !boundaryEligible(before) &&
			(intent == nil || intent.Operation != "approve" || (before.Gate != "plan" && before.Gate != "design" && before.Gate != "units")) {
			return "", errors.New("conclua uma revisão de Inception antes de disponibilizar a entrega")
		}
		if after.Phase == "inception" && (before.Gate == "" || before.Gate == after.Gate && before.Stage == after.Stage ||
			intent != nil && (intent.Operation == "approve" || intent.Operation == "answer" || intent.Operation == resumeAnswersOperation) && intent.Revision == before.GateRevision) {
			return step, nil
		}
	}
	return "", errors.New("a publicação não corresponde à próxima transição permitida. Confira a etapa e a revisão atuais no chat")
}

func journeyAction(progress Progress) string {
	switch {
	case progress.Journey.Issue != "":
		return "reconcile"
	case progress.Journey.Step == journeyPreparation && progress.Journey.PreparationRevision != "":
		return "confirm-preparation"
	case progress.Journey.Step == journeyPreparation:
		return "prepare"
	case progress.Boundary != nil && progress.Boundary.Mode == "closed":
		return "reopen"
	case progress.Boundary != nil && progress.Boundary.Mode == "ready":
		return "authorize-or-exit"
	case progress.Gate == "questions" && progress.QuestionRecoveryRevision != "":
		return "prepare-questions"
	case progress.Gate == "questions" && progress.Journey.AnswerDelivery != "":
		return "continue-with-answers"
	case progress.Gate == "questions":
		return "answer-questions"
	case progress.Gate != "":
		return "review"
	case progress.PhaseOutcomes["operations"] == "complete":
		return "exit"
	case progress.Boundary != nil && progress.Boundary.Mode == "authorized":
		return "resume-construction"
	default:
		return "resume"
	}
}

var phaseOrder = map[string]int{"": 0, "preparation": 0, "inception": 1, "construction": 2, "operations": 3}

// planAcceptProgress decides whether the person may accept a state file that
// diverges from the confirmed checkpoint. It never changes files.
func planAcceptProgress(step string, checkpoint journeyCheckpoint, state workflow.State, authorized bool) error {
	if state.Stale || state.Phase == "unknown" {
		return errors.New("o andamento atual não pode ser lido. Corrija aidlc-docs/aidlc-state.md antes de aceitar")
	}
	if step != journeyInception && state.Phase != "preparation" {
		return errors.New("a Preparação continua pelo fluxo do aplicativo. Remova o andamento criado fora dele para continuar")
	}
	before, after := phaseOrder[checkpoint.Phase], phaseOrder[state.Phase]
	if after < before {
		return errors.New("o andamento atual volta a uma fase anterior à confirmada. Restaure o arquivo de estado para continuar")
	}
	if after >= phaseOrder["construction"] && before < phaseOrder["construction"] && !authorized {
		return errors.New("o andamento atual entra em Construction sem autorização. Restaure o arquivo de estado e autorize pelo aplicativo")
	}
	if state.Phase == "operations" && checkpoint.Phase == "construction" && state.PhaseOutcomes["construction"] != "complete" {
		return errors.New("o andamento atual entra em Operations antes de concluir Construction")
	}
	return nil
}

// reconcileRevision identifies the divergence shown to the person.
func reconcileRevision(checkpoint journeyCheckpoint, state workflow.State) string {
	if state.SourceRevision == checkpoint.StateDigest {
		return ""
	}
	return revisionOf([]byte("accept-progress\x00" + checkpoint.StateDigest + "\x00" + state.SourceRevision))
}
