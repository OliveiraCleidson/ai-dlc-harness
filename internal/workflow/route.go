package workflow

import (
	"regexp"
	"strings"
)

// RouteStep is one stage decision read from the execution plan.
type RouteStep struct {
	Stage    string `json:"stage"`
	Decision string `json:"decision,omitempty"`
	Reason   string `json:"reason,omitempty"`
}

const maxRouteReason = 280

var (
	routeDecision  = regexp.MustCompile(`(?i)\b(execute|skip|skipped)\b`)
	rationaleLabel = regexp.MustCompile(`(?i)rationale|justificativa`)
)

// readRoute reads the EXECUTE or SKIP decision and the rationale of each
// catalog stage named in a list item or heading. The first decision of a stage
// wins, and fenced blocks such as Mermaid diagrams are ignored.
func readRoute(markdown string) []RouteStep {
	var steps []RouteStep
	index := map[string]int{}
	current, fenced := -1, false
	for raw := range strings.SplitSeq(markdown, "\n") {
		line := strings.TrimSpace(raw)
		if strings.HasPrefix(line, "```") || strings.HasPrefix(line, "~~~") {
			fenced = !fenced
			continue
		}
		if fenced || line == "" {
			continue
		}
		// Headings and top-level items open a new context; nested items and
		// prose belong to the stage above them.
		opens := strings.HasPrefix(line, "#") || raw == strings.TrimLeft(raw, " \t") &&
			(strings.HasPrefix(line, "-") || strings.HasPrefix(line, "*") || line[0] >= '0' && line[0] <= '9')
		text, reason, hasReason := cutRationale(line)
		stage := matchStage(text)
		if opens && (stage != nil || !hasReason || strings.HasPrefix(line, "#")) {
			current = -1
			if stage != nil {
				position, seen := index[stage.ID]
				if !seen {
					position = len(steps)
					index[stage.ID] = position
					steps = append(steps, RouteStep{Stage: stage.ID})
				}
				current = position
			}
		}
		if current < 0 {
			continue
		}
		if steps[current].Decision == "" {
			steps[current].Decision = lineDecision(text)
		}
		if hasReason && steps[current].Reason == "" {
			steps[current].Reason = reason
		}
	}
	return steps
}

// lineDecision returns "execute" or "skip" when the line names only one.
func lineDecision(line string) string {
	var found string
	for _, match := range routeDecision.FindAllString(line, -1) {
		decision := "execute"
		if strings.HasPrefix(strings.ToLower(match), "skip") {
			decision = "skip"
		}
		if found != "" && found != decision {
			return ""
		}
		found = decision
	}
	return found
}

func cutRationale(line string) (string, string, bool) {
	found := rationaleLabel.FindStringIndex(line)
	if found == nil {
		return line, "", false
	}
	at := found[0]
	_, reason, labeled := strings.Cut(line[at:], ":")
	if !labeled {
		return line[:at], "", false
	}
	reason = strings.TrimSpace(strings.Trim(strings.TrimSpace(reason), "*_"))
	if strings.HasPrefix(reason, "[") && strings.HasSuffix(reason, "]") {
		// An unfilled template placeholder.
		reason = ""
	}
	return line[:at], clip(reason, maxRouteReason), reason != ""
}

func clip(text string, limit int) string {
	runes := []rune(text)
	if len(runes) <= limit {
		return text
	}
	return string(runes[:limit-1]) + "…"
}
