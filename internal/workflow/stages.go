package workflow

import (
	"regexp"
	"slices"
	"strings"
)

// StageDefinition describes one AI-DLC v1 stage. Names are the lowercase
// English and Portuguese forms an agent may write in Current Stage.
type StageDefinition struct {
	ID    string
	Phase string
	Title string
	// Scope is "project" or "unit".
	Scope string
	// Gate is the approval stop the stage can raise, if any.
	Gate  string
	names []string
	// always marks the stages the methodology never skips.
	always bool
}

var stageCatalog = []StageDefinition{
	{ID: "workspace-detection", Phase: "inception", Title: "Detecção do workspace", Scope: "project",
		always: true,
		names:  []string{"workspace detection", "detecção do workspace", "detecção de workspace"}},
	{ID: "reverse-engineering", Phase: "inception", Title: "Engenharia reversa", Scope: "project", Gate: ReverseEngineeringGate,
		names: []string{"reverse engineering", "engenharia reversa"}},
	{ID: "requirements-analysis", Phase: "inception", Title: "Análise de requisitos", Scope: "project", Gate: "review",
		always: true,
		names:  []string{"requirements analysis", "análise de requisitos"}},
	{ID: "user-stories", Phase: "inception", Title: "Histórias de usuário", Scope: "project", Gate: StoriesGate,
		names: []string{"user stories", "histórias de usuário"}},
	{ID: "workflow-planning", Phase: "inception", Title: "Planejamento do workflow", Scope: "project", Gate: "plan",
		always: true,
		names:  []string{"workflow planning", "planejamento do workflow", "execution plan", "plano de execução"}},
	{ID: "application-design", Phase: "inception", Title: "Design da aplicação", Scope: "project", Gate: "design",
		names: []string{"application design", "design da aplicação"}},
	{ID: "units-generation", Phase: "inception", Title: "Geração de unidades", Scope: "project", Gate: "units",
		names: []string{"units generation", "unit generation", "geração de unidades"}},
	{ID: "functional-design", Phase: "construction", Title: "Design funcional", Scope: "unit", Gate: "functional-design",
		names: []string{"functional design", "design funcional"}},
	{ID: "nfr-requirements", Phase: "construction", Title: "Requisitos não funcionais", Scope: "unit", Gate: "nfr-requirements",
		names: []string{"nfr requirements", "requisitos não funcionais", "requisitos nfr"}},
	{ID: "nfr-design", Phase: "construction", Title: "Design não funcional", Scope: "unit", Gate: "nfr-design",
		names: []string{"nfr design", "design não funcional", "design nfr"}},
	{ID: "infrastructure-design", Phase: "construction", Title: "Design de infraestrutura", Scope: "unit", Gate: "infrastructure-design",
		names: []string{"infrastructure design", "design de infraestrutura"}},
	{ID: "code-generation", Phase: "construction", Title: "Geração de código", Scope: "unit", Gate: ConstructionPlanGate,
		always: true,
		names:  []string{"code generation", "codegen", "geração de código"}},
	{ID: "build-and-test", Phase: "construction", Title: "Build e testes", Scope: "project", Gate: "build-and-test",
		always: true,
		names:  []string{"build and test", "build & test", "build e teste"}},
}

const (
	ReverseEngineeringGate = "reverse-engineering"
	StoriesGate            = "stories"
)

// Stages returns the catalog in methodology order.
func Stages() []StageDefinition { return append([]StageDefinition(nil), stageCatalog...) }

// matchStage returns the single catalog stage named in text, or nil when no
// stage or more than one stage matches.
func matchStage(text string) *StageDefinition {
	normalized := strings.NewReplacer("-", " ", "_", " ", "–", " ", "—", " ").Replace(strings.ToLower(text))
	var found *StageDefinition
	for i := range stageCatalog {
		for _, name := range stageCatalog[i].names {
			if strings.Contains(normalized, name) {
				if found != nil && found != &stageCatalog[i] {
					return nil
				}
				found = &stageCatalog[i]
				break
			}
		}
	}
	return found
}

// stagePart reads which part of a two-part stage the situation describes:
// 1 for the plan, 2 for the generated artifacts, 0 when it does not say.
func stagePart(situation string) int {
	situation = strings.ToLower(situation)
	switch {
	case strings.Contains(situation, "part 1") || strings.Contains(situation, "parte 1"):
		return 1
	case strings.Contains(situation, "part 2") || strings.Contains(situation, "parte 2"):
		return 2
	}
	for _, plan := range []string{"planning", "planejamento", "plano", " plan "} {
		if strings.Contains(" "+situation+" ", plan) {
			return 1
		}
	}
	return 0
}

// LegacyGate reports stops whose receipts predate the stage catalog. Their
// receipt encoding stays as it was recorded in existing projects.
func LegacyGate(gate string) bool {
	switch gate {
	case "questions", "review", "plan", "design", "units", ConstructionPlanGate:
		return true
	}
	return false
}

// StageProgress is one stage of the journey as the project files record it.
type StageProgress struct {
	ID    string `json:"id"`
	Phase string `json:"phase"`
	Title string `json:"title"`
	Scope string `json:"scope"`
	// Status is done, current, planned, skipped, undecided, or unrecorded.
	Status   string `json:"status"`
	Decision string `json:"decision,omitempty"`
	Reason   string `json:"reason,omitempty"`
	// Approval is recorded, pending, missing, or not-required.
	Approval string `json:"approval"`
	Source   string `json:"source,omitempty"`
}

// ApprovalRecord is an accepted approval receipt kept by the Harness.
type ApprovalRecord struct {
	Gate  string
	Stage string
	Unit  string
}

const maxExtraStages = 32

var (
	stageMark = regexp.MustCompile(`^[-*]\s+\[([ xX\-R?S])\]\s+(.+)$`)
	skipWord  = regexp.MustCompile(`(?i)\bskip(?:ped)?\b`)
	slugBreak = regexp.MustCompile(`[^a-z0-9]+`)
)

type stageMarkLine struct {
	status, decision string
	unit             bool
}

// projectStages lists the catalog stages, plus the unknown stages the state
// file names, with what the files record about each one. It never infers a
// completed stage or an approval the files do not record.
func projectStages(markdown, plan, audit string, state State) []StageProgress {
	if state.Stale {
		return nil
	}
	unit := currentUnit(markdown)
	marks, extras := readStageMarks(markdown, unit)
	route := map[string]RouteStep{}
	for _, step := range readRoute(plan) {
		route[step.Stage] = step
	}
	approved := auditApprovals(audit)
	current := matchStage(state.Stage)
	var currentExtra string
	if current == nil && state.Stage != "" && knownPhase(state.Phase) && !finishedSituation(state.Stage) {
		currentExtra = state.Phase + "\x00" + clip(strings.TrimSpace(state.Stage), 80)
	}
	reached := phaseOrder(state.Phase)
	var stages []StageProgress
	for _, phase := range []string{"inception", "construction", "operations"} {
		for i := range stageCatalog {
			definition := &stageCatalog[i]
			if definition.Phase != phase {
				continue
			}
			stage := StageProgress{ID: definition.ID, Phase: phase, Title: definition.Title, Scope: definition.Scope}
			mark, marked := marks[definition.ID]
			step, routed := route[definition.ID]
			stage.Decision, stage.Reason = step.Decision, step.Reason
			if stage.Decision == "" {
				stage.Decision = mark.decision
			}
			switch {
			case marked && (mark.status == "done" || mark.status == "skipped") && !(current == definition && state.Gate != ""):
				stage.Status, stage.Source = mark.status, stateSource
			case current == definition:
				stage.Status, stage.Source = "current", stateSource
			case marked:
				stage.Status, stage.Source = mark.status, stateSource
			case routed && step.Decision == "skip":
				stage.Status, stage.Source = "skipped", ExecutionPlanPath
			case before(definition, current, reached):
				stage.Status = "unrecorded"
			case routed && step.Decision == "execute" || definition.always:
				stage.Status = "planned"
				if routed {
					stage.Source = ExecutionPlanPath
				}
			default:
				stage.Status = "undecided"
			}
			stage.Approval = stageApproval(stage, definition.Gate, approved[definition.ID])
			stages = append(stages, stage)
		}
		for _, extra := range extras {
			if extra.Phase == phase {
				stages = append(stages, extra)
			}
		}
		if name, found := strings.CutPrefix(currentExtra, phase+"\x00"); found {
			id := stageSlug(name)
			if id != "" && !containsStage(stages, id) {
				stages = append(stages, StageProgress{ID: id, Phase: phase, Title: name, Scope: "project",
					Status: "current", Approval: "not-required", Source: stateSource})
			}
		}
	}
	return stages
}

func stageApproval(stage StageProgress, gate string, audited bool) string {
	switch {
	case gate == "" || stage.Status == "skipped":
		return "not-required"
	case stage.Status == "current":
		return "pending"
	case audited:
		return "recorded"
	case stage.Status == "done":
		return "missing"
	}
	return "pending"
}

// before reports whether the stage precedes the current position. Without a
// recognized current stage, only earlier phases count as passed.
func before(definition, current *StageDefinition, reached int) bool {
	if current == nil {
		return phaseOrder(definition.Phase) < reached
	}
	for i := range stageCatalog {
		switch &stageCatalog[i] {
		case definition:
			return true
		case current:
			return false
		}
	}
	return false
}

func phaseOrder(phase string) int {
	switch phase {
	case "inception":
		return 1
	case "construction":
		return 2
	case "operations":
		return 3
	}
	return 0
}

func finishedSituation(stage string) bool {
	stage = strings.ToLower(stage)
	return strings.Contains(stage, "complete") || strings.Contains(stage, "conclu")
}

// readStageMarks reads the Stage Progress checklist. A line that names the
// current unit wins over other lines of the same stage. Unknown items become
// extra stages with their own names.
func readStageMarks(markdown, unit string) (map[string]stageMarkLine, []StageProgress) {
	marks := map[string]stageMarkLine{}
	var extras []StageProgress
	seen := map[string]bool{}
	phase := ""
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "##") {
			phase = ""
			if heading, ok := strings.CutPrefix(line, "### "); ok {
				heading = strings.ToLower(strings.TrimSpace(strings.Trim(heading, "*")))
				for _, known := range []string{"inception", "construction", "operations"} {
					if strings.Contains(heading, known) {
						phase = known
					}
				}
			}
			continue
		}
		match := stageMark.FindStringSubmatch(line)
		if phase == "" || match == nil {
			continue
		}
		text := match[2]
		mark := stageMarkLine{decision: lineDecision(text), unit: unit != "" && strings.Contains(text, unit)}
		skipped := skipWord.MatchString(text)
		switch match[1] {
		case "x", "X":
			mark.status = "done"
			if skipped {
				mark.status = "skipped"
			}
		case "-", "R", "?":
			mark.status = "current"
		case "S":
			mark.status = "skipped"
		default:
			switch mark.decision {
			case "skip":
				mark.status = "skipped"
			case "execute":
				mark.status = "planned"
			default:
				mark.status = "undecided"
			}
		}
		if stage := matchStage(text); stage != nil {
			if old, found := marks[stage.ID]; !found || mark.unit && !old.unit {
				marks[stage.ID] = mark
			}
			continue
		}
		name := stageName(text)
		id := stageSlug(name)
		if id == "" || seen[id] || catalogID(id) || len(extras) == maxExtraStages {
			continue
		}
		seen[id] = true
		extras = append(extras, StageProgress{ID: id, Phase: phase, Title: name, Scope: "project",
			Status: mark.status, Decision: mark.decision, Approval: "not-required", Source: stateSource})
	}
	return marks, extras
}

func stageName(text string) string {
	for _, separator := range []string{" - ", " (", " — ", " – ", ":"} {
		text, _, _ = strings.Cut(text, separator)
	}
	return clip(strings.TrimSpace(strings.Trim(strings.TrimSpace(text), "*_`")), 80)
}

func stageSlug(name string) string {
	return strings.Trim(slugBreak.ReplaceAllString(strings.ToLower(name), "-"), "-")
}

func catalogID(id string) bool {
	for _, stage := range stageCatalog {
		if stage.ID == id {
			return true
		}
	}
	return false
}

func containsStage(stages []StageProgress, id string) bool {
	for _, stage := range stages {
		if stage.ID == id {
			return true
		}
	}
	return catalogID(id)
}

// RecordApprovals marks the stages that have an accepted approval receipt.
// Unit receipts count only for the current unit. The current stage keeps its
// pending approval until the state file moves on.
func (state State) RecordApprovals(records []ApprovalRecord) []StageProgress {
	stages, unit := slices.Clone(state.Stages), state.unit
	approved := map[string]bool{}
	for _, record := range records {
		stage := matchStage(record.Stage)
		if stage == nil {
			stage = stageForGate(record.Gate)
		}
		if stage == nil || stage.Scope == "unit" && record.Unit != "" && unit != "" && record.Unit != unit {
			continue
		}
		approved[stage.ID] = true
	}
	for i := range stages {
		stage := &stages[i]
		if approved[stage.ID] && stage.Status != "current" && (stage.Approval == "missing" || stage.Approval == "pending") {
			stage.Approval = "recorded"
		}
	}
	return stages
}

// StageOf identifies the stage a receipt names, by its recorded stage or,
// for older receipts, by its gate.
func StageOf(stage, gate string) *StageDefinition {
	if definition := matchStage(stage); definition != nil {
		return definition
	}
	return stageForGate(gate)
}

func stageForGate(gate string) *StageDefinition {
	if gate == CodeGate {
		gate = ConstructionPlanGate
	}
	for i := range stageCatalog {
		if gate != "" && stageCatalog[i].Gate == gate {
			return &stageCatalog[i]
		}
	}
	return nil
}
