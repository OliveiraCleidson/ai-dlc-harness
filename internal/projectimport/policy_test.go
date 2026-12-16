package projectimport

import (
	"path/filepath"
	"strings"
	"testing"

	"aidlc/internal/workflow"
)

func TestImportPreviewUsesTheInspectedSnapshot(t *testing.T) {
	plan := classifyPlan(Plan{Evidence: []Evidence{{Path: "aidlc-state.md", Digest: "state-v1"}}}, workflow.Adoption{
		State:   workflow.State{Phase: "inception"},
		Changes: []workflow.AdoptionFile{{Path: workflow.AdoptionState, After: "normalized"}},
	})
	if plan.Kind != "adopt" || len(plan.Changes) != 1 {
		t.Fatalf("unexpected preview: %+v", plan)
	}
	approved, err := planFingerprint(plan)
	if err != nil {
		t.Fatal(err)
	}
	plan.Fingerprint = approved
	request := Request{Fingerprint: approved, Strategy: "local"}
	if err := validatePreview(plan, request, false); err != nil {
		t.Fatal(err)
	}
	if err := validateStrategy(plan, request); err != nil {
		t.Fatal(err)
	}
	request.Strategy = "branch"
	if err := validateStrategy(plan, request); err == nil {
		t.Fatal("a local folder accepted a Git strategy")
	}
	plan.Evidence[0].Digest = "state-v2"
	plan.Fingerprint, err = planFingerprint(plan)
	if err != nil {
		t.Fatal(err)
	}
	if err := validatePreview(plan, request, false); err == nil || !strings.Contains(err.Error(), "mudou depois da prévia") {
		t.Fatalf("the prior confirmation authorized a changed preview: %v", err)
	}
}

func TestImportRecoveryComparesOnlyConfirmedChanges(t *testing.T) {
	root := filepath.Join("workspace", "project")
	state := workflow.AdoptionState
	receipt := Receipt{
		Request: Request{Strategy: "branch", Branch: "aidlc-import"},
		Plan: Plan{Folder: root, Kind: "adopt", Git: &Git{Root: root, Branch: "main", Head: "base"},
			Evidence: []Evidence{{Path: state, Digest: "old"}},
			Changes:  []workflow.AdoptionFile{{Path: state, Before: "old", After: "normalized"}}},
	}
	for _, test := range []struct {
		name, branch, head, digest, wantError string
		dirty                                 []string
	}{
		{name: "own change on approved branch", branch: "aidlc-import", head: "base", digest: "normalized", dirty: []string{" M " + state}},
		{name: "different branch", branch: "other", head: "base", digest: "normalized", wantError: "branch ou o commit base"},
		{name: "new commit", branch: "aidlc-import", head: "new-head", digest: "normalized", wantError: "branch ou o commit base"},
		{name: "external edits", branch: "aidlc-import", head: "base", digest: "normalized", dirty: []string{" M notes.md"}, wantError: "alterações locais"},
		{name: "changed state", branch: "aidlc-import", head: "base", digest: "changed", wantError: "mudou durante a importação"},
	} {
		t.Run(test.name, func(t *testing.T) {
			current := Plan{Folder: root, Kind: "compatible",
				Git:      &Git{Root: root, Branch: test.branch, Head: test.head, Dirty: test.dirty},
				Evidence: []Evidence{{Path: state, Digest: test.digest}}}
			err := validateResume(receipt, current, []string{state})
			if test.wantError == "" {
				if err != nil {
					t.Fatal(err)
				}
			} else if err == nil || !strings.Contains(err.Error(), test.wantError) {
				t.Fatalf("expected %q, got %v", test.wantError, err)
			}
		})
	}
}
