package workflow

import (
	"fmt"
	"strings"
	"testing"
)

func TestAuditEventsKeepOnlyHeadingsAndDates(t *testing.T) {
	long := strings.Repeat("Etapa muito longa ", 20)
	events := readAuditEvents("# Audit\n\n## Requirements Analysis - Approval\n**Timestamp**: 2026-12-01T10:05:00Z\n" +
		"**User Input**: \"Aprovo os requisitos com o segredo XYZ\"\n**AI Response**: \"ok\"\n\n---\n\n" +
		"## " + long + "\n**Timestamp**: não informado\n**AI Response**: " + strings.Repeat("x", 10000) + "\n\n" +
		"## Workflow Planning\n**Timestamp**: 2026-12-01 11:00:00\n**User Input**: \"\"\n**Context**: Workflow Planning approval prompt\n")
	if len(events) != 3 {
		t.Fatalf("events = %+v", events)
	}
	approval := events[0]
	if approval != (TimelineEvent{At: "2026-12-01T10:05:00Z", Actor: "person", Kind: "approve", Stage: "requirements-analysis",
		Title: "Requirements Analysis - Approval", Source: "audit"}) {
		t.Fatalf("approval = %+v", approval)
	}
	if events[1].At != "" || len([]rune(events[1].Title)) != 120 || events[1].Actor != "agent" || events[1].Kind != "agent" {
		t.Fatalf("long undated entry = %+v", events[1])
	}
	if events[2].At != "2026-12-01T11:00:00Z" || events[2].Kind != "agent" || events[2].Stage != "workflow-planning" {
		t.Fatalf("prompt entry = %+v", events[2])
	}
	for _, event := range events {
		if strings.Contains(fmt.Sprint(event), "XYZ") || strings.Contains(fmt.Sprint(event), "xxx") {
			t.Fatalf("the timeline carried audit text: %+v", event)
		}
	}
}

func TestTimelineShowsADecisionOnce(t *testing.T) {
	receipts := []TimelineEvent{
		{At: "2026-12-01T10:00:00Z", Actor: "person", Kind: "approve", Stage: "requirements-analysis", Title: "Aprovou Análise de requisitos", Source: "receipt"},
		{Actor: "person", Kind: "authorize", Title: "Autorizou Construction", Source: "receipt"},
	}
	audit := []TimelineEvent{
		{At: "2026-12-01T10:05:00Z", Actor: "person", Kind: "approve", Stage: "requirements-analysis", Title: "Requirements Analysis - Approval", Source: "audit"},
		{At: "2026-12-01T12:00:00Z", Actor: "person", Kind: "approve", Stage: "requirements-analysis", Title: "Second approval", Source: "audit"},
		{At: "2026-12-01T10:01:00Z", Actor: "agent", Kind: "agent", Stage: "requirements-analysis", Title: "Requirements document ready", Source: "audit"},
		{Actor: "person", Kind: "input", Title: "Undated input", Source: "audit"},
	}
	events, truncated := mergeTimeline(receipts, audit)
	var titles []string
	for _, event := range events {
		titles = append(titles, event.Title)
	}
	want := "Second approval|Requirements document ready|Aprovou Análise de requisitos|Autorizou Construction|Undated input"
	if truncated || strings.Join(titles, "|") != want {
		t.Fatalf("timeline = %v", titles)
	}
	var many []TimelineEvent
	for i := range maxTimeline + 10 {
		many = append(many, TimelineEvent{At: fmt.Sprintf("2026-01-01T00:%02d:%02dZ", i/60%60, i%60), Actor: "agent", Kind: "agent", Title: "e", Source: "audit"})
	}
	limited, truncated := mergeTimeline(nil, many)
	if len(limited) != maxTimeline || !truncated || limited[0].At != many[len(many)-1].At {
		t.Fatalf("limit kept %d events, newest %q", len(limited), limited[0].At)
	}
}
