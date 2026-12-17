package workflow

import "strings"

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
}

var stageCatalog = []StageDefinition{
	{ID: "workspace-detection", Phase: "inception", Title: "Detecção do workspace", Scope: "project",
		names: []string{"workspace detection", "detecção do workspace", "detecção de workspace"}},
	{ID: "reverse-engineering", Phase: "inception", Title: "Engenharia reversa", Scope: "project", Gate: ReverseEngineeringGate,
		names: []string{"reverse engineering", "engenharia reversa"}},
	{ID: "requirements-analysis", Phase: "inception", Title: "Análise de requisitos", Scope: "project", Gate: "review",
		names: []string{"requirements analysis", "análise de requisitos"}},
	{ID: "user-stories", Phase: "inception", Title: "Histórias de usuário", Scope: "project", Gate: StoriesGate,
		names: []string{"user stories", "histórias de usuário"}},
	{ID: "workflow-planning", Phase: "inception", Title: "Planejamento do workflow", Scope: "project", Gate: "plan",
		names: []string{"workflow planning", "planejamento do workflow"}},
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
		names: []string{"code generation", "codegen", "geração de código"}},
	{ID: "build-and-test", Phase: "construction", Title: "Build e testes", Scope: "project", Gate: "build-and-test",
		names: []string{"build and test", "build & test", "build e teste"}},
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
