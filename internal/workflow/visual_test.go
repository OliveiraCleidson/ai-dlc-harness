package workflow

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const visualScene = `{"type":"excalidraw","version":2,"elements":[{"id":"entry","type":"rectangle","x":10,"y":20,"width":200,"height":64}],"files":{}}`
const visualHTML = `<!doctype html><html><head><link rel="stylesheet" href="styles.css"></head><body><main>
<section id="lista"><a href="#detalhe">Ver item</a></section>
<section id="detalhe"><a href="#confirmacao">Confirmar</a></section>
<section id="confirmacao"><a href="#lista">Voltar à lista</a></section>
</main></body></html>`

func TestVisualReviewReadsDesignRevision(t *testing.T) {
	project := t.TempDir()
	writeProjectFile(t, project, stateSource, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Application Design\n- **Status**: Awaiting human review\n")
	writeProjectFile(t, project, designDocument, "# Design\n")
	writeProjectFile(t, project, visualManifest, `{"version":1,"requirements":["REQ-1"],"requiresUI":true,"reason":"Nova jornada","diagrams":["diagrams/fluxo.excalidraw"],"prototype":"prototype/index.html"}`)
	writeProjectFile(t, project, designDirectory+"/diagrams/fluxo.excalidraw", visualScene)
	writeProjectFile(t, project, prototypeEntry, visualHTML)
	writeProjectFile(t, project, designDirectory+"/prototype/styles.css", "section { display: block }")
	first, err := ProjectState(project)
	if err != nil || first.Gate != "design" || first.GateRevision == "" || first.VisualReview == nil ||
		first.VisualReview.Prototype != prototypeEntry || len(first.VisualReview.Diagrams) != 1 {
		t.Fatalf("visual review not available: %+v, %v", first, err)
	}
	writeProjectFile(t, project, AuditPath, "# Audit\n\n<!-- aidlc-design-approved:"+first.GateRevision+" -->\n")
	approved, err := ProjectState(project)
	if err != nil || !approved.VisualReview.Approved {
		t.Fatalf("approval not read from audit: %+v, %v", approved, err)
	}
	writeProjectFile(t, project, designDirectory+"/prototype/styles.css", "section { display: grid }")
	changed, err := ProjectState(project)
	if err != nil || changed.GateRevision == first.GateRevision || changed.VisualReview.Approved {
		t.Fatalf("CSS change retained approval: %+v, %v", changed, err)
	}
	writeProjectFile(t, project, prototypeEntry, strings.Replace(visualHTML, "#confirmacao", "#ausente", 1))
	broken, err := ProjectState(project)
	if err != nil || broken.Gate != "design" || broken.GateRevision != "" || !strings.Contains(broken.GateIssue, "#ausente") {
		t.Fatalf("broken review allowed approval: %+v, %v", broken, err)
	}
}

func TestVisualReviewBackendAndUnsafePaths(t *testing.T) {
	project := t.TempDir()
	writeProjectFile(t, project, designDocument, "# Design\n")
	writeProjectFile(t, project, visualManifest, `{"version":1,"requirements":["Integration"],"requiresUI":false,"reason":"Serviço interno","diagrams":["diagrams/fluxo.excalidraw"]}`)
	writeProjectFile(t, project, designDirectory+"/diagrams/fluxo.excalidraw", visualScene)
	root, err := os.OpenRoot(project)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	valid, err := loadVisualReview(root)
	if err != nil || valid.Prototype != "" || len(valid.Diagrams) != 1 {
		t.Fatalf("backend review requires no prototype: %+v, %v", valid, err)
	}
	writeProjectFile(t, project, visualManifest, `{"version":1,"requirements":["Integration"],"requiresUI":false,"reason":"Serviço interno","diagrams":["../escape.excalidraw"]}`)
	if _, err := loadVisualReview(root); err == nil {
		t.Fatal("accepted a diagram outside the design directory")
	}
	source := filepath.Join(t.TempDir(), "external.excalidraw")
	if err := os.WriteFile(source, []byte(visualScene), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(source, filepath.Join(project, designDirectory, "diagrams", "external.excalidraw")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	writeProjectFile(t, project, visualManifest, `{"version":1,"requirements":["Integration"],"requiresUI":false,"reason":"Serviço interno","diagrams":["diagrams/external.excalidraw"]}`)
	if _, err := loadVisualReview(root); err == nil {
		t.Fatal("accepted an external symlink")
	}
}

func TestVisualSkillsUpgradePreservesExistingWorkflow(t *testing.T) {
	project := t.TempDir()
	if err := Initialize(project); err != nil {
		t.Fatal(err)
	}
	for _, skill := range []string{"excalidraw-diagrams", "html-wireframes"} {
		if err := os.RemoveAll(filepath.Join(project, skillsDir, skill)); err != nil {
			t.Fatal(err)
		}
	}
	writeProjectFile(t, project, VisionPath, "Minha visão")
	writeProjectFile(t, project, EnvironmentPath, "Meu ambiente")
	stateText := "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: Ready to proceed\n"
	auditText := "# Audit\n\nAprovação de requisitos registrada.\n"
	writeProjectFile(t, project, stateSource, stateText)
	writeProjectFile(t, project, AuditPath, auditText)
	before, err := ProjectState(project)
	if err != nil || !before.Installed || before.VisualSkillsAvailable {
		t.Fatalf("legacy workspace unavailable: %+v, %v", before, err)
	}
	oldExecution, err := LoadProfile(project, ExecutionProfile)
	if err != nil || len(oldExecution.Resources) != 1 {
		t.Fatalf("legacy execution unavailable: %+v, %v", oldExecution, err)
	}
	preparation, err := LoadProfile(project, PreparationProfile)
	if err != nil {
		t.Fatal(err)
	}
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	after, err := ProjectState(project)
	if err != nil || !after.VisualSkillsAvailable || before.Phase != after.Phase || before.Stage != after.Stage {
		t.Fatalf("upgrade changed progress or failed to install skills: %+v, %v", after, err)
	}
	execution, err := LoadProfile(project, ExecutionProfile)
	if err != nil || execution.Revision == oldExecution.Revision || len(execution.Resources) != 3 ||
		!strings.Contains(execution.TurnPrompt("retomar"), "Mermaid") || !strings.Contains(execution.Prompt, wireframeSkill) {
		t.Fatalf("visual execution policy unavailable: %+v, %v", execution, err)
	}
	afterPreparation, err := LoadProfile(project, PreparationProfile)
	if err != nil || preparation.Revision != afterPreparation.Revision {
		t.Fatalf("preparation context changed: %+v, %v", afterPreparation, err)
	}
	for name, want := range map[string]string{stateSource: stateText, AuditPath: auditText} {
		data, err := os.ReadFile(filepath.Join(project, name))
		if err != nil || string(data) != want {
			t.Fatalf("upgrade changed %s: %q, %v", name, data, err)
		}
	}
	customSkill := "# Skill personalizada"
	writeProjectFile(t, project, diagramSkill, customSkill)
	if err := Prepare(project); err == nil {
		t.Fatal("upgrade accepted a conflicting skill")
	}
	preserved, err := LoadProfile(project, ExecutionProfile)
	if err != nil || preserved.Revision != oldExecution.Revision {
		t.Fatalf("the conflicting optional skill blocked legacy execution: %+v, %v", preserved, err)
	}
	if data, err := os.ReadFile(filepath.Join(project, diagramSkill)); err != nil || string(data) != customSkill {
		t.Fatalf("the conflicting skill was overwritten: %q, %v", data, err)
	}
}

func TestVisualSkillExamplesAndWrittenReview(t *testing.T) {
	scene, err := resources.ReadFile("assets/skills/excalidraw-diagrams/example.excalidraw")
	if err != nil || validateScene(scene) != nil {
		t.Fatalf("diagram example invalid: %v, %v", err, validateScene(scene))
	}
	html, err := resources.ReadFile("assets/skills/html-wireframes/example.html")
	if err != nil || validatePrototype(html, nil) != nil {
		t.Fatalf("wireframe example invalid: %v, %v", err, validatePrototype(html, nil))
	}
	for _, invalid := range []string{
		`<body id="inicio"><a href="https://example.org">Sair</a></body>`,
		`<body id="inicio"><script>document.body.remove()</script></body>`,
		`<body id="inicio"><img src="../imagem.png"></body>`,
	} {
		if err := validatePrototype([]byte(invalid), nil); err == nil {
			t.Fatalf("unsafe prototype accepted: %s", invalid)
		}
	}
	project := t.TempDir()
	if err := Prepare(project); err != nil {
		t.Fatal(err)
	}
	writeProjectFile(t, project, stateSource, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Application Design\n- **Status**: Awaiting approval\n")
	missing, err := ProjectState(project)
	if err != nil || missing.Gate != "design" || missing.GateRevision != "" || missing.GateIssue == "" {
		t.Fatalf("design without a manifest can advance: %+v, %v", missing, err)
	}
	writeProjectFile(t, project, visualManifest, `{"version":1,"requirements":["R1"],"requiresUI":false,"reason":"Ajuste pontual explicado no documento de design.","diagrams":[]}`)
	writeProjectFile(t, project, designDocument, "# Design\n")
	written, err := ProjectState(project)
	if err != nil || written.GateRevision == "" || written.VisualReview == nil || len(written.VisualReview.artifacts()) != 1 {
		t.Fatalf("written design review unavailable: %+v, %v", written, err)
	}
}
