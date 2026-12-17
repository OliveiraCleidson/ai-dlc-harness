package workflow

import (
	"regexp"
	"strings"
)

const maxPlanSections = 64

// CodePlan counts the steps of a code generation plan by section.
type CodePlan struct {
	Unit     string            `json:"unit"`
	Document string            `json:"document"`
	Done     int               `json:"done"`
	Total    int               `json:"total"`
	Sections []CodePlanSection `json:"sections"`
}

type CodePlanSection struct {
	Title string `json:"title"`
	Done  int    `json:"done"`
	Total int    `json:"total"`
}

var planStep = regexp.MustCompile(`^[-*]\s+\[([ xX])\]\s+\S`)

// readCodePlan counts checkboxes and groups them under the nearest heading.
// Steps past the section limit still count toward the totals.
func readCodePlan(source, markdown string) (CodePlan, []ReadIssue) {
	plan := CodePlan{Document: source, Sections: []CodePlanSection{}}
	section := -1
	title := ""
	fenced := false
	for line := range strings.SplitSeq(markdown, "\n") {
		line = strings.TrimSpace(line)
		if fence(line) {
			fenced = !fenced
		}
		if fenced {
			continue
		}
		if heading, level := headingText(line); level > 0 {
			title, section = clip(heading, 120), -1
			continue
		}
		match := planStep.FindStringSubmatch(line)
		if match == nil {
			continue
		}
		done := match[1] != " "
		plan.Total++
		if done {
			plan.Done++
		}
		if section < 0 && len(plan.Sections) < maxPlanSections {
			plan.Sections = append(plan.Sections, CodePlanSection{Title: title})
			section = len(plan.Sections) - 1
		}
		if section >= 0 {
			plan.Sections[section].Total++
			if done {
				plan.Sections[section].Done++
			}
		}
	}
	if plan.Total == 0 {
		return plan, []ReadIssue{{Source: source, Code: "unreadable-code-plan",
			Message: "Nenhum passo reconhecido. Use caixas \"- [ ]\" agrupadas por título."}}
	}
	return plan, nil
}
