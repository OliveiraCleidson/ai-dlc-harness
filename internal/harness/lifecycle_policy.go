package harness

import (
	"errors"
	"fmt"
	"net/url"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

type lifecycleChange string

const (
	lifecycleUnchanged lifecycleChange = ""
	lifecycleExit      lifecycleChange = "closed"
	lifecycleAuthorize lifecycleChange = "authorized"
	lifecycleReopen    lifecycleChange = "reopened"
)

func planLifecycleDecision(boundary *Boundary, decision Decision, payload string, previous *string) (lifecycleChange, error) {
	if previous != nil {
		if *previous != payload {
			return lifecycleUnchanged, errors.New("este pedido já foi usado para outra decisão")
		}
		return lifecycleUnchanged, nil
	}
	if boundary == nil || boundary.Revision != decision.Revision {
		return lifecycleUnchanged, errors.New("o pacote de Inception mudou. Revise o andamento antes de decidir")
	}
	switch {
	case decision.Action == "exit" && (boundary.Mode == "ready" || boundary.Mode == "authorized" || boundary.Mode == "construction"):
		return lifecycleExit, nil
	case decision.Action == "authorize" && boundary.Mode == "ready":
		return lifecycleAuthorize, nil
	case decision.Action == "reopen" && boundary.Mode == "closed":
		return lifecycleReopen, nil
	default:
		return lifecycleUnchanged, errors.New("a decisão não está disponível para o estado atual do AI-DLC")
	}
}

func projectBoundary(state workflow.State, current, closed *Boundary, mode, revision string, started bool) *Boundary {
	if closed != nil {
		record := *closed
		record.Mode = "closed"
		return &record
	}
	// Any stop inside Construction keeps the authorization. Eligibility already
	// excludes stops outside it.
	if mode == "authorized" && current != nil && current.Revision == revision {
		record := *current
		record.Mode = "authorized"
		if started {
			record.Mode = "construction"
		}
		return &record
	}
	return current
}

func boundaryEligible(state workflow.State) bool {
	continuing := state.Phase == "construction" || state.Phase == "operations"
	if !state.Vision || !state.Environment || state.Stale || (state.Gate != "" && !continuing) {
		return false
	}
	status := strings.ToLower(strings.TrimSpace(state.Status))
	if !continuing && (state.Phase != "inception" || state.PhaseOutcomes["inception"] != "complete" ||
		(status != "ready for handoff" && status != "inception approved")) {
		return false
	}
	return true
}

func buildBoundary(state workflow.State, files map[string][]byte) (*Boundary, error) {
	continuing := state.Phase == "construction" || state.Phase == "operations"
	if _, hasPlan := files[planPath]; !hasPlan && !continuing {
		return nil, nil
	}
	if state.VisualReview != nil && !state.VisualReview.Approved && !continuing {
		return nil, nil
	}
	revision, err := fileRevision(files)
	if err != nil {
		return nil, err
	}
	return &Boundary{Mode: "ready", Stage: state.Stage, Revision: revision, Files: artifactList(files)}, nil
}

func renderHandoff(boundary Boundary, state workflow.State, now time.Time) []byte {
	var report strings.Builder
	report.WriteString("# Handoff do AI-DLC\n\n")
	fmt.Fprintf(&report, "- Situação: execução encerrada pela pessoa\n- Fase: %s\n- Última etapa registrada: %s\n- Revisão: `%s`\n- Registro: %s\n\n",
		state.Phase, state.Stage, boundary.Revision, now.UTC().Format(time.RFC3339))
	report.WriteString("## Artefatos da entrega\n\n")
	for _, item := range boundary.Files {
		link := strings.TrimPrefix(item.Path, "aidlc-docs/")
		if link == item.Path {
			link = "../" + link
		}
		fmt.Fprintf(&report, "- [%s](%s)\n", item.Title, (&url.URL{Path: link}).EscapedPath())
	}
	report.WriteString("\n## Decisões e continuidade\n\n- Consulte o [registro de andamento](aidlc-state.md) e a [auditoria](audit.md) para ver decisões e pendências.\n")
	report.WriteString("- Para continuar, reabra a execução no app, confira os artefatos e autorize Construction.\n")
	return []byte(report.String())
}
