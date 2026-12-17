package projectimport

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"aidlc/internal/workflow"
)

type Git struct {
	Root      string   `json:"root,omitempty"`
	Branch    string   `json:"branch,omitempty"`
	Head      string   `json:"head,omitempty"`
	Suggested string   `json:"suggested,omitempty"`
	Dirty     []string `json:"dirty,omitempty"`
	Conflicts []string `json:"conflicts,omitempty"`
	Busy      bool     `json:"busy,omitempty"`
}

func gitCommand(ctx context.Context, folder string, arguments ...string) ([]byte, error) {
	command := exec.CommandContext(ctx, "git", append([]string{"--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=" + os.DevNull}, arguments...)...)
	command.Dir = folder
	for _, entry := range os.Environ() {
		if !strings.HasPrefix(entry, "GIT_") && !strings.HasPrefix(entry, "LC_ALL=") {
			command.Env = append(command.Env, entry)
		}
	}
	command.Env = append(command.Env, "GIT_OPTIONAL_LOCKS=0", "GIT_TERMINAL_PROMPT=0", "LC_ALL=C")
	var output boundedGitOutput
	command.Stdout = &output
	var stderr boundedGitOutput
	command.Stderr = &stderr
	if err := command.Run(); err != nil {
		message := strings.TrimSpace(stderr.String())
		if message == "" {
			return nil, err
		}
		return nil, fmt.Errorf("%s: %w", message, err)
	}
	return output.Bytes(), nil
}

type boundedGitOutput struct{ buffer bytes.Buffer }

func (output *boundedGitOutput) Write(data []byte) (int, error) {
	if output.buffer.Len()+len(data) > 512<<10 {
		return 0, errors.New("a saída do Git excede o limite da importação")
	}
	return output.buffer.Write(data)
}
func (output *boundedGitOutput) String() string { return output.buffer.String() }
func (output *boundedGitOutput) Bytes() []byte  { return output.buffer.Bytes() }

func gitText(ctx context.Context, folder string, args ...string) (string, error) {
	out, err := gitCommand(ctx, folder, args...)
	return strings.TrimRight(string(out), "\r\n"), err
}

func inspectGit(ctx context.Context, folder string) (*Git, error) {
	name, err := gitText(ctx, folder, "rev-parse", "--show-toplevel")
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		for parent := folder; ; parent = filepath.Dir(parent) {
			if _, statErr := os.Lstat(filepath.Join(parent, ".git")); !errors.Is(statErr, os.ErrNotExist) {
				return nil, fmt.Errorf("não foi possível verificar o Git: %w", err)
			}
			if filepath.Dir(parent) == parent {
				break
			}
		}
		return nil, nil
	}
	root, err := filepath.EvalSymlinks(name)
	if err != nil {
		return nil, err
	}
	if rel, err := filepath.Rel(root, folder); err != nil || !filepath.IsLocal(rel) {
		return nil, errors.New("a pasta selecionada está fora da raiz Git detectada")
	}
	git := &Git{Root: root, Dirty: []string{}}
	git.Branch, _ = gitText(ctx, root, "symbolic-ref", "--quiet", "--short", "HEAD")
	git.Head, _ = gitText(ctx, root, "rev-parse", "--verify", "HEAD")
	relative, err := filepath.Rel(root, folder)
	if err != nil {
		return nil, err
	}
	arguments := []string{"status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."}
	for _, name := range []string{"turn.sqlite3", "workflow.sqlite3"} {
		for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
			arguments = append(arguments, ":(exclude,literal)"+filepath.ToSlash(filepath.Join(relative, ".aidlc-interface", name+suffix)))
		}
	}
	arguments = append(arguments, ":(exclude,literal)"+filepath.ToSlash(filepath.Join(relative, workflow.UpgradeJournal)))
	list, err := gitCommand(ctx, root, arguments...)
	if err != nil {
		return nil, err
	}
	git.Dirty = strings.Split(strings.TrimSuffix(string(list), "\x00"), "\x00")
	if len(list) == 0 {
		git.Dirty = []string{}
	}
	dir, err := gitText(ctx, root, "rev-parse", "--absolute-git-dir")
	if err != nil {
		return nil, err
	}
	for _, marker := range []string{"MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "rebase-merge", "sequencer", "BISECT_START"} {
		if _, err := os.Lstat(filepath.Join(dir, marker)); !errors.Is(err, os.ErrNotExist) {
			git.Busy = true
			break
		}
	}
	if git.Head != "" && len(git.Dirty) == 0 && !git.Busy {
		base := "aidlc/importar-" + slug(filepath.Base(folder))
		git.Suggested = base
		for suffix := 2; suffix <= 30; suffix++ {
			if _, err := gitText(ctx, root, "show-ref", "--verify", "--quiet", "refs/heads/"+git.Suggested); err != nil {
				break
			}
			git.Suggested = fmt.Sprintf("%s-%d", base, suffix)
		}
	}
	return git, nil
}

func slug(name string) string {
	var normalized strings.Builder
	dash := false
	for _, r := range strings.ToLower(name) {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9') {
			dash = true
			continue
		}
		if dash && normalized.Len() != 0 {
			normalized.WriteByte('-')
		}
		dash = false
		normalized.WriteRune(r)
		if normalized.Len() >= 42 {
			break
		}
	}
	if normalized.Len() == 0 {
		return "projeto"
	}
	return normalized.String()
}

func dirtyPaths(entries []string) []string {
	var result []string
	for index := 0; index < len(entries); index++ {
		entry := entries[index]
		if len(entry) < 4 {
			continue
		}
		result = append(result, entry[3:])
		if strings.ContainsAny(entry[:2], "RC") && index+1 < len(entries) {
			index++
			result = append(result, entries[index])
		}
	}
	return result
}

func dirtyTargets(folder string, git Git, paths []string) []string {
	var targets []string
	for _, name := range paths {
		rel, err := filepath.Rel(git.Root, filepath.Join(folder, filepath.FromSlash(name)))
		if err != nil {
			targets = append(targets, name)
			continue
		}
		rel = strings.ToLower(filepath.ToSlash(rel))
		for _, dirty := range dirtyPaths(git.Dirty) {
			dirty = strings.ToLower(dirty)
			if dirty == rel || strings.HasPrefix(dirty, rel+"/") || strings.HasPrefix(rel, dirty+"/") {
				targets = append(targets, name)
				break
			}
		}
	}
	return targets
}

// InspectChangeGit applies the same checkout rules to another project file
// operation, with a branch name appropriate to that operation.
func InspectChangeGit(ctx context.Context, folder string, paths []string, verb string) (*Git, error) {
	git, err := inspectGit(ctx, folder)
	if err != nil || git == nil {
		return git, err
	}
	git.Conflicts = dirtyTargets(folder, *git, paths)
	if git.Suggested == "" || verb == "importar" {
		return git, nil
	}
	base := "aidlc/" + verb + "-" + slug(filepath.Base(folder))
	git.Suggested = base
	for suffix := 2; suffix <= 30; suffix++ {
		if _, err := gitText(ctx, git.Root, "show-ref", "--verify", "--quiet", "refs/heads/"+git.Suggested); err != nil {
			break
		}
		git.Suggested = fmt.Sprintf("%s-%d", base, suffix)
	}
	return git, nil
}

func ValidateGitChoice(ctx context.Context, git *Git, request Request) error {
	return validateChoice(ctx, Plan{Git: git}, request)
}

func CreateConfirmedBranch(ctx context.Context, git Git, branch string) error {
	canonical, err := gitText(ctx, git.Root, "check-ref-format", "--branch", branch)
	if err != nil || canonical != branch || strings.HasPrefix(branch, "-") {
		return errors.New("o nome da branch não é válido")
	}
	_, err = gitText(ctx, git.Root, "switch", "--no-guess", "--create", branch, git.Head)
	return err
}
