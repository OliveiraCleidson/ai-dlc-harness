package projectupgrade

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"

	"aidlc/internal/harness"
	"aidlc/internal/projectimport"
	"aidlc/internal/projectlock"
	"aidlc/internal/workflow"
)

type Request = projectimport.Request

type UpgradePlan struct {
	Folder        string                   `json:"folder"`
	Kind          UpgradeKind              `json:"kind"`
	Format        int                      `json:"format"`
	TargetFormat  int                      `json:"targetFormat"`
	State         workflow.State           `json:"state"`
	Durable       bool                     `json:"durable"`
	Steps         []FormatMigration        `json:"steps"`
	Changes       []workflow.AdoptionFile  `json:"changes"`
	Evidence      []projectimport.Evidence `json:"evidence,omitempty"`
	Database      string                   `json:"databaseRevision,omitempty"`
	Git           *projectimport.Git       `json:"git,omitempty"`
	Issue         string                   `json:"issue,omitempty"`
	Fingerprint   string                   `json:"fingerprint,omitempty"`
	Recovery      *Request                 `json:"recovery,omitempty"`
	PreserveSkill string                   `json:"preserveSkill,omitempty"`
	ConflictSkill string                   `json:"conflictSkill,omitempty"`
}

type upgradeJournal struct {
	Plan    UpgradePlan           `json:"plan"`
	Request Request               `json:"request"`
	Record  harness.UpgradeRecord `json:"record"`
}

func InspectUpgrade(ctx context.Context, workspace, preserveSkill string) (UpgradePlan, error) {
	workspace, err := filepath.EvalSymlinks(workspace)
	if err != nil {
		return UpgradePlan{}, err
	}
	workspace, err = filepath.Abs(workspace)
	if err != nil {
		return UpgradePlan{}, err
	}
	plan := UpgradePlan{Folder: workspace, TargetFormat: workflow.CurrentProjectFormat,
		Steps: []FormatMigration{}, Changes: []workflow.AdoptionFile{}}
	format, err := workflow.ReadProjectFormat(workspace)
	if err != nil {
		plan.Kind, plan.Issue = UpgradeReview, err.Error()
		return plan, nil
	}
	plan.Format = format.Version
	if format.Version > workflow.CurrentProjectFormat {
		plan.Kind = UpgradeFuture
		plan.Issue = fmt.Sprintf("Este projeto usa o formato %d. Atualize o app para continuar o AI-DLC.", format.Version)
		return plan, nil
	}
	pending, err := readUpgradeJournal(workspace)
	if err != nil {
		plan.Kind, plan.Issue = UpgradeReview, err.Error()
		return plan, nil
	}
	if pending != nil {
		plan = pending.Plan
		plan.Kind, plan.Recovery = UpgradeRecovery, &pending.Request
		return plan, nil
	}
	return inspectUpgrade(ctx, plan, preserveSkill)
}

func inspectUpgrade(ctx context.Context, plan UpgradePlan, preserveSkill string) (UpgradePlan, error) {
	folder := plan.Folder
	state, err := workflow.InspectState(folder)
	plan.State = state
	if err != nil {
		plan.Kind, plan.Issue = UpgradeReview, err.Error()
		return plan, nil
	}
	resources, resourceErr := workflow.PlanUpgradeResources(folder, preserveSkill)
	if resourceErr != nil {
		plan.Kind, plan.Issue = UpgradeReview, resourceErr.Error()
		plan.ConflictSkill = workflow.UpgradeSkillConflict(resourceErr)
		return plan, nil
	}
	root, err := os.OpenRoot(folder)
	if err != nil {
		return plan, err
	}
	defer root.Close()
	_, dbErr := root.Lstat(".aidlc-interface/workflow.sqlite3")
	_, docsErr := root.Lstat("aidlc-docs")
	_, alternateErr := root.Lstat("aidlc-state.md")
	_, externalErr := root.Lstat(".aidlc/aidlc-state.md")
	recognized := plan.Format != 0 || state.Installed || state.ResourceIssue != "" || state.SourceRevision != "" ||
		docsErr == nil || alternateErr == nil || externalErr == nil
	if (alternateErr == nil || externalErr == nil) && state.SourceRevision == "" {
		plan.Kind, plan.Issue = UpgradeReview, "Abra esta pasta pela importação e confira o arquivo de andamento encontrado."
		return plan, nil
	}
	reconcile := state.Phase != "preparation" && errors.Is(dbErr, fs.ErrNotExist)
	plan.Kind = classifyUpgrade(plan.Format, state, recognized, reconcile, len(resources))
	if plan.Kind == UpgradePlain || plan.Kind == UpgradeCompatible {
		return plan, nil
	}
	if plan.Kind == UpgradeReview {
		plan.Issue = "Confira o andamento antes de registrar uma versão para este projeto."
		if state.Phase != "preparation" && (!state.Vision || !state.Environment) {
			plan.Issue = "A visão e o ambiente técnico precisam estar disponíveis para retomar esta etapa."
		}
		return plan, nil
	}
	plan.PreserveSkill = preserveSkill
	snapshot, err := harness.InspectUpgradeState(folder)
	if err != nil {
		plan.Kind, plan.Issue = UpgradeReview, err.Error()
		return plan, nil
	}
	plan.Database, plan.Durable = snapshot.Fingerprint, snapshot.Durable
	if snapshot.Pending || snapshot.Durable && snapshot.Source != state.SourceRevision {
		plan.Kind, plan.Issue = UpgradeReview, "Reconcilie o andamento e as publicações pendentes antes de atualizar."
		return plan, nil
	}
	if plan.Kind == UpgradeFormat {
		start := plan.Format
		if start == 0 && plan.Durable {
			start = workflow.CurrentProjectFormat
		} else if start == 0 {
			start = 1
		}
		plan.Steps, err = migrationPath(start, plan.TargetFormat, formatMigrations)
		if err != nil {
			plan.Kind, plan.Issue = UpgradeReview, err.Error()
			return plan, nil
		}
	}
	plan.Evidence, err = projectimport.CollectEvidence(ctx, root)
	if err != nil {
		return plan, err
	}
	plan.Changes = upgradeChanges(root, plan.Format, resources)
	plan.Git, err = inspectUpgradeGit(ctx, folder, projectimport.ChangePaths(plan.Changes))
	if err != nil {
		plan.Kind, plan.Issue = UpgradeReview, err.Error()
		return plan, nil
	}
	data, err := json.Marshal(plan)
	plan.Fingerprint = projectimport.ScopeID(string(data))
	return plan, err
}

func upgradeChanges(root *os.Root, current int, resources []workflow.AdoptionFile) []workflow.AdoptionFile {
	changes := slices.Clone(resources)
	if current != workflow.CurrentProjectFormat {
		manifest, _ := root.ReadFile(workflow.ProjectManifest)
		changes = append(changes, workflow.ProjectManifestChange(manifest))
	}
	return changes
}

func inspectUpgradeGit(ctx context.Context, folder string, paths []string) (*projectimport.Git, error) {
	return projectimport.InspectChangeGit(ctx, folder, paths, "atualizar")
}

func readUpgradeJournal(folder string) (*upgradeJournal, error) {
	root, err := os.OpenRoot(folder)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	if info, err := root.Lstat(".aidlc-interface"); errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	} else if err != nil || !info.IsDir() {
		return nil, errors.New("a pasta de controle do projeto é inválida")
	}
	info, err := root.Lstat(workflow.UpgradeJournal)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > 2<<20 {
		return nil, errors.New("o registro de atualização é inválido")
	}
	file, err := root.Open(workflow.UpgradeJournal)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	var journal upgradeJournal
	if err := json.NewDecoder(io.LimitReader(file, 2<<20)).Decode(&journal); err != nil {
		return nil, err
	}
	if journal.Plan.Folder != folder || journal.Request.ID == "" || journal.Record.ID != journal.Request.ID ||
		journal.Request.Fingerprint == "" || journal.Record.Fingerprint != journal.Request.Fingerprint {
		return nil, errors.New("a atualização pendente pertence a outra pasta ou confirmação")
	}
	return &journal, nil
}

func ApplyUpgrade(ctx context.Context, workspace string, request Request, preserveSkill, build string) (harness.UpgradeRecord, error) {
	if request.ID == "" || len(request.ID) > 96 || request.Fingerprint == "" {
		return harness.UpgradeRecord{}, errors.New("confirme a prévia de atualização antes de continuar")
	}
	initial, err := InspectUpgrade(ctx, workspace, preserveSkill)
	if err != nil {
		return harness.UpgradeRecord{}, err
	}
	if initial.Kind == UpgradeFuture || initial.Kind == UpgradeReview {
		return harness.UpgradeRecord{}, errors.New(initial.Issue)
	}
	// Validate the pre-lock snapshot first. The lease may create its own local SQLite file.
	if initial.Recovery == nil && initial.Kind != UpgradeCompatible && initial.Fingerprint != request.Fingerprint {
		return harness.UpgradeRecord{}, errors.New("o projeto mudou depois da prévia. Confira a atualização novamente")
	}
	folder := initial.Folder
	release, err := projectlock.Acquire(ctx, folder)
	if err != nil {
		return harness.UpgradeRecord{}, err
	}
	defer release()
	format, err := workflow.ReadProjectFormat(folder)
	if err != nil || format.Version > workflow.CurrentProjectFormat {
		return harness.UpgradeRecord{}, errors.New("o manifesto mudou. Confira a versão do projeto antes de atualizar")
	}
	journal, err := readUpgradeJournal(folder)
	if err != nil {
		return harness.UpgradeRecord{}, err
	}
	if journal != nil && journal.Request == request {
		if err := harness.RecoverUpgradeDatabase(ctx, folder); err != nil {
			return harness.UpgradeRecord{}, err
		}
	}
	if previous, err := harness.UpgradeReceipt(folder, request.ID); err != nil || previous != nil {
		if previous != nil && previous.Fingerprint == request.Fingerprint {
			if journal != nil && journal.Request.ID == request.ID {
				err = finishUpgradeJournal(folder)
			}
			return *previous, err
		}
		if err == nil {
			err = errors.New("esta confirmação pertence a outra atualização")
		}
		return harness.UpgradeRecord{}, err
	}
	if journal == nil {
		plan, err := InspectUpgrade(ctx, folder, preserveSkill)
		if err != nil {
			return harness.UpgradeRecord{}, err
		}
		if plan.Fingerprint != request.Fingerprint || plan.Kind != UpgradeFormat && plan.Kind != UpgradeResources {
			return harness.UpgradeRecord{}, errors.New("a prévia não corresponde mais ao projeto. Confira novamente antes de atualizar")
		}
		if err := projectimport.ValidateGitChoice(ctx, plan.Git, request); err != nil {
			return harness.UpgradeRecord{}, err
		}
		journal, err = reserveUpgrade(ctx, plan, request, build)
		if err != nil {
			return harness.UpgradeRecord{}, err
		}
	} else if journal.Request != request {
		return harness.UpgradeRecord{}, errors.New("retome a atualização que já foi confirmada")
	}
	return publishUpgrade(ctx, *journal)
}

func finishUpgradeJournal(folder string) error {
	root, err := os.OpenRoot(folder)
	if err != nil {
		return err
	}
	defer root.Close()
	return root.Remove(workflow.UpgradeJournal)
}
