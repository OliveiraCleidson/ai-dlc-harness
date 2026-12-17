package workflow

import (
	"errors"
	"io"
	"os"
	"path"
	"strings"
)

// Overview is the read-only projection behind the process surface. Each
// part that cannot be read becomes an issue without hiding the others.
type Overview struct {
	Version       int             `json:"version"`
	StateRevision string          `json:"stateRevision"`
	Work          *OverviewWork   `json:"work,omitempty"`
	Route         []RouteStep     `json:"route"`
	Units         []UnitOverview  `json:"units"`
	Stories       []StoryInfo     `json:"stories"`
	CodePlan      *CodePlan       `json:"codePlan,omitempty"`
	Timeline      []TimelineEvent `json:"timeline"`
	Issues        []ReadIssue     `json:"issues"`
	Truncated     []string        `json:"truncated"`
}

type OverviewWork struct {
	Title  string `json:"title"`
	Source string `json:"source"`
}

// UnitOverview is a unit with its board column and its stages.
type UnitOverview struct {
	UnitInfo
	Column          string      `json:"column"`
	Interrupted     bool        `json:"interrupted,omitempty"`
	ApprovalMissing bool        `json:"approvalMissing,omitempty"`
	Stages          []UnitStage `json:"stages"`
}

type UnitStage struct {
	Stage    string `json:"stage"`
	Status   string `json:"status"`
	Approval string `json:"approval"`
	Source   string `json:"source,omitempty"`
}

// unitStageFolders names the folder each unit stage writes under the unit.
var unitStageFolders = map[string]string{
	"functional-design": "functional-design", "nfr-requirements": "nfr-requirements", "nfr-design": "nfr-design",
	"infrastructure-design": "infrastructure-design", "code-generation": "code",
}

// ReadOverview reads the project without taking the turn lease or writing
// the state projection. Records and receipts come from the Harness.
func ReadOverview(workspace string, records []ApprovalRecord, receipts []TimelineEvent) (Overview, error) {
	state, err := InspectState(workspace)
	if err != nil {
		return Overview{}, err
	}
	root, err := os.OpenRoot(workspace)
	if err != nil {
		return Overview{}, err
	}
	defer root.Close()
	overview := Overview{Version: 1, StateRevision: state.SourceRevision, Route: []RouteStep{}, Units: []UnitOverview{},
		Stories: []StoryInfo{}, Timeline: []TimelineEvent{}, Issues: []ReadIssue{}, Truncated: []string{}}
	read := func(name string) (string, bool) {
		data, _, err := readProjectRegular(root, name, maxReviewDocument)
		switch {
		case err == nil:
			return string(data), true
		case !errors.Is(err, os.ErrNotExist):
			overview.Issues = append(overview.Issues, ReadIssue{Source: name, Code: "unreadable-document",
				Message: "O documento não pôde ser lido. Confira se ele tem até 1 MiB e fica dentro do projeto."})
		}
		return "", false
	}
	if vision, ok := read("vision.md"); ok {
		for line := range strings.SplitSeq(vision, "\n") {
			if title, level := headingText(strings.TrimSpace(line)); level == 1 {
				overview.Work = &OverviewWork{Title: clip(title, 120), Source: "vision.md"}
				break
			}
		}
	}
	if plan, ok := read(ExecutionPlanPath); ok {
		overview.Route = append(overview.Route, readRoute(plan)...)
	}
	audit, _ := read(AuditPath)
	auditApproved := auditApprovals(audit)

	var units []UnitInfo
	if document, ok := read(UnitsPath); ok {
		var truncated bool
		var issues []ReadIssue
		units, truncated, issues = readUnits(UnitsPath, document)
		overview.Issues = append(overview.Issues, issues...)
		if truncated {
			overview.Truncated = append(overview.Truncated, "units")
		}
		if graph, ok := read(UnitDependenciesPath); ok && len(units) > 0 {
			overview.Issues = append(overview.Issues, readDependencies(UnitDependenciesPath, graph, units)...)
		}
	}
	if document, ok := read(StoriesPath); ok {
		stories, truncated, issues := readStories(StoriesPath, document)
		overview.Issues = append(overview.Issues, issues...)
		if truncated {
			overview.Truncated = append(overview.Truncated, "stories")
		}
		if mapping, ok := read(UnitStoryMapPath); ok && len(units) > 0 && len(stories) > 0 {
			overview.Issues = append(overview.Issues, readStoryMap(UnitStoryMapPath, mapping, units, stories)...)
		}
		overview.Stories = append(overview.Stories, stories...)
	}

	current, _ := resolveUnit(state.unit, units)
	currentStage := matchStage(state.Stage)
	route := map[string]string{}
	for _, step := range overview.Route {
		route[step.Stage] = step.Decision
	}
	folders := unitFolders(root, units)
	plans := unitCodePlans(root, units)
	approved := unitApprovals(records, units)
	for _, unit := range units {
		isCurrent := unit.ID == current
		entry := UnitOverview{UnitInfo: unit, Stages: []UnitStage{}}
		hasDocuments := false
		for _, definition := range stageCatalog {
			folder, scoped := unitStageFolders[definition.ID]
			if !scoped {
				continue
			}
			stage := UnitStage{Stage: definition.ID}
			documents := ""
			if base, ok := folders[unit.ID]; ok && len(markdownIn(root, path.Join(base, folder), func(string) bool { return true })) > 0 {
				documents = path.Join(base, folder)
				hasDocuments = true
			}
			switch {
			case isCurrent && currentStage != nil && currentStage.ID == definition.ID:
				stage.Status, stage.Source = "current", stateSource
			case documents != "":
				stage.Status, stage.Source = "done", documents
			case route[definition.ID] == "skip":
				stage.Status, stage.Source = "skipped", ExecutionPlanPath
			case route[definition.ID] == "execute" || definition.always:
				stage.Status = "planned"
			default:
				stage.Status = "undecided"
			}
			switch {
			case stage.Status == "skipped":
				stage.Approval = "not-required"
			case stage.Status == "current":
				stage.Approval = "pending"
			case approved[unit.ID+"\x00"+definition.ID] || stage.Status == "done" && auditApproved[definition.ID]:
				stage.Approval = "recorded"
			case stage.Status == "done":
				stage.Approval = "missing"
			default:
				stage.Approval = "pending"
			}
			entry.Stages = append(entry.Stages, stage)
		}
		plan, hasPlan := plans[unit.ID]
		inCode := isCurrent && currentStage != nil && currentStage.ID == "code-generation"
		entry.Column, entry.Interrupted, entry.ApprovalMissing = boardColumn(unitProgress{
			current: isCurrent, openStop: isCurrent && state.Gate != "",
			codeApproved:     approved[unit.ID+"\x00code"],
			planComplete:     hasPlan && plan.Total > 0 && plan.Done == plan.Total,
			inCodeGeneration: inCode,
			planApproved:     approved[unit.ID+"\x00"+ConstructionPlanGate] || inCode && stagePart(state.Stage+" "+state.Status) == 2,
			hasDocuments:     hasDocuments,
		})
		if hasPlan && isCurrent {
			plan.Unit = unit.ID
			overview.CodePlan = &plan
		}
		overview.Units = append(overview.Units, entry)
	}
	ready := map[string]bool{}
	for _, unit := range overview.Units {
		ready[unit.ID] = unit.Column == ColumnCodeReady
	}
	for i := range overview.Stories {
		overview.Stories[i].Done = ready[overview.Stories[i].Unit]
	}
	var truncated bool
	overview.Timeline, truncated = mergeTimeline(receipts, readAuditEvents(audit))
	if truncated {
		overview.Truncated = append(overview.Truncated, "timeline")
	}
	return overview, nil
}

// unitFolders maps each unit to its folder under aidlc-docs/construction.
func unitFolders(root *os.Root, units []UnitInfo) map[string]string {
	folders := map[string]string{}
	for _, name := range directoryNames(root, constructionFolder, true) {
		if name == "plans" || name == "build-and-test" {
			continue
		}
		if unit, ok := resolveUnit(name, units); ok {
			if _, taken := folders[unit]; !taken {
				folders[unit] = path.Join(constructionFolder, name)
			}
		}
	}
	return folders
}

// unitCodePlans reads the code generation plan of each unit that has one.
func unitCodePlans(root *os.Root, units []UnitInfo) map[string]CodePlan {
	plans := map[string]CodePlan{}
	for _, name := range directoryNames(root, constructionPlans, false) {
		stem, ok := strings.CutSuffix(strings.ToLower(name), codePlanSuffix)
		if !ok {
			continue
		}
		unit, ok := resolveUnit(stem, units)
		if _, taken := plans[unit]; !ok || taken {
			continue
		}
		document := path.Join(constructionPlans, name)
		data, _, err := readProjectRegular(root, document, maxReviewDocument)
		if err != nil {
			continue
		}
		plan, issues := readCodePlan(document, string(data))
		if issues == nil {
			plans[unit] = plan
		}
	}
	return plans
}

// unitApprovals keys accepted unit receipts by unit and stage, and by unit
// and gate for the code plan and code approvals.
func unitApprovals(records []ApprovalRecord, units []UnitInfo) map[string]bool {
	approved := map[string]bool{}
	for _, record := range records {
		unit, ok := resolveUnit(record.Unit, units)
		if !ok {
			continue
		}
		approved[unit+"\x00"+record.Gate] = true
		stage := matchStage(record.Stage)
		if stage == nil {
			stage = stageForGate(record.Gate)
		}
		if stage != nil && (record.Gate != ConstructionPlanGate || stage.ID != "code-generation") {
			approved[unit+"\x00"+stage.ID] = true
		}
	}
	return approved
}

func directoryNames(root *os.Root, folder string, directories bool) []string {
	if err := checkProjectParents(root, folder+"/entry"); err != nil {
		return nil
	}
	directory, err := root.Open(folder)
	if err != nil {
		return nil
	}
	defer directory.Close()
	entries, err := directory.ReadDir(maxReviewFolder + 1)
	if err != nil && !errors.Is(err, io.EOF) || len(entries) > maxReviewFolder {
		return nil
	}
	var names []string
	for _, entry := range entries {
		if entry.Type().IsDir() == directories && (directories || entry.Type().IsRegular()) && !strings.HasPrefix(entry.Name(), ".") {
			names = append(names, entry.Name())
		}
	}
	return names
}
