package agents

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"aidlc/internal/projectupgrade"
	"aidlc/internal/workflow"
)

//go:embed update-project/SKILL.md
var upgradeSkill string

type UpgradeAnalysis struct {
	Report string `json:"report"`
}

func AnalyzeProjectUpgrade(ctx context.Context, workspace string) (UpgradeAnalysis, error) {
	return analyzeProjectUpgrade(ctx, workspace, func(ctx context.Context, folder, prompt string) (string, error) {
		return readOnlyTurn(ctx, folder, prompt, func() error { return nil })
	})
}

func analyzeProjectUpgrade(ctx context.Context, workspace string,
	run func(context.Context, string, string) (string, error)) (UpgradeAnalysis, error) {
	plan, err := projectupgrade.InspectUpgrade(ctx, workspace, "")
	if err != nil {
		return UpgradeAnalysis{}, err
	}
	if plan.Kind != projectupgrade.UpgradeReview {
		return UpgradeAnalysis{}, errors.New("o projeto não apresenta um conflito para análise")
	}
	stage, err := os.MkdirTemp("", "aidlc-upgrade-review-")
	if err != nil {
		return UpgradeAnalysis{}, err
	}
	defer os.RemoveAll(stage)
	if plan.ConflictSkill != "" {
		content, err := workflow.ReadUpgradeSkill(workspace, plan.ConflictSkill)
		if err != nil {
			return UpgradeAnalysis{}, err
		}
		if err := os.WriteFile(filepath.Join(stage, "skill-local.md"), content, 0o600); err != nil {
			return UpgradeAnalysis{}, err
		}
	}
	prompt := upgradeSkill + fmt.Sprintf(
		"\n\nEscreva em português. Formato observado %d. Formato alvo %d. Fase %s. Etapa %s. Diagnóstico %s.",
		plan.Format, plan.TargetFormat, plan.State.Phase, plan.State.Stage, plan.Issue)
	if plan.ConflictSkill != "" {
		prompt += " Leia skill-local.md, a cópia da skill personalizada. A prévia pode propor preservar a cópia e restaurar a skill oficial."
	} else if state, err := workflow.ReadProjectFile(workspace, workflow.AdoptionState); err == nil && len(state.Data) <= 64<<10 {
		if err := os.WriteFile(filepath.Join(stage, "andamento-local.md"), state.Data, 0o600); err != nil {
			return UpgradeAnalysis{}, err
		}
		prompt += " Confira andamento-local.md, a cópia do estado existente."
	}
	report, err := run(ctx, stage, prompt)
	return UpgradeAnalysis{Report: report}, err
}
