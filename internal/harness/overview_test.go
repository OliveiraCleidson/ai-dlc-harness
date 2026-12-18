package harness

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// controlFiles fingerprints everything under .aidlc-interface.
func controlFiles(t *testing.T, root string) string {
	t.Helper()
	var entries []string
	err := filepath.WalkDir(filepath.Join(root, ".aidlc-interface"), func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		entries = append(entries, fmt.Sprintf("%s %d %d", path, info.Size(), info.ModTime().UnixNano()))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return strings.Join(entries, "\n")
}

func TestOverviewReadsDuringAnActiveTurnWithoutWriting(t *testing.T) {
	root := t.TempDir()
	store, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Stage Progress\n### INCEPTION PHASE\n- [x] Requirements Analysis\n"+
		"\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: In progress\n")
	put(t, root, "aidlc-docs/audit.md", "## Requirements Analysis - Approval\n**Timestamp**: 2026-12-01T10:03:00Z\n**User Input**: \"Aprovo\"\n")
	for _, row := range [][]string{
		{"approve", "approve-review", `{"Intent":{"ID":"approve"},"Text":"texto sigiloso"}`, "2026-12-01T10:00:00.000Z"},
		{"pending", "approve-plan", `{"Intent":{"ID":"pending"}}`, ""},
		{"internal", "write-questions-draft", `{}`, "2026-12-01T09:00:00.000Z"},
	} {
		state := "accepted"
		if row[0] == "pending" {
			state = "pending"
		}
		if _, err := store.db.Exec("INSERT INTO decisions VALUES (?,?,?,?,?)", row[0], row[1], "rev", row[2], state); err != nil {
			t.Fatal(err)
		}
		if row[3] != "" {
			if _, err := store.db.Exec("INSERT INTO journey_decision_audit VALUES (?,?,?,?)", row[0], "person", row[3], row[3]); err != nil {
				t.Fatal(err)
			}
		}
	}
	release, err := store.Lease(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	turn, err := store.db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer turn.Rollback()
	if _, err := turn.Exec("INSERT INTO decisions VALUES ('in-flight','approve-units','rev','{}','accepted')"); err != nil {
		t.Fatal(err)
	}
	before := controlFiles(t, root)
	started := time.Now()
	overview, err := Overview(root)
	if err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(started); elapsed > time.Second {
		t.Fatalf("overview waited for the active turn: %v", elapsed)
	}
	if after := controlFiles(t, root); after != before {
		t.Fatalf("overview wrote to the control folder:\n%s\n---\n%s", before, after)
	}
	if _, err := os.Lstat(filepath.Join(root, ".aidlc-interface/state.yaml")); err == nil {
		t.Fatal("overview wrote the state projection")
	}
	var titles []string
	for _, event := range overview.Timeline {
		titles = append(titles, event.Source+":"+event.Title+"@"+event.At)
		if strings.Contains(event.Title, "sigiloso") {
			t.Fatal("the timeline carried receipt text")
		}
	}
	if !slices.Equal(titles, []string{"receipt:Aprovou Análise de requisitos@2026-12-01T10:00:00Z"}) {
		t.Fatalf("timeline = %v", titles)
	}
}

func TestOverviewWithoutControlDatabase(t *testing.T) {
	root := t.TempDir()
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis\n")
	overview, err := Overview(root)
	if err != nil || overview.Version != 1 || overview.StateRevision == "" {
		t.Fatalf("overview = %+v, %v", overview, err)
	}
	if _, err := os.Lstat(filepath.Join(root, ".aidlc-interface")); err == nil {
		t.Fatal("overview created the control folder")
	}
}

// Would fail before the fix: a project without timeline events encoded
// "timeline": null, and the app rejected the whole overview.
func TestOverviewEncodesEmptyListsAsArrays(t *testing.T) {
	root := t.TempDir()
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Stage**: Code Generation\n")
	put(t, root, "aidlc-docs/audit.md", "# Auditoria\n")
	overview, err := Overview(root)
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := json.Marshal(overview)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(encoded, &fields); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"route", "units", "stories", "timeline", "issues", "truncated"} {
		if string(fields[name]) == "null" || fields[name] == nil {
			t.Errorf("%s = %s, want an array", name, fields[name])
		}
	}
}

// RN08: 30 units, 150 stories, and 500 events answer within 300 ms at p95.
func TestOverviewLatencyBudget(t *testing.T) {
	root := t.TempDir()
	var units, dependencies, stories, mapping, audit strings.Builder
	dependencies.WriteString("| Unit | Depends on |\n|---|---|\n")
	mapping.WriteString("| Story | Unit |\n|---|---|\n")
	for i := 1; i <= 30; i++ {
		fmt.Fprintf(&units, "## Unit %d: Unidade %d (`u%d-unidade`)\nResponsabilidades.\n\n", i, i, i)
		if i > 1 {
			fmt.Fprintf(&dependencies, "| u%d-unidade | u%d-unidade |\n", i, i-1)
		}
		put(t, root, fmt.Sprintf("aidlc-docs/construction/plans/u%d-unidade-code-generation-plan.md", i), "# Plano\n## Passos\n"+strings.Repeat("- [x] Passo\n", 20))
		put(t, root, fmt.Sprintf("aidlc-docs/construction/u%d-unidade/functional-design/business-logic-model.md", i), "# Modelo\n")
	}
	for i := 1; i <= 150; i++ {
		fmt.Fprintf(&stories, "### US-%03d: História %d\nComo pessoa, quero algo.\n\n", i, i)
		fmt.Fprintf(&mapping, "| US-%03d | u%d-unidade |\n", i, i%30+1)
	}
	for i := range 500 {
		fmt.Fprintf(&audit, "## Functional Design - Interaction %d\n**Timestamp**: 2026-12-01T%02d:%02d:00Z\n**User Input**: \"Resposta\"\n**AI Response**: \"Ok\"\n\n---\n\n", i, i/60%24, i%60)
	}
	put(t, root, "aidlc-docs/inception/application-design/unit-of-work.md", units.String())
	put(t, root, "aidlc-docs/inception/application-design/unit-of-work-dependency.md", dependencies.String())
	put(t, root, "aidlc-docs/inception/user-stories/stories.md", stories.String())
	put(t, root, "aidlc-docs/inception/application-design/unit-of-work-story-map.md", mapping.String())
	put(t, root, "aidlc-docs/audit.md", audit.String())
	put(t, root, statePath, "# AI-DLC State Tracking\n\n## Current Status\n- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u12-unidade\n"+
		"- **Current Stage**: Functional Design\n- **Status**: In progress\n")
	durations := make([]time.Duration, 20)
	for i := range durations {
		started := time.Now()
		overview, err := Overview(root)
		durations[i] = time.Since(started)
		if err != nil || len(overview.Units) != 30 || len(overview.Stories) != 150 || len(overview.Timeline) != 500 {
			t.Fatalf("overview: %d units, %d stories, %d events, %v", len(overview.Units), len(overview.Stories), len(overview.Timeline), err)
		}
	}
	slices.Sort(durations)
	p95 := durations[18]
	t.Logf("project overview p95 over 20 runs: %v (median %v)", p95, durations[10])
	if !raceDetector && p95 > 300*time.Millisecond {
		t.Fatalf("p95 %v exceeds the 300 ms budget", p95)
	}
}
