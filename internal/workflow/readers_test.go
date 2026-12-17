package workflow

import (
	"fmt"
	"slices"
	"strings"
	"testing"
)

const (
	unitsDocument = "# Units of Work\n\n## Unit Definitions\n\n" +
		"## Unit 1: Orders (`u1-orders`)\nResponsável pelos pedidos.\n\n" +
		"## Unit 2: Billing\n\n### u3-catalog\n\n```text\n## Unit 9: Ignored\n```\n"
	storiesDocument = "# Stories\n\n### US-01: Fazer pedido\n- Depends on US-02\n\n" +
		"### US-02 - Pagar pedido\n\n- Story 1.1: Ver catálogo\n\n| ID | Title |\n|---|---|\n| HU-7 | Cancelar |\n\n" +
		"Texto que cita US-99 não define história.\n### US-01: Duplicada\n"
)

func sampleUnits(t *testing.T) []UnitInfo {
	t.Helper()
	units, truncated, issues := readUnits(UnitsPath, unitsDocument)
	if truncated || issues != nil {
		t.Fatalf("units: truncated=%t issues=%v", truncated, issues)
	}
	return units
}

func dependencies(units []UnitInfo) map[string][]string {
	result := map[string][]string{}
	for _, unit := range units {
		result[unit.ID] = unit.DependsOn
	}
	return result
}

func issueCodes(issues []ReadIssue) []string {
	var codes []string
	for _, issue := range issues {
		codes = append(codes, issue.Code)
	}
	return codes
}

func TestReadUnitsFromHeadingsAndTables(t *testing.T) {
	units := sampleUnits(t)
	var ids []string
	for _, unit := range units {
		ids = append(ids, unit.ID)
	}
	if !slices.Equal(ids, []string{"u1-orders", "billing", "u3-catalog"}) || units[0].Name != "Orders (`u1-orders`)" {
		t.Fatalf("units = %+v", units)
	}
	table, _, issues := readUnits(UnitsPath, "| Unit | Responsibility |\n|---|---|\n| Orders | Pedidos |\n| Billing | Cobrança |\n")
	if issues != nil || len(table) != 2 || table[1].ID != "billing" {
		t.Fatalf("table units = %+v %v", table, issues)
	}
	duplicate, _, issues := readUnits(UnitsPath, "## Unit 1: Orders\n## Unit 2: Orders\n")
	if len(duplicate) != 1 || !slices.Equal(issueCodes(issues), []string{"duplicate-unit"}) {
		t.Fatalf("duplicate units = %+v %v", duplicate, issues)
	}
	if units, _, issues := readUnits(UnitsPath, "# Sem unidades\n\nTexto livre.\n"); units != nil ||
		!slices.Equal(issueCodes(issues), []string{"unreadable-units"}) {
		t.Fatalf("unreadable units = %+v %v", units, issues)
	}
	var many strings.Builder
	for i := range maxUnits + 5 {
		fmt.Fprintf(&many, "## Unit %d: Unidade %d\n", i, i)
	}
	limited, truncated, _ := readUnits(UnitsPath, many.String())
	if len(limited) != maxUnits || !truncated {
		t.Fatalf("limit: %d units, truncated=%t", len(limited), truncated)
	}
}

func TestReadDependenciesInEveryFormat(t *testing.T) {
	for name, test := range map[string]struct {
		document string
		want     map[string][]string
		issues   []string
	}{
		"depends on table": {"| Unit | Depends on |\n|---|---|\n| Orders | Billing, u3-catalog |\n| Billing | None |\n| u3-catalog | — |\n",
			map[string][]string{"u1-orders": {"billing", "u3-catalog"}, "billing": {}, "u3-catalog": {}}, nil},
		"portuguese table": {"| Unidade | Depende de |\n|---|---|\n| Unit 2 | Orders e Catalog |\n",
			map[string][]string{"u1-orders": {}, "billing": {"u1-orders", "u3-catalog"}, "u3-catalog": {}}, nil},
		"matrix": {"| | Orders | Billing | u3-catalog |\n|---|---|---|---|\n| Orders | | X | |\n| Billing | | | ✓ |\n| u3-catalog | | | |\n",
			map[string][]string{"u1-orders": {"billing"}, "billing": {"u3-catalog"}, "u3-catalog": {}}, nil},
		"mermaid": {"```mermaid\nflowchart LR\n  O[Orders] -->|chama| B[Billing]\n  B -.-> C(u3-catalog)\n  C --- O\n```\n",
			map[string][]string{"u1-orders": {"billing"}, "billing": {"u3-catalog"}, "u3-catalog": {}}, nil},
		"cycle": {"| Unit | Depends on |\n|---|---|\n| Orders | Billing |\n| Billing | Orders |\n",
			map[string][]string{"u1-orders": {"billing"}, "billing": {"u1-orders"}, "u3-catalog": {}}, []string{"dependency-cycle"}},
		"unknown unit": {"| Unit | Depends on |\n|---|---|\n| Orders | Shipping |\n",
			map[string][]string{"u1-orders": {}, "billing": {}, "u3-catalog": {}}, []string{"unknown-unit"}},
		"malformed": {"Orders depende de Billing.\n| quebrada\n",
			map[string][]string{"u1-orders": {}, "billing": {}, "u3-catalog": {}}, []string{"unreadable-dependencies"}},
	} {
		t.Run(name, func(t *testing.T) {
			units := sampleUnits(t)
			issues := readDependencies(UnitDependenciesPath, test.document, units)
			got := dependencies(units)
			for id, want := range test.want {
				if !slices.Equal(got[id], want) {
					t.Errorf("%s depends on %v, want %v", id, got[id], want)
				}
			}
			if !slices.Equal(issueCodes(issues), test.issues) {
				t.Errorf("issues = %v, want %v", issues, test.issues)
			}
		})
	}
}

func TestReadStoriesAndTheirUnits(t *testing.T) {
	stories, truncated, issues := readStories(StoriesPath, storiesDocument)
	if truncated || issues != nil {
		t.Fatalf("stories: truncated=%t issues=%v", truncated, issues)
	}
	var lines []string
	for _, story := range stories {
		lines = append(lines, story.ID+"="+story.Title)
	}
	if !slices.Equal(lines, []string{"US-01=Fazer pedido", "US-02=Pagar pedido", "Story 1.1=Ver catálogo", "HU-7=Cancelar"}) {
		t.Fatalf("stories = %v", lines)
	}
	units := sampleUnits(t)
	for name, test := range map[string]struct {
		document string
		want     []string
		issues   []string
	}{
		"table": {"| Story | Unit |\n|---|---|\n| US-01, US-02 | Orders |\n| Story 1.1 | u3-catalog |\n",
			[]string{"u1-orders", "u1-orders", "u3-catalog", ""}, nil},
		"headings": {"## Unit 2: Billing\n- US-02\n- HU-7\n## Orders\n- US-01 Fazer pedido\n",
			[]string{"u1-orders", "billing", "", "billing"}, nil},
		"arrows": {"- US-01 → Orders\n- Story 1.1 -> u3-catalog\n- HU-7: Shipping\n",
			[]string{"u1-orders", "", "u3-catalog", ""}, []string{"unknown-unit"}},
		"duplicate": {"| Story | Unit |\n|---|---|\n| US-01 | Orders |\n| US-01 | Billing |\n",
			[]string{"u1-orders", "", "", ""}, []string{"duplicate-story"}},
		"malformed": {"Nada mapeado aqui.\n", []string{"", "", "", ""}, []string{"unreadable-story-map"}},
	} {
		t.Run(name, func(t *testing.T) {
			mapped := slices.Clone(stories)
			issues := readStoryMap(UnitStoryMapPath, test.document, units, mapped)
			var got []string
			for _, story := range mapped {
				got = append(got, story.Unit)
			}
			if !slices.Equal(got, test.want) || !slices.Equal(issueCodes(issues), test.issues) {
				t.Fatalf("map = %v %v, want %v %v", got, issues, test.want, test.issues)
			}
		})
	}
	var many strings.Builder
	for i := range maxStories + 3 {
		fmt.Fprintf(&many, "### US-%03d: História %d\n", i, i)
	}
	if limited, truncated, _ := readStories(StoriesPath, many.String()); len(limited) != maxStories || !truncated {
		t.Fatalf("story limit: %d, truncated=%t", len(limited), truncated)
	}
	if _, _, issues := readStories(StoriesPath, "# Histórias\nTexto sem identificador.\n"); !slices.Equal(issueCodes(issues), []string{"unreadable-stories"}) {
		t.Fatalf("unreadable stories = %v", issues)
	}
}

func TestReadCodePlanBySection(t *testing.T) {
	plan, issues := readCodePlan("aidlc-docs/construction/plans/u1-orders-code-generation-plan.md",
		"# Plano\n- [x] Preparar\n## Domínio\n- [x] Entidades\n- [ ] Serviços\n  - [X] Sub-passo\n```\n- [ ] ignorado\n```\n## Testes\n- [ ] Unitários\n- [] inválido\n")
	if issues != nil || plan.Done != 3 || plan.Total != 5 {
		t.Fatalf("plan = %+v %v", plan, issues)
	}
	want := []CodePlanSection{{"Plano", 1, 1}, {"Domínio", 2, 3}, {"Testes", 0, 1}}
	if !slices.Equal(plan.Sections, want) {
		t.Fatalf("sections = %+v", plan.Sections)
	}
	if _, issues := readCodePlan("plan.md", "# Plano sem caixas\n1. Passo\n"); !slices.Equal(issueCodes(issues), []string{"unreadable-code-plan"}) {
		t.Fatalf("unreadable plan = %v", issues)
	}
	var many strings.Builder
	for i := range maxPlanSections + 2 {
		fmt.Fprintf(&many, "## Seção %d\n- [x] Passo\n", i)
	}
	if plan, _ := readCodePlan("plan.md", many.String()); len(plan.Sections) != maxPlanSections || plan.Total != maxPlanSections+2 {
		t.Fatalf("section limit: %d sections, %d steps", len(plan.Sections), plan.Total)
	}
}

func TestBoardColumnsFollowTheFirstRule(t *testing.T) {
	for _, test := range []struct {
		unit                         unitProgress
		column                       string
		interrupted, approvalMissing bool
	}{
		{unitProgress{current: true, openStop: true, codeApproved: true}, ColumnYourTurn, false, false},
		{unitProgress{codeApproved: true, hasDocuments: true}, ColumnCodeReady, false, false},
		{unitProgress{planComplete: true, hasDocuments: true}, ColumnCodeReady, false, true},
		{unitProgress{current: true, planComplete: true, inCodeGeneration: true, planApproved: true}, ColumnGenerating, false, false},
		{unitProgress{current: true, inCodeGeneration: true}, ColumnDesign, false, false},
		{unitProgress{hasDocuments: true}, ColumnDesign, true, false},
		{unitProgress{}, ColumnQueue, false, false},
	} {
		column, interrupted, missing := boardColumn(test.unit)
		if column != test.column || interrupted != test.interrupted || missing != test.approvalMissing {
			t.Errorf("%+v → %s interrupted=%t missing=%t", test.unit, column, interrupted, missing)
		}
	}
}

func FuzzReadRoute(f *testing.F) {
	f.Add(progressPlan)
	f.Add("1. Units Generation - *Rationale:* x\n- **Rationale**:\n```\n")
	f.Fuzz(func(t *testing.T, document string) {
		for _, step := range readRoute(document) {
			if !catalogID(step.Stage) || len([]rune(step.Reason)) > maxRouteReason ||
				step.Decision != "" && step.Decision != "execute" && step.Decision != "skip" {
				t.Fatalf("invalid step %+v", step)
			}
		}
	})
}

func FuzzReadUnitsAndDependencies(f *testing.F) {
	f.Add(unitsDocument, "| Unit | Depends on |\n|---|---|\n| Orders | Billing |\n")
	f.Add("| Unit |\n|---|\n| a-b |\n", "```mermaid\nA[a-b] --> A\n```\n| | a-b |\n|-|-|\n| a-b | x |\n")
	f.Fuzz(func(t *testing.T, definitions, graph string) {
		units, _, issues := readUnits(UnitsPath, definitions)
		if len(units) > maxUnits || len(units) == 0 && issues == nil {
			t.Fatalf("units without a reason: %d %v", len(units), issues)
		}
		readDependencies(UnitDependenciesPath, graph, units)
		known := map[string]bool{}
		for _, unit := range units {
			known[unit.ID] = true
		}
		for _, unit := range units {
			for _, target := range unit.DependsOn {
				if !known[target] || target == unit.ID {
					t.Fatalf("%s depends on %q", unit.ID, target)
				}
			}
		}
	})
}

func FuzzReadStoriesAndMap(f *testing.F) {
	f.Add(storiesDocument, "| Story | Unit |\n|---|---|\n| US-01 | Orders |\n")
	f.Add("- US-1\n| US-2 |\n", "## u1-orders\n- US-1 → u1-orders\n")
	f.Fuzz(func(t *testing.T, document, mapping string) {
		stories, _, issues := readStories(StoriesPath, document)
		if len(stories) > maxStories || len(stories) == 0 && issues == nil {
			t.Fatalf("stories without a reason: %d %v", len(stories), issues)
		}
		units, _, _ := readUnits(UnitsPath, unitsDocument)
		readStoryMap(UnitStoryMapPath, mapping, units, stories)
		for _, story := range stories {
			if story.Unit != "" && !slices.ContainsFunc(units, func(unit UnitInfo) bool { return unit.ID == story.Unit }) {
				t.Fatalf("story %s mapped to unknown unit %q", story.ID, story.Unit)
			}
		}
	})
}

func FuzzReadCodePlan(f *testing.F) {
	f.Add("# Plano\n- [x] Passo\n## Outro\n- [ ] Passo\n")
	f.Fuzz(func(t *testing.T, document string) {
		plan, issues := readCodePlan("plan.md", document)
		sum := 0
		for _, section := range plan.Sections {
			if section.Done > section.Total {
				t.Fatalf("section %+v", section)
			}
			sum += section.Total
		}
		if plan.Done > plan.Total || sum > plan.Total || len(plan.Sections) > maxPlanSections || plan.Total == 0 && issues == nil {
			t.Fatalf("plan %+v %v", plan, issues)
		}
	})
}
