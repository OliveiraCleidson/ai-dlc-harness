package workflow

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEmbeddedRulesMatchManifest(t *testing.T) {
	data, err := resources.ReadFile("assets/aws-source.json")
	if err != nil {
		t.Fatal(err)
	}
	var manifest struct {
		License string            `json:"license"`
		SHA256  map[string]string `json:"sha256"`
	}
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	count := 0
	err = fs.WalkDir(resources, "assets/aws", func(name string, item fs.DirEntry, err error) error {
		if err != nil || item.IsDir() {
			return err
		}
		data, err := resources.ReadFile(name)
		if err != nil {
			return err
		}
		count++
		if got := fmt.Sprintf("%x", sha256.Sum256(data)); got != manifest.SHA256[strings.TrimPrefix(name, "assets/")] {
			t.Errorf("unexpected SHA-256 for %s", name)
		}
		return nil
	})
	if err != nil || count == 0 || count != len(manifest.SHA256) || manifest.License != "MIT-0" {
		t.Fatalf("invalid manifest coverage: %d files, %v", count, err)
	}
}

func TestPreparePreservesExistingFiles(t *testing.T) {
	project := t.TempDir()
	writeProjectFile(t, project, skillsDir+"/tech-env/SKILL.md", "minha skill")
	if err := Prepare(project); err == nil {
		t.Fatal("expected a conflict before writing")
	}
	if _, err := os.Stat(filepath.Join(project, coreFile)); !os.IsNotExist(err) {
		t.Fatalf("unexpected partial installation: %v", err)
	}
	data, err := os.ReadFile(filepath.Join(project, skillsDir, "tech-env", "SKILL.md"))
	if err != nil || string(data) != "minha skill" {
		t.Fatalf("existing file changed: %s, %v", data, err)
	}

	t.Run("can retry and preserve work", func(t *testing.T) {
		project := t.TempDir()
		writeProjectFile(t, project, "vision.md", "minha visão")
		for range 2 {
			if err := Prepare(project); err != nil {
				t.Fatal(err)
			}
		}
		data, err := os.ReadFile(filepath.Join(project, "vision.md"))
		if err != nil || string(data) != "minha visão" {
			t.Fatalf("project input changed: %s, %v", data, err)
		}
		if _, err := LoadProfile(project, ExecutionProfile); err == nil {
			t.Fatal("execution profile opened without tech-env.md")
		}
		writeProjectFile(t, project, "tech-env.md", "meu ambiente")
		if profile, err := LoadProfile(project, ExecutionProfile); err != nil || len(profile.Resources) != 3 {
			t.Fatalf("cannot use the installed profile: %+v, %v", profile, err)
		}
	})

	t.Run("preserves other YAML", func(t *testing.T) {
		project := t.TempDir()
		writeProjectFile(t, project, stateProjection, "outro: yaml")
		if _, err := ProjectState(project); err == nil {
			t.Fatal("expected a conflict with an unrelated YAML file")
		}
		if data, err := os.ReadFile(filepath.Join(project, stateProjection)); err != nil || string(data) != "outro: yaml" {
			t.Fatalf("unrelated YAML changed: %s, %v", data, err)
		}
	})
}

func TestNewProjectLayoutAndExecutionProfile(t *testing.T) {
	project := t.TempDir()
	if err := Initialize(project); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"code", "docs", "tmp"} {
		if info, err := os.Stat(filepath.Join(project, name)); err != nil || !info.IsDir() {
			t.Fatalf("missing project directory %s: %v", name, err)
		}
	}
	if data, err := os.ReadFile(filepath.Join(project, "tmp", ".gitignore")); err != nil || string(data) != "*\n" {
		t.Fatalf("temporary files are not ignored: %q, %v", data, err)
	}
	writeProjectFile(t, project, "code/main.go", "package main")
	writeProjectFile(t, project, VisionPath, "Minha visão")
	writeProjectFile(t, project, EnvironmentPath, "Meu ambiente")
	profile, err := LoadProfile(project, ExecutionProfile)
	if err != nil {
		t.Fatal(err)
	}
	for _, expected := range []string{"Workspace Root", "dentro de code/", "Use docs/", "documentação de entrega", "Reserve tmp/", "Use aidlc-docs/"} {
		if !strings.Contains(profile.TurnPrompt("Continue"), expected) {
			t.Errorf("missing layout instruction %q", expected)
		}
	}
	if err := Initialize(project); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(filepath.Join(project, "code/main.go")); err != nil || string(data) != "package main" {
		t.Fatalf("retry changed the application source: %q, %v", data, err)
	}
	if resumed, err := LoadProfile(project, ExecutionProfile); err != nil || resumed.Revision != profile.Revision {
		t.Fatalf("retry changed the execution revision: %q, %v", resumed.Revision, err)
	}
}

func TestPreparingExistingProjectKeepsLayout(t *testing.T) {
	project := t.TempDir()
	writeProjectFile(t, project, "src/app.go", "package app")
	writeProjectFile(t, project, ".gitignore", "build/\n")
	writeProjectFile(t, project, VisionPath, "Minha visão")
	writeProjectFile(t, project, EnvironmentPath, "Meu ambiente")
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"code", "docs", "tmp", newProjectLayout.path} {
		if _, err := os.Lstat(filepath.Join(project, name)); !os.IsNotExist(err) {
			t.Errorf("existing project received %s: %v", name, err)
		}
	}
	if data, err := os.ReadFile(filepath.Join(project, ".gitignore")); err != nil || string(data) != "build/\n" {
		t.Fatalf("existing ignore file changed: %q, %v", data, err)
	}
	if profile, err := LoadProfile(project, ExecutionProfile); err != nil || strings.Contains(profile.Prompt, "dentro de code/") {
		t.Fatalf("existing project got the new-project instructions: %+v, %v", profile, err)
	}
}

func TestProjectStateReadsWorkflowAndDetectsStaleProjection(t *testing.T) {
	pending := "# AI-DLC State Tracking\n\n## Project Information\n- **Current Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis\n- **Status**: Awaiting explicit human review of requirements\n"
	next := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning Complete\n- **Status**: Ready to proceed\n"
	project := t.TempDir()
	other := t.TempDir()
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	writeProjectFile(t, project, stateSource, pending)
	if got, err := ProjectState(project); err != nil || got.Phase != "inception" || got.Stage != "Requirements Analysis" ||
		got.Status != "Awaiting explicit human review of requirements" {
		t.Fatalf("unexpected initial progress: %+v, %v", got, err)
	}
	writeProjectFile(t, project, stateSource, next)
	if got, err := ProjectState(project); err != nil || got.Stage != "Workflow Planning Complete" || got.Status != "Ready to proceed" {
		t.Fatalf("unexpected projection after update: %+v, %v", got, err)
	}
	if err := os.Remove(filepath.Join(project, stateSource)); err != nil {
		t.Fatal(err)
	}
	if got, err := ProjectState(project); err != nil || !got.Stale || got.Stage != "" {
		t.Fatalf("unexpected progress after removal: %+v, %v", got, err)
	}
	writeProjectFile(t, project, stateSource, "# invalid format\n")
	if got, err := ProjectState(project); err != nil || !got.Stale || got.Phase != "unknown" {
		t.Fatalf("unexpected invalid progress: %+v, %v", got, err)
	}
	if got, err := ProjectState(other); err != nil || got.Stale || got.Installed || got.Phase != "preparation" {
		t.Fatalf("other project changed: %+v, %v", got, err)
	}
}

func TestUpdatePreservesLocalEdits(t *testing.T) {
	project := t.TempDir()
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	later, err := bundledFiles()
	if err != nil {
		t.Fatal(err)
	}
	const skill = skillsDir + "/tech-env/SKILL.md"
	const other = skillsDir + "/working-backwards/SKILL.md"
	for i := range later {
		if later[i].path == skill {
			later[i].data = []byte("new embedded content")
		}
	}
	root, err := os.OpenRoot(project)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	original, err := root.ReadFile(skill)
	if err != nil {
		t.Fatal(err)
	}
	otherOriginal, err := root.ReadFile(other)
	if err != nil {
		t.Fatal(err)
	}
	writeProjectFile(t, project, other, "edição local")
	if err := prepareResources(root, later); err == nil || !strings.Contains(err.Error(), other) {
		t.Fatalf("expected path of edited resource, got %v", err)
	}
	if data, _ := root.ReadFile(skill); string(data) != string(original) {
		t.Fatal("preflight conflict must leave the old package intact")
	}
	if data, _ := root.ReadFile(other); string(data) != "edição local" {
		t.Fatal("local skill edit was overwritten")
	}
	writeProjectFile(t, project, other, string(otherOriginal))
	writeProjectFile(t, project, skillsDir+"/README.md", "notas locais")
	if _, err := LoadProfile(project, PreparationProfile); err != nil {
		t.Fatalf("documentation is not part of the runtime contract: %v", err)
	}
	for range 2 {
		if err := prepareResources(root, later); err != nil {
			t.Fatal(err)
		}
	}
	if data, _ := root.ReadFile(skill); string(data) != "new embedded content" {
		t.Fatal("untouched skill was not upgraded")
	}
	if data, _ := root.ReadFile(skillsDir + "/README.md"); string(data) != "notas locais" {
		t.Fatal("documentation edit was overwritten")
	}
	record, err := readInstallRecord(root)
	if err != nil || !strings.Contains(string(record), digest([]byte("new embedded content"))) {
		t.Fatalf("updated install record does not identify the new content: %v", err)
	}
}

func TestWorkspaceDetectionProjectionIsReproducible(t *testing.T) {
	project := t.TempDir()
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	source := "# AI-DLC State Tracking\n\n## Project Information\n- **Current Stage**: INCEPTION - Workspace Detection\n\n" +
		"## Workspace State\n- **Workspace Root**: /Users/example/private\n- **Session ID**: private-session-id\n"
	writeProjectFile(t, project, stateSource, source)
	file := filepath.Join(project, stateProjection)
	expected := projectionHeader + "phase: \"inception\"\nstage: \"Workspace Detection\"\nstatus: \"\"\nstale: false\nvision: false\ntech_env: false\n" +
		"source: \"aidlc-docs/aidlc-state.md\"\nsource_sha256: \"" + digest([]byte(source)) + "\"\n"
	for range 2 {
		state, err := ProjectState(project)
		if err != nil || state.Phase != "inception" || state.Stage != "Workspace Detection" {
			t.Fatalf("unexpected initial workspace state: %+v, %v", state, err)
		}
		data, err := os.ReadFile(file)
		if err != nil || string(data) != expected {
			t.Fatalf("unexpected YAML: %s, %v", data, err)
		}
		before, err := os.Stat(file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := ProjectState(project); err != nil {
			t.Fatal(err)
		}
		after, err := os.Stat(file)
		if err != nil || !os.SameFile(before, after) || !before.ModTime().Equal(after.ModTime()) {
			t.Fatal("unchanged projection was rewritten")
		}
		if err := os.Remove(file); err != nil {
			t.Fatal(err)
		}
	}
}

func writeProjectFile(t *testing.T, workspace, name, contents string) {
	t.Helper()
	filename := filepath.Join(workspace, name)
	if err := os.MkdirAll(filepath.Dir(filename), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filename, []byte(contents), 0o644); err != nil {
		t.Fatal(err)
	}
}
