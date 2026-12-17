package workflow

import (
	"fmt"
	"slices"
	"strings"
	"testing"
)

const progressPlan = "# Execution Plan\n\n" +
	"```mermaid\nflowchart TD\n    AD[\"Application Design<br/><b>SKIP</b>\"]\n```\n\n" +
	"## Phases to Execute\n\n" +
	"### 🔵 INCEPTION PHASE\n" +
	"- [x] Workspace Detection (COMPLETED)\n" +
	"- [ ] Application Design - SKIP\n  - **Rationale**: Um único componente, sem fronteiras novas\n" +
	"- [ ] Units Generation - EXECUTE\n  - **Rationale**: Duas unidades com ritmos diferentes\n\n" +
	"### 🟢 CONSTRUCTION PHASE\n" +
	"- [ ] Functional Design - [EXECUTE/SKIP]\n  - **Rationale**: [Why executing or skipping]\n" +
	"- [ ] NFR Requirements - SKIP\n- **Rationale**: Sem requisitos não funcionais novos\n" +
	"- [ ] Code Generation - EXECUTE (ALWAYS)\n\n" +
	"## Estimated Timeline\n- Total Phases: SKIP none\n"

func stageState(t *testing.T, state, plan, audit string) State {
	t.Helper()
	project := t.TempDir()
	writeProjectFile(t, project, "aidlc-docs/aidlc-state.md", state)
	if plan != "" {
		writeProjectFile(t, project, ExecutionPlanPath, plan)
	}
	if audit != "" {
		writeProjectFile(t, project, AuditPath, audit)
	}
	result, err := InspectState(project)
	if err != nil {
		t.Fatal(err)
	}
	return result
}

// stageLine renders id=status/decision/approval, the compact form the cases compare.
func stageLine(stages []StageProgress) []string {
	lines := make([]string, len(stages))
	for i, stage := range stages {
		lines[i] = fmt.Sprintf("%s=%s/%s/%s", stage.ID, stage.Status, stage.Decision, stage.Approval)
	}
	return lines
}

func findStage(t *testing.T, stages []StageProgress, id string) StageProgress {
	t.Helper()
	for _, stage := range stages {
		if stage.ID == id {
			return stage
		}
	}
	t.Fatalf("stage %s missing from %v", id, stageLine(stages))
	return StageProgress{}
}

func TestStagesProjectGreenfieldProgress(t *testing.T) {
	state := stageState(t, "# AI-DLC State Tracking\n\n## Stage Progress\n\n### 🔵 INCEPTION PHASE\n"+
		"- [x] Workspace Detection\n- [x] Requirements Analysis\n- [x] User Stories (skipped)\n- [ ] Workflow Planning\n"+
		"\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: Awaiting approval\n",
		progressPlan, "")
	want := []string{
		"workspace-detection=done//not-required",
		"reverse-engineering=unrecorded//pending",
		"requirements-analysis=done//missing",
		"user-stories=skipped/skip/not-required",
		"workflow-planning=current//pending",
		"application-design=skipped/skip/not-required",
		"units-generation=planned/execute/pending",
		"functional-design=undecided//pending",
		"nfr-requirements=skipped/skip/not-required",
		"nfr-design=undecided//pending",
		"infrastructure-design=undecided//pending",
		"code-generation=planned/execute/pending",
		"build-and-test=planned//pending",
	}
	if got := stageLine(state.Stages); !slices.Equal(got, want) {
		t.Fatalf("greenfield stages:\n got %v\nwant %v", got, want)
	}
	design := findStage(t, state.Stages, "application-design")
	if design.Reason != "Um único componente, sem fronteiras novas" || design.Source != ExecutionPlanPath {
		t.Fatalf("design route = %+v", design)
	}
	if nfr := findStage(t, state.Stages, "nfr-requirements"); nfr.Reason != "Sem requisitos não funcionais novos" {
		t.Fatalf("top-level rationale lost: %+v", nfr)
	}
	if functional := findStage(t, state.Stages, "functional-design"); functional.Reason != "" {
		t.Fatalf("template rationale read as a reason: %+v", functional)
	}
	if done := findStage(t, state.Stages, "requirements-analysis"); done.Source != stateSource || done.Title != "Análise de requisitos" {
		t.Fatalf("requirements origin = %+v", done)
	}
}

func TestStagesReadApprovalsFromTheAudit(t *testing.T) {
	audit := "# Audit\n\n## Reverse Engineering - Approval Prompt\n**Timestamp**: 2026-12-01T10:00:00Z\n**User Input**: \"\"\n\n" +
		"## Reverse Engineering\n**Timestamp**: 2026-12-01T10:05:00Z\n**User Input**: \"Aprovo a engenharia reversa\"\n\n" +
		"## Requirements Analysis - Awaiting Approval\n**User Input**: \"\"\n**Context**: Requirements Analysis approval requested\n\n" +
		"## Session\n**Context**: Workflow Planning approved by the user\n"
	state := stageState(t, "# AI-DLC State Tracking\n\n## Project Information\n- **Project Type**: Brownfield\n\n## Stage Progress\n### INCEPTION PHASE\n"+
		"- [x] Workspace Detection\n- [x] Reverse Engineering\n- [x] Requirements Analysis\n- [x] Workflow Planning\n"+
		"\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Application Design\n- **Status**: In progress\n",
		"", audit)
	for id, approval := range map[string]string{
		"reverse-engineering": "recorded", "requirements-analysis": "missing", "workflow-planning": "recorded",
		"application-design": "pending", "workspace-detection": "not-required",
	} {
		if got := findStage(t, state.Stages, id).Approval; got != approval {
			t.Errorf("%s approval = %q, want %q", id, got, approval)
		}
	}
}

func TestStagesOfAPartialProjectStayUnrecorded(t *testing.T) {
	state := stageState(t, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u1-orders\n"+
		"- **Current Stage**: Functional Design\n- **Status**: In progress\n", "", "")
	for id, status := range map[string]string{
		"workspace-detection": "unrecorded", "requirements-analysis": "unrecorded", "units-generation": "unrecorded",
		"functional-design": "current", "nfr-requirements": "undecided", "code-generation": "planned",
	} {
		stage := findStage(t, state.Stages, id)
		if stage.Status != status {
			t.Errorf("%s status = %q, want %q", id, stage.Status, status)
		}
		if status == "unrecorded" && stage.Source != "" {
			t.Errorf("%s names a source without a record: %+v", id, stage)
		}
	}
	if done := findStage(t, state.Stages, "requirements-analysis"); done.Approval == "missing" || done.Approval == "recorded" {
		t.Fatalf("an unrecorded stage reported an approval: %+v", done)
	}

	empty, err := InspectState(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if len(empty.Stages) != len(stageCatalog) || findStage(t, empty.Stages, "workspace-detection").Status != "planned" ||
		findStage(t, empty.Stages, "user-stories").Status != "undecided" {
		t.Fatalf("a project in preparation must list the catalog ahead: %v", stageLine(empty.Stages))
	}
}

func TestStagesOfAnUnreadableStateAreOmitted(t *testing.T) {
	state := stageState(t, "texto sem estrutura de estado\n", "", "")
	if !state.Stale || state.Stages != nil {
		t.Fatalf("an unreadable state must not project stages: stale=%t %v", state.Stale, stageLine(state.Stages))
	}
}

func TestStagesKeepUnknownStagesWithTheirOwnNames(t *testing.T) {
	state := stageState(t, "# AI-DLC State Tracking\n\n## Stage Progress\n### 🟢 CONSTRUCTION PHASE\n"+
		"- [x] Functional Design - u1-orders\n- [ ] Functional Design - u2-billing\n- [x] Revisão de segurança (COMPLETED)\n"+
		"### 🟡 OPERATIONS PHASE\n- [ ] Operations - PLACEHOLDER\n"+
		"\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u2-billing\n"+
		"- **Current Stage**: Threat Modeling\n- **Status**: In progress\n", "", "")
	security := findStage(t, state.Stages, "revis-o-de-seguran-a")
	if security.Title != "Revisão de segurança" || security.Phase != "construction" || security.Status != "done" || security.Approval != "not-required" {
		t.Fatalf("unknown checklist stage = %+v", security)
	}
	threat := findStage(t, state.Stages, "threat-modeling")
	if threat.Title != "Threat Modeling" || threat.Status != "current" {
		t.Fatalf("unknown current stage = %+v", threat)
	}
	if operations := findStage(t, state.Stages, "operations"); operations.Phase != "operations" || operations.Status != "undecided" {
		t.Fatalf("operations placeholder = %+v", operations)
	}
	if functional := findStage(t, state.Stages, "functional-design"); functional.Status != "undecided" {
		t.Fatalf("the current unit line must win: %+v", functional)
	}
	ids := map[string]bool{}
	for _, stage := range state.Stages {
		if ids[stage.ID] {
			t.Fatalf("duplicate stage %s", stage.ID)
		}
		ids[stage.ID] = true
	}
}

func TestRecordedApprovalsComeFromReceiptsOfTheCurrentUnit(t *testing.T) {
	state := stageState(t, "# AI-DLC State Tracking\n\n## Stage Progress\n### INCEPTION PHASE\n- [x] Requirements Analysis\n- [x] Units Generation\n"+
		"### CONSTRUCTION PHASE\n- [x] Functional Design - u2-billing\n"+
		"\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u2-billing\n"+
		"- **Current Stage**: NFR Requirements\n- **Status**: Awaiting approval\n", "", "")
	stages := state.RecordApprovals([]ApprovalRecord{
		{Gate: "review"},
		{Gate: "functional-design", Stage: "Functional Design", Unit: "u1-orders"},
		{Gate: "nfr-requirements", Stage: "NFR Requirements", Unit: "u2-billing"},
	})
	for id, approval := range map[string]string{
		"requirements-analysis": "recorded", "units-generation": "missing",
		"functional-design": "missing", "nfr-requirements": "pending",
	} {
		if got := findStage(t, stages, id).Approval; got != approval {
			t.Errorf("%s approval = %q, want %q", id, got, approval)
		}
	}
	if findStage(t, state.Stages, "requirements-analysis").Approval != "missing" {
		t.Fatal("recording approvals changed the state it read")
	}
}

func TestGateDocumentsListEveryReviewedFile(t *testing.T) {
	project := copyStop(t, "units")
	state, err := InspectState(project)
	if err != nil {
		t.Fatal(err)
	}
	var paths []string
	for _, document := range state.GateDocuments {
		if len(document.Digest) != 64 || document.Title == "" {
			t.Fatalf("document without digest or title: %+v", document)
		}
		paths = append(paths, document.Path)
	}
	if !slices.Equal(paths, []string{UnitsPath, UnitDependenciesPath, UnitStoryMapPath}) {
		t.Fatalf("units documents = %v", paths)
	}
	review, err := InspectState(copyStop(t, "requirements"))
	if err != nil {
		t.Fatal(err)
	}
	if len(review.GateDocuments) != 1 || review.GateDocuments[0].Path != RequirementsPath {
		t.Fatalf("requirements documents = %+v", review.GateDocuments)
	}
}

func TestRouteReadsInlineRationale(t *testing.T) {
	steps := readRoute("I recommend executing:\n1. Units Generation - *Rationale:* Separar pagamentos\n" +
		"2. User Stories (SKIP) - *Rationale:* Uma única persona\n" + strings.Repeat("x", 10))
	if len(steps) != 2 || steps[0] != (RouteStep{Stage: "units-generation", Reason: "Separar pagamentos"}) ||
		steps[1] != (RouteStep{Stage: "user-stories", Decision: "skip", Reason: "Uma única persona"}) {
		t.Fatalf("inline route = %+v", steps)
	}
}
