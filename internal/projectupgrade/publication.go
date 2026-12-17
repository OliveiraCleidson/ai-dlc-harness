package projectupgrade

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"aidlc/internal/harness"
	"aidlc/internal/projectimport"
	"aidlc/internal/workflow"
)

func reserveUpgrade(ctx context.Context, plan UpgradePlan, request Request, build string) (*upgradeJournal, error) {
	base, err := projectimport.ReceiptFolder(plan.Folder)
	if err != nil {
		return nil, err
	}
	base = filepath.Join(filepath.Dir(filepath.Dir(base)), "upgrades", projectimport.ScopeID(plan.Folder))
	if err := os.MkdirAll(base, 0o700); err != nil {
		return nil, err
	}
	backup, err := os.MkdirTemp(base, "before-")
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(plan.Folder)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	for _, change := range plan.Changes {
		if change.Before == "" {
			continue
		}
		old, err := root.ReadFile(change.Path)
		if err != nil || projectimport.ScopeID(string(old)) != change.Before {
			return nil, fmt.Errorf("o arquivo %s mudou depois da prévia", change.Path)
		}
		destination := filepath.Join(backup, "files", filepath.FromSlash(change.Path))
		if err := os.MkdirAll(filepath.Dir(destination), 0o700); err != nil {
			return nil, err
		}
		if err := os.WriteFile(destination, old, 0o600); err != nil {
			return nil, err
		}
	}
	if err := harness.BackupUpgradeDatabase(ctx, plan.Folder, filepath.Join(backup, "workflow.sqlite3")); err != nil {
		return nil, err
	}
	if err := projectimport.PersistReceipt(backup, "plan.json", plan); err != nil {
		return nil, err
	}
	record := harness.UpgradeRecord{ID: request.ID, Fingerprint: request.Fingerprint, From: plan.Format,
		To: plan.TargetFormat, Backup: backup, Build: build}
	journal := &upgradeJournal{Plan: plan, Request: request, Record: record}
	return journal, projectimport.PersistReceipt(filepath.Dir(filepath.Join(plan.Folder, workflow.UpgradeJournal)),
		filepath.Base(workflow.UpgradeJournal), journal)
}

func publishUpgrade(ctx context.Context, journal upgradeJournal) (harness.UpgradeRecord, error) {
	plan, request, record := journal.Plan, journal.Request, journal.Record
	git, err := inspectUpgradeGit(ctx, plan.Folder, nil)
	if err != nil {
		return record, err
	}
	if !upgradeGitMatches(plan, git, request) {
		return record, errors.New("a branch ou o commit base mudou durante a atualização")
	}
	snapshot, err := harness.InspectUpgradeState(plan.Folder)
	if err != nil || snapshot.Fingerprint != plan.Database {
		return record, errors.New("as decisões locais mudaram durante a atualização")
	}
	root, err := os.OpenRoot(plan.Folder)
	if err != nil {
		return record, err
	}
	defer root.Close()
	evidence, err := projectimport.CollectEvidence(ctx, root)
	if err != nil || !slices.Equal(evidence, plan.Evidence) {
		return record, errors.New("os artefatos ou o andamento mudaram durante a atualização")
	}
	format, err := workflow.ReadProjectFormat(plan.Folder)
	if err != nil {
		return record, err
	}
	resourceChanges, err := workflow.PlanUpgradeResources(plan.Folder, plan.PreserveSkill)
	if err != nil {
		return record, err
	}
	remaining := upgradeChanges(root, format.Version, resourceChanges)
	executing, err := validateUpgradeEffects(root, plan.Changes, remaining)
	if err != nil {
		return record, err
	}
	if request.Strategy == "branch" && git.Branch != request.Branch {
		if err := projectimport.CreateConfirmedBranch(ctx, *git, request.Branch); err != nil {
			return record, err
		}
	}
	if err := workflow.PublishAdoption(plan.Folder, executing); err != nil {
		return record, err
	}
	verified, err := workflow.ReadProjectFormat(plan.Folder)
	if err != nil || verified.Version != plan.TargetFormat {
		return record, errors.New("não foi possível confirmar o novo formato do projeto")
	}
	for _, change := range plan.Changes {
		got, err := projectimport.FileDigest(root, change.Path)
		if err != nil || got != change.After {
			return record, fmt.Errorf("a atualização de %s ficou pendente", change.Path)
		}
	}
	evidence, err = projectimport.CollectEvidence(ctx, root)
	if err != nil || !slices.Equal(evidence, plan.Evidence) {
		return record, errors.New("os artefatos mudaram antes de concluir a atualização")
	}
	saved, err := harness.CompleteProjectUpgrade(ctx, plan.Folder, record)
	if err != nil {
		return record, err
	}
	return saved, finishUpgradeJournal(plan.Folder)
}

func validateUpgradeEffects(root *os.Root, approved, remaining []workflow.AdoptionFile) ([]workflow.AdoptionFile, error) {
	result := make([]workflow.AdoptionFile, 0, len(remaining))
	for _, change := range remaining {
		if !slices.ContainsFunc(approved, func(item workflow.AdoptionFile) bool {
			return change.Path == item.Path && change.Before == item.Before && change.After == item.After
		}) {
			return nil, fmt.Errorf("a atualização de %s mudou depois da prévia", change.Path)
		}
	}
	for _, change := range approved {
		if !filepath.IsLocal(change.Path) || !strings.HasPrefix(change.Path, ".aidlc/") && !strings.HasPrefix(change.Path, ".aidlc-interface/") {
			return nil, errors.New("a atualização contém um caminho fora do escopo")
		}
		actual, err := projectimport.FileDigest(root, change.Path)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
		if actual == change.After {
			continue
		}
		index := slices.IndexFunc(remaining, func(item workflow.AdoptionFile) bool { return item.Path == change.Path })
		if index < 0 || actual != change.Before {
			return nil, fmt.Errorf("o arquivo %s mudou. Preserve a edição e confira a atualização", change.Path)
		}
		result = append(result, remaining[index])
	}
	return result, nil
}

func upgradeGitMatches(plan UpgradePlan, current *projectimport.Git, request Request) bool {
	original := plan.Git
	if original == nil || current == nil {
		return original == nil && current == nil
	}
	return !current.Busy && original.Root == current.Root && original.Head == current.Head &&
		(original.Branch == current.Branch || request.Strategy == "branch" && current.Branch == request.Branch)
}
