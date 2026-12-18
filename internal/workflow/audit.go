package workflow

import (
	"slices"
	"strings"
	"time"
)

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

// TimelineEvent is one step of the project history. Actor is person, agent,
// or harness. Source is receipt or audit. At is RFC 3339 in UTC, or empty
// when the source has no usable date.
type TimelineEvent struct {
	At     string `json:"at,omitempty"`
	Actor  string `json:"actor"`
	Kind   string `json:"kind"`
	Stage  string `json:"stage,omitempty"`
	Unit   string `json:"unit,omitempty"`
	Title  string `json:"title"`
	Source string `json:"source"`
}

const (
	maxTimeline     = 500
	duplicateWindow = 15 * time.Minute
)

var auditTimestamp = []string{time.RFC3339Nano, "2006-01-02T15:04:05", "2006-01-02 15:04:05Z07:00", "2006-01-02 15:04:05", "2006-01-02T15:04Z07:00", "2006-01-02"}

// readAuditEvents reads one event per "## " entry of the audit log. Only the
// heading becomes the title: inputs and responses stay out of the timeline.
func readAuditEvents(markdown string) []TimelineEvent {
	var events []TimelineEvent
	var event *TimelineEvent
	var context string
	finish := func() {
		if event == nil {
			return
		}
		if event.Stage == "" {
			if stage := matchStage(context); stage != nil {
				event.Stage = stage.ID
			}
		}
		if event.Kind == "" {
			event.Kind = map[string]string{"person": "input", "agent": "agent"}[event.Actor]
		}
		if event.Kind == "approve" && event.Stage == "" {
			event.Kind = "input"
		}
		events = append(events, *event)
		event = nil
	}
	fenced := false
	for line := range strings.SplitSeq(markdown, "\n") {
		trimmed := strings.TrimSpace(line)
		if fence(trimmed) {
			fenced = !fenced
		}
		if fenced {
			continue
		}
		if heading, ok := strings.CutPrefix(trimmed, "## "); ok {
			finish()
			heading = strings.TrimSpace(strings.Trim(strings.TrimSpace(heading), "*_"))
			event, context = &TimelineEvent{Actor: "agent", Title: clip(heading, 120), Source: "audit"}, ""
			if stage := matchStage(heading); stage != nil {
				event.Stage = stage.ID
			}
			if statesApproval(strings.ToLower(heading)) {
				event.Kind = "approve"
			}
			continue
		}
		if event == nil {
			continue
		}
		label, value, labeled := strings.Cut(trimmed, ":")
		if !labeled {
			continue
		}
		label = strings.ToLower(strings.TrimSpace(strings.Trim(strings.TrimSpace(label), "*_- ")))
		value = strings.TrimSpace(strings.Trim(strings.TrimSpace(value), "*_\"“”'` "))
		switch label {
		case "timestamp", "data", "data e hora":
			event.At = auditTime(value)
		case "user input", "entrada", "entrada do usuário":
			if value != "" {
				event.Actor = "person"
				if lower := strings.ToLower(value); strings.Contains(lower, "approv") || strings.Contains(lower, "aprov") {
					event.Kind = "approve"
				}
			}
		case "context", "contexto":
			context = trimmed
			if statesApproval(strings.ToLower(value)) {
				event.Kind = "approve"
			}
		}
	}
	finish()
	return events
}

func auditTime(value string) string {
	value = strings.TrimSpace(value)
	for _, layout := range auditTimestamp {
		if at, err := time.Parse(layout, value); err == nil {
			return at.UTC().Format(time.RFC3339)
		}
	}
	return ""
}

// mergeTimeline joins receipts and audit entries newest first, with undated
// events last. An audit entry that repeats a receipt within a short window is
// dropped. It returns whether older events were cut at the limit.
func mergeTimeline(receipts, audit []TimelineEvent) ([]TimelineEvent, bool) {
	// Never nil: the overview encodes an empty timeline as an array.
	events := append([]TimelineEvent{}, receipts...)
	for _, entry := range audit {
		if !slices.ContainsFunc(receipts, func(receipt TimelineEvent) bool { return sameDecision(receipt, entry) }) {
			events = append(events, entry)
		}
	}
	slices.SortStableFunc(events, func(a, b TimelineEvent) int {
		switch {
		case a.At == b.At:
			return 0
		case a.At == "":
			return 1
		case b.At == "":
			return -1
		}
		return strings.Compare(b.At, a.At)
	})
	if len(events) > maxTimeline {
		return events[:maxTimeline], true
	}
	return events, false
}

func sameDecision(receipt, entry TimelineEvent) bool {
	if entry.Actor != "person" || receipt.Stage == "" || receipt.Stage != entry.Stage || receipt.At == "" || entry.At == "" {
		return false
	}
	if (receipt.Kind == "approve") != (entry.Kind == "approve") {
		return false
	}
	left, errLeft := time.Parse(time.RFC3339, receipt.At)
	right, errRight := time.Parse(time.RFC3339, entry.At)
	return errLeft == nil && errRight == nil && left.Sub(right).Abs() <= duplicateWindow
}
