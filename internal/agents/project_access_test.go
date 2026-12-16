package agents

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"aidlc/internal/harness"
)

func TestProjectRole(t *testing.T) {
	for _, test := range []struct {
		mode     string
		observer bool
		role     projectRole
	}{
		{"planning", false, planning},
		{"ready", false, planning},
		{"construction", false, construction},
		{"construction", true, consultation},
		{"closed", true, ""},
	} {
		role, err := roleForProject(test.mode, test.observer)
		if role != test.role || (err != nil) != (test.role == "") {
			t.Fatalf("mode %s observer %v: got %q, %v", test.mode, test.observer, role, err)
		}
	}
}

func TestConsultationToolKind(t *testing.T) {
	for _, test := range []struct{ provider, kind, capability, expected string }{
		{"kiro", "", "fs_read", "read"},
		{"kiro", "", "fs_write", ""},
		{"kiro", "edit", "fs_read", "edit"},
		{"claude", "", "fs_read", ""},
		{"claude", "search", "", "search"},
	} {
		if got := consultationToolKind(test.provider, test.kind, test.capability); got != test.expected {
			t.Errorf("%s %s %s: expected %q, got %q", test.provider, test.kind, test.capability, test.expected, got)
		}
	}
}

func TestRestrictedProjectProcessReadsCheckoutAndCannotWrite(t *testing.T) {
	if !canRestrictProjectAgent() {
		t.Skip("requires macOS Seatbelt")
	}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	ctx := t.Context()
	if _, err := projectGit(ctx, root, "init", "--initial-branch=shared"); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(root, "source.txt")
	if err := os.WriteFile(source, []byte("checkout v1"), 0o600); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(t.TempDir(), "source.txt")
	if err := os.Symlink(source, alias); err != nil {
		t.Fatal(err)
	}
	store, err := harness.Open(root)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	protected, err := restrictedCheckoutPaths(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	artifacts, err := store.OpenPlanningArtifacts()
	if err != nil {
		t.Fatal(err)
	}
	defer artifacts.Close()
	for _, role := range []projectRole{consultation, planning} {
		t.Run(string(role), func(t *testing.T) {
			session := &coordinatorSession{store: store, role: role, protected: protected}
			expected := "checkout v1"
			if role == planning {
				session.planning = artifacts
				expected = "checkout v2"
				if err := os.WriteFile(source, []byte(expected), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			ctx := context.WithValue(t.Context(), turnScopeKey{}, session)
			args := []string{"-eu", "-c", `
test "$PWD" = "$1"
test "$(/usr/bin/git symbolic-ref --short HEAD)" = shared
test "$(cat source.txt)" = "$2"
if (printf 'denied' > source.txt) 2>/dev/null; then exit 11; fi
if /usr/bin/git symbolic-ref HEAD refs/heads/wrong 2>/dev/null; then exit 12; fi
if (printf 'denied' > "$3") 2>/dev/null; then exit 13; fi
if [ -n "${AIDLC_PLANNING_ARTIFACTS:-}" ]; then
    printf 'plan' > "$AIDLC_PLANNING_ARTIFACTS/vision.md"
fi
`, "fixture", root, expected, alias}
			executable, args, env := restrictProjectAgent(ctx, "/bin/sh", args, append(os.Environ(), "GIT_DIR=/invalid"))
			command := exec.CommandContext(ctx, executable, args...)
			command.Dir, command.Env = root, env
			if output, err := command.CombinedOutput(); err != nil {
				t.Fatalf("restricted process: %v\n%s", err, output)
			}
		})
	}
	if data, err := os.ReadFile(source); err != nil || string(data) != "checkout v2" {
		t.Fatalf("checkout source changed: %q, %v", data, err)
	}
	if data, err := os.ReadFile(filepath.Join(artifacts.Path, "vision.md")); err != nil || string(data) != "plan" {
		t.Fatalf("staged output missing: %q, %v", data, err)
	}
	admittedHead, err := currentCheckoutHead(ctx, root)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := projectGit(ctx, root, "symbolic-ref", "HEAD", "refs/heads/changed-by-user"); err != nil {
		t.Fatal(err)
	}
	session := coordinatorSession{store: store, role: planning, planning: artifacts,
		protected: protected, turnHead: admittedHead}
	if err := session.publishPlanning(); err == nil {
		t.Fatal("branch change did not invalidate the planning turn")
	}
	if _, err := os.Lstat(filepath.Join(root, "vision.md")); !os.IsNotExist(err) {
		t.Fatalf("publication modified the new branch: %v", err)
	}
}
