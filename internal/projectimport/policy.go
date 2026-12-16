package projectimport

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"

	"aidlc/internal/workflow"
)

func classifyPlan(plan Plan, adoption workflow.Adoption) Plan {
	plan.State, plan.Candidates, plan.Issue = adoption.State, adoption.Candidates, adoption.Issue
	if adoption.Candidates == nil {
		plan.Candidates = []workflow.StateCandidate{}
	}
	recognized := false
	for _, file := range plan.Evidence {
		if file.Path == workflow.AdoptionState || strings.HasPrefix(file.Path, "aidlc-docs/") ||
			strings.HasPrefix(file.Path, ".aidlc/") || file.Path == "aidlc-state.md" {
			recognized = true
			break
		}
	}
	switch {
	case adoption.Issue != "":
		plan.Kind = "ambiguous"
	case !recognized && adoption.State.Installed:
		plan.Kind = "compatible"
	case !recognized:
		plan.Kind = "plain"
	case adoption.State.Stale || adoption.State.Phase == "preparation" && !adoption.State.Installed:
		plan.Kind = "ambiguous"
		plan.Issue = "O andamento precisa de um documento de estado AI-DLC reconhecido."
	case len(adoption.Changes) == 0:
		plan.Kind = "compatible"
	default:
		plan.Kind = "adopt"
		plan.Changes = adoption.Changes
	}
	return plan
}

func planFingerprint(plan Plan) (string, error) {
	plan.Fingerprint = ""
	signature, err := json.Marshal(plan)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", sha256.Sum256(signature)), nil
}

func validatePreview(current Plan, request Request, replacing bool) error {
	if current.Fingerprint != request.Fingerprint {
		return errors.New("a pasta mudou depois da prévia. Atualize a inspeção antes de importar")
	}
	if current.Kind != "adopt" && !(replacing && current.Kind == "compatible") {
		return errors.New("a pasta precisa de uma prévia de adaptação pronta para confirmação")
	}
	return nil
}

func validateStrategy(plan Plan, request Request) error {
	if plan.Git == nil {
		if request.Strategy != "local" || request.Branch != "" {
			return errors.New("selecione a adaptação local para esta pasta")
		}
		return nil
	}
	git := *plan.Git
	if git.Busy {
		return errors.New("conclua a operação Git em andamento antes de importar")
	}
	switch request.Strategy {
	case "branch":
		if git.Head == "" || len(git.Dirty) > 0 {
			return errors.New("a branch nova exige um commit base e um checkout limpo")
		}
		if request.Branch == "" || strings.HasPrefix(request.Branch, "-") || strings.HasPrefix(request.Branch, "@") {
			return errors.New("informe um nome de branch válido")
		}
	case "current":
		if git.Branch == "" || request.Branch != "" {
			return errors.New("escolha uma branch para importar a partir do commit destacado")
		}
		if len(git.Conflicts) != 0 {
			return errors.New("há alterações locais nos destinos da adaptação. Confira esses arquivos antes de continuar")
		}
	default:
		return errors.New("confirme como a importação deve usar o Git")
	}
	return nil
}

func validateResume(receipt Receipt, current Plan, applied []string) error {
	if current.Kind != "adopt" && current.Kind != "compatible" {
		return fmt.Errorf("a pasta precisa de nova revisão: %s", current.Issue)
	}
	if current.Folder != receipt.Plan.Folder || current.Mapping != receipt.Plan.Mapping {
		return errors.New("a pasta ou o mapeamento mudou e precisa de uma nova revisão")
	}
	before, after := receipt.Plan.Git, current.Git
	if before == nil && after != nil || before != nil && after == nil {
		return errors.New("o contexto Git mudou durante a importação")
	}
	if before != nil {
		if after.Root != before.Root || after.Head != before.Head || after.Busy ||
			(after.Branch != before.Branch && (receipt.Request.Strategy != "branch" || after.Branch != receipt.Request.Branch)) ||
			(receipt.Branch != "" && after.Branch != receipt.Branch) {
			return errors.New("a branch ou o commit base mudou durante a importação")
		}
		allowed := make(map[string]bool)
		for _, name := range applied {
			rel, _ := filepath.Rel(after.Root, filepath.Join(current.Folder, filepath.FromSlash(name)))
			allowed[filepath.ToSlash(rel)] = true
		}
		dirty := dirtyPaths(after.Dirty)
		dirty = slices.DeleteFunc(dirty, func(name string) bool { return allowed[name] })
		if !slices.Equal(dirty, dirtyPaths(before.Dirty)) {
			return errors.New("as alterações locais do Git mudaram durante a importação")
		}
	}
	snapshot := make(map[string]string)
	for _, item := range receipt.Plan.Evidence {
		snapshot[item.Path] = item.Digest
	}
	for _, change := range receipt.Plan.Changes {
		if change.Path == workflow.AdoptionState && slices.Contains(applied, change.Path) {
			snapshot[change.Path] = change.After
		}
	}
	if len(snapshot) != len(current.Evidence) {
		return errors.New("as evidências do projeto mudaram durante a importação")
	}
	for _, item := range current.Evidence {
		if snapshot[item.Path] != item.Digest {
			return fmt.Errorf("o documento %s mudou durante a importação", item.Path)
		}
	}
	approved := make(map[string]workflow.AdoptionFile, len(receipt.Plan.Changes))
	for _, change := range receipt.Plan.Changes {
		approved[change.Path] = change
	}
	for _, change := range current.Changes {
		expected, ok := approved[change.Path]
		if !ok || expected.Before != change.Before || expected.After != change.After {
			return fmt.Errorf("a adaptação de %s mudou após a confirmação", change.Path)
		}
	}
	if len(applied)+len(current.Changes) != len(receipt.Plan.Changes) {
		return errors.New("um destino confirmado mudou durante a adaptação")
	}
	return nil
}
