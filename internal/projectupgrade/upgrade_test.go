package projectupgrade

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"aidlc/internal/harness"
	"aidlc/internal/workflow"
)

func upgradeFile(t *testing.T, root, name, text string) {
	t.Helper()
	file := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func legacyRequirements(t *testing.T, root string) {
	t.Helper()
	if err := workflow.Prepare(root); err != nil {
		t.Fatal(err)
	}
	upgradeFile(t, root, workflow.VisionPath, "# Visão existente\n")
	upgradeFile(t, root, workflow.EnvironmentPath, "# Ambiente existente\n")
	upgradeFile(t, root, workflow.QuestionsPath, "# Perguntas\n\n## Question 1\nQual público?\n\nA) Interno\nB) Externo\n\n[Answer]: A\n")
	upgradeFile(t, root, workflow.RequirementsPath, "# Requisitos aguardando revisão\n")
	upgradeFile(t, root, workflow.AdoptionState, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis - Formal Review\n- **Status**: Review required\n")
}

func TestProjectFormatPath(t *testing.T) {
	second := FormatMigration{"002-next", 2, 3, "Next synthetic migration"}
	path, err := migrationPath(1, 3, append(slices.Clone(formatMigrations), second))
	if err != nil || len(path) != 2 || path[1] != second {
		t.Fatalf("path: %+v %v", path, err)
	}
	if _, err := migrationPath(1, 3, []FormatMigration{second}); err == nil {
		t.Fatal("missing first step accepted")
	}
	if _, err := migrationPath(1, 3, []FormatMigration{formatMigrations[0], formatMigrations[0], second}); err == nil {
		t.Fatal("duplicate step accepted")
	}
}

func TestUpgradePreservesRequirementsAndResumes(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	for _, interruption := range []string{"none", "reserved", "partial", "committed"} {
		t.Run(interruption, func(t *testing.T) {
			root := t.TempDir()
			legacyRequirements(t, root)
			if interruption == "partial" {
				if err := os.Remove(filepath.Join(root, ".aidlc-interface/skills/tech-env/SKILL.md")); err != nil {
					t.Fatal(err)
				}
			}
			initial, err := InspectUpgrade(t.Context(), root, "")
			if err != nil || initial.Kind != UpgradeFormat || initial.Durable || len(initial.Steps) != 1 {
				t.Fatalf("preview: %+v %v", initial, err)
			}
			for _, absent := range []string{workflow.ProjectManifest, ".aidlc-interface/state.yaml", ".aidlc-interface/workflow.sqlite3"} {
				if _, err := os.Stat(filepath.Join(root, absent)); !errors.Is(err, fs.ErrNotExist) {
					t.Fatalf("inspection wrote %s: %v", absent, err)
				}
			}
			request := Request{ID: "requirements-upgrade", Fingerprint: initial.Fingerprint, Strategy: "local"}
			if interruption != "none" {
				journal, err := reserveUpgrade(t.Context(), initial, request, "test")
				if err != nil {
					t.Fatal(err)
				}
				if interruption == "partial" {
					resources, err := workflow.PlanUpgradeResources(root, "")
					if err != nil || len(resources) == 0 {
						t.Fatalf("expected at least one pending resource: %v", err)
					}
					if err := workflow.PublishAdoption(root, resources[:1]); err != nil {
						t.Fatal(err)
					}
				}
				if interruption == "committed" {
					if err := workflow.PublishAdoption(root, []workflow.AdoptionFile{workflow.ProjectManifestChange(nil)}); err != nil {
						t.Fatal(err)
					}
				}
				if interruption == "committed" {
					if _, err := harness.CompleteProjectUpgrade(t.Context(), root, journal.Record); err != nil {
						t.Fatal(err)
					}
				}
				recovery, err := InspectUpgrade(t.Context(), root, "")
				if err != nil || recovery.Kind != UpgradeRecovery {
					t.Fatalf("missing recovery: %+v %v", recovery, err)
				}
				if _, err := harness.Status(root); !errors.Is(err, workflow.ErrUpgradePending) {
					t.Fatalf("status admitted through pending upgrade: %v", err)
				}
			}
			receipt, err := ApplyUpgrade(t.Context(), root, request, "", "test")
			if err != nil || receipt.ID != request.ID || receipt.To != workflow.CurrentProjectFormat {
				t.Fatalf("apply: %+v %v", receipt, err)
			}
			replay, err := ApplyUpgrade(t.Context(), root, request, "", "test")
			if err != nil || replay != receipt {
				t.Fatalf("replay: %+v %v", replay, err)
			}
			progress, err := harness.Status(root)
			if err != nil || progress.Journey == nil || progress.Journey.Issue != "" || progress.Stage != initial.State.Stage ||
				progress.Gate != "review" || progress.GateRevision != initial.State.GateRevision {
				t.Fatalf("requirements: %+v %v", progress, err)
			}
			data, err := os.ReadFile(filepath.Join(root, workflow.QuestionsPath))
			if err != nil || !strings.Contains(string(data), "[Answer]: A") {
				t.Fatalf("answers changed: %s %v", data, err)
			}
		})
	}
}

func TestFutureFormatReadOnlyAndStaleUpgradeRejected(t *testing.T) {
	root := t.TempDir()
	legacyRequirements(t, root)
	preview, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || preview.Kind != UpgradeFormat {
		t.Fatalf("preview: %+v %v", preview, err)
	}
	upgradeFile(t, root, workflow.RequirementsPath, "# Edição local nova")
	request := Request{ID: "stale", Fingerprint: preview.Fingerprint, Strategy: "local"}
	if _, err := ApplyUpgrade(t.Context(), root, request, "", "test"); err == nil {
		t.Fatal("stale preview applied")
	}
	upgradeFile(t, root, workflow.ProjectManifest, `{"formatVersion":999}`)
	future, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || future.Kind != UpgradeFuture {
		t.Fatalf("future: %+v %v", future, err)
	}
	for _, writer := range []func(string) error{workflow.Initialize, workflow.Prepare, func(path string) error {
		_, err := harness.Status(path)
		return err
	}, func(path string) error {
		_, err := harness.Open(path)
		return err
	}} {
		if err := writer(root); err == nil {
			t.Fatal("writer admitted a newer format")
		}
	}
	if _, err := os.Stat(filepath.Join(root, ".aidlc-interface/workflow.sqlite3")); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("format detection created local state: %v", err)
	}
}

func TestUpgradePreservesCustomizedSkill(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	root := t.TempDir()
	legacyRequirements(t, root)
	skill := ".aidlc-interface/skills/tech-env/SKILL.md"
	const custom = "Local team conventions"
	upgradeFile(t, root, skill, custom)
	conflict, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || conflict.ConflictSkill != skill || conflict.Kind != UpgradeReview {
		t.Fatalf("conflict: %+v %v", conflict, err)
	}
	plan, err := InspectUpgrade(t.Context(), root, skill)
	if err != nil || plan.Kind != UpgradeFormat || plan.PreserveSkill != skill {
		t.Fatalf("opt-in: %+v %v", plan, err)
	}
	request := Request{ID: "preserve-skill", Fingerprint: plan.Fingerprint, Strategy: "local"}
	denied, err := InspectUpgrade(t.Context(), root, "code/implementation.go")
	if err != nil || denied.Kind != UpgradeReview || denied.Fingerprint != "" {
		t.Fatalf("proposal escaped the managed resources: %+v %v", denied, err)
	}
	if _, err := ApplyUpgrade(t.Context(), root, request, skill, "test"); err != nil {
		t.Fatal(err)
	}
	saved, err := os.ReadFile(filepath.Join(root, ".aidlc-interface/custom-skills/tech-env/SKILL.md"))
	if err != nil || string(saved) != custom {
		t.Fatalf("custom skill changed: %q %v", saved, err)
	}
}

func TestManifestDoesNotRequireAppVersion(t *testing.T) {
	root := t.TempDir()
	if err := workflow.Initialize(root); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(root, workflow.ProjectManifest))
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err := json.Unmarshal(data, &fields); err != nil || len(fields) != 1 || fields["formatVersion"] != float64(workflow.CurrentProjectFormat) {
		t.Fatalf("portable manifest: %s %v", data, err)
	}
	plan, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || plan.Kind != UpgradeCompatible {
		t.Fatalf("current: %+v %v", plan, err)
	}
}

func TestUpgradeGitAndLocalDatabaseBackup(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	root := t.TempDir()
	legacyRequirements(t, root)
	runGit := func(args ...string) (string, error) {
		command := exec.CommandContext(t.Context(), "git", args...)
		command.Dir = root
		out, err := command.CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}
	for _, args := range [][]string{{"init", "-q", "-b", "principal"}, {"config", "user.email", "fixture@example.test"},
		{"config", "user.name", "Fixture"}} {
		if out, err := runGit(args...); err != nil {
			t.Fatalf("git setup: %s %v", out, err)
		}
	}
	if _, err := harness.Status(root); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"add", "vision.md", "tech-env.md", "aidlc-docs", ".aidlc", ".aidlc-interface/skills", ".aidlc-interface/resources.json"},
		{"commit", "-qm", "Legacy resources"},
	} {
		if _, err := runGit(args...); err != nil {
			t.Fatal(err)
		}
	}
	// Workspace-local projections and runtime databases can be ignored in Git.
	if _, err := runGit("add", "aidlc-docs"); err != nil {
		t.Fatal(err)
	}
	ignore, err := runGit("rev-parse", "--git-path", "info/exclude")
	if err != nil {
		t.Fatal(err)
	}
	upgradeFile(t, root, filepath.ToSlash(ignore), ".aidlc-interface/state.yaml\n")
	plan, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || plan.Kind != UpgradeFormat || plan.Git == nil || plan.Git.Suggested == "" {
		t.Fatalf("branch preview: %+v %v", plan, err)
	}
	request := Request{ID: "new-branch", Fingerprint: plan.Fingerprint, Strategy: "branch", Branch: plan.Git.Suggested}
	if _, err := runGit("switch", "-c", "outro-contexto"); err != nil {
		t.Fatal(err)
	}
	if _, err := ApplyUpgrade(t.Context(), root, request, "", "test"); err == nil {
		t.Fatal("a preview from another branch was accepted")
	}
	if _, err := runGit("switch", "principal"); err != nil {
		t.Fatal(err)
	}
	receipt, err := ApplyUpgrade(t.Context(), root, request, "", "test")
	if err != nil {
		t.Fatal(err)
	}
	branch, err := runGit("branch", "--show-current")
	if err != nil || branch != request.Branch {
		t.Fatalf("selected branch: %s %v", branch, err)
	}
	legacyDB, err := os.ReadFile(filepath.Join(receipt.Backup, "workflow.sqlite3"))
	if err != nil || len(legacyDB) == 0 {
		t.Fatalf("database backup: %v", err)
	}
	restored := t.TempDir()
	legacyRequirements(t, restored)
	upgradeFile(t, restored, ".aidlc-interface/workflow.sqlite3", string(legacyDB))
	if snapshot, err := harness.InspectUpgradeState(restored); err != nil || snapshot.Fingerprint != plan.Database {
		t.Fatalf("restored database: %s, expected %s, %v", snapshot.Fingerprint, plan.Database, err)
	}
}

func TestConfirmedUpgradePreservesConflictingEdit(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	root := t.TempDir()
	legacyRequirements(t, root)
	plan, err := InspectUpgrade(t.Context(), root, "")
	if err != nil || plan.Kind != UpgradeFormat {
		t.Fatalf("preview: %+v %v", plan, err)
	}
	request := Request{ID: "conflicting-edit", Fingerprint: plan.Fingerprint, Strategy: "local"}
	if _, err := reserveUpgrade(t.Context(), plan, request, "test"); err != nil {
		t.Fatal(err)
	}
	const changed = "# Edição posterior à confirmação"
	upgradeFile(t, root, workflow.RequirementsPath, changed)
	if _, err := ApplyUpgrade(t.Context(), root, request, "", "test"); err == nil {
		t.Fatal("recovery accepted a changed requirements revision")
	}
	data, err := os.ReadFile(filepath.Join(root, workflow.RequirementsPath))
	if err != nil || string(data) != changed {
		t.Fatalf("the user's edit was overwritten: %s %v", data, err)
	}
	if _, err := os.Stat(filepath.Join(root, workflow.ProjectManifest)); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("published a format after conflicting edit: %v", err)
	}
}
