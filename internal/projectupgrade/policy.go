package projectupgrade

import (
	"errors"
	"slices"

	"aidlc/internal/workflow"
)

type UpgradeKind string

const (
	UpgradePlain      UpgradeKind = "plain"
	UpgradeCompatible UpgradeKind = "compatible"
	UpgradeResources  UpgradeKind = "resources"
	UpgradeFormat     UpgradeKind = "format"
	UpgradeReview     UpgradeKind = "review"
	UpgradeFuture     UpgradeKind = "future"
	UpgradeRecovery   UpgradeKind = "recovery"
)

type FormatMigration struct {
	ID          string `json:"id"`
	From        int    `json:"from"`
	To          int    `json:"to"`
	Description string `json:"description"`
}

var formatMigrations = []FormatMigration{
	{"001-durable-journey", 1, 2, "Registrar o andamento no formato que permite retomar a jornada."},
}

func migrationPath(from, to int, catalogue []FormatMigration) ([]FormatMigration, error) {
	if from < 1 || from > to {
		return nil, errors.New("a versão de origem não é suportada")
	}
	result := []FormatMigration{}
	for from < to {
		index := slices.IndexFunc(catalogue, func(step FormatMigration) bool { return step.From == from })
		if index < 0 {
			return nil, errors.New("esta versão precisa de uma migração que o build não possui")
		}
		step := catalogue[index]
		if step.To != from+1 || step.ID == "" || step.Description == "" ||
			slices.ContainsFunc(catalogue[index+1:], func(candidate FormatMigration) bool {
				return candidate.From == step.From || candidate.ID == step.ID
			}) {
			return nil, errors.New("o catálogo de migrações tem uma transição inválida ou duplicada")
		}
		result = append(result, step)
		from = step.To
	}
	return result, nil
}

func classifyUpgrade(format int, state workflow.State, recognized, reconcile bool, changes int) UpgradeKind {
	switch {
	case format > workflow.CurrentProjectFormat:
		return UpgradeFuture
	case !recognized:
		return UpgradePlain
	case state.Stale || state.Phase == "preparation" && !state.Installed && state.ResourceIssue == "" ||
		state.Phase != "preparation" && (!state.Vision || !state.Environment):
		return UpgradeReview
	case format != workflow.CurrentProjectFormat || reconcile:
		return UpgradeFormat
	case changes != 0:
		return UpgradeResources
	default:
		return UpgradeCompatible
	}
}
