package workflow

import "strings"

// auditApprovals lists the catalog stages whose approval the audit log
// records. An entry counts when it names the stage in its heading or context
// and the person's input, or the entry itself, states the approval.
func auditApprovals(markdown string) map[string]bool {
	approved := map[string]bool{}
	var stage *StageDefinition
	var context string
	for line := range strings.SplitSeq(markdown, "\n") {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if heading, ok := strings.CutPrefix(trimmed, "## "); ok {
			stage, context = matchStage(heading), strings.ToLower(heading)
			if stage != nil && statesApproval(context) {
				approved[stage.ID] = true
			}
			continue
		}
		field := strings.TrimLeft(lower, "*_- ")
		switch {
		case strings.HasPrefix(field, "context"):
			if stage == nil {
				stage = matchStage(trimmed)
			}
			if stage != nil && statesApproval(field) {
				approved[stage.ID] = true
			}
		case strings.HasPrefix(field, "user input"):
			if stage != nil && (strings.Contains(field, "approv") || strings.Contains(field, "aprov")) {
				approved[stage.ID] = true
			}
		}
	}
	return approved
}

func statesApproval(text string) bool {
	for _, marker := range []string{"approved", "aprovad", "approval granted", "approval received", "aprovação recebida"} {
		if strings.Contains(text, marker) {
			return true
		}
	}
	return false
}
