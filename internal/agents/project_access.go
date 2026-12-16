package agents

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"
)

type projectRole string

const (
	consultation projectRole = "consultation"
	planning     projectRole = "planning"
	construction projectRole = "construction"
)

func roleForProject(mode string, observer bool) (projectRole, error) {
	if mode == "closed" {
		return "", errors.New("o projeto foi encerrado com artefatos. Reabra a execução na interface")
	}
	if observer {
		return consultation, nil
	}
	if mode == "construction" {
		return construction, nil
	}
	return planning, nil
}

// Checkout paths, including a linked worktree's Git metadata, stay protected
// independently of the agent's prompts and of the tools it launches.
func restrictedCheckoutPaths(ctx context.Context, root string) ([]string, error) {
	paths := []string{root}
	for dir := root; ; dir = filepath.Dir(dir) {
		_, err := os.Lstat(filepath.Join(dir, ".git"))
		if err == nil {
			output, err := projectGit(ctx, root,
				"rev-parse", "--path-format=absolute", "--show-toplevel", "--absolute-git-dir", "--git-common-dir")
			if err != nil {
				return nil, fmt.Errorf("identificar o checkout Git para proteger a escrita: %w", err)
			}
			for _, location := range strings.Split(strings.TrimSuffix(string(output), "\n"), "\n") {
				if !filepath.IsAbs(location) {
					return nil, errors.New("o Git retornou um caminho de checkout inválido")
				}
				canonical, err := filepath.EvalSymlinks(location)
				if err != nil {
					return nil, err
				}
				if !slices.Contains(paths, canonical) {
					paths = append(paths, canonical)
				}
			}
			return paths, nil
		}
		if !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
		if filepath.Dir(dir) == dir {
			return paths, nil
		}
	}
}

func projectGit(ctx context.Context, root string, arguments ...string) ([]byte, error) {
	command := exec.CommandContext(ctx, "/usr/bin/git", append([]string{"--no-optional-locks", "-C", root}, arguments...)...)
	command.Env = slices.DeleteFunc(os.Environ(), func(value string) bool { return strings.HasPrefix(value, "GIT_") })
	return command.Output()
}

type checkoutHead struct {
	branch string
	commit string
}

func currentCheckoutHead(ctx context.Context, root string) (checkoutHead, error) {
	readRef := func(arguments ...string) (string, error) {
		output, err := projectGit(ctx, root, arguments...)
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() == 1 {
			return "", nil // Detached HEAD or a project with no initial commit.
		}
		return strings.TrimSpace(string(output)), err
	}
	branch, err := readRef("symbolic-ref", "--quiet", "HEAD")
	if err != nil {
		return checkoutHead{}, err
	}
	commit, err := readRef("rev-parse", "--verify", "--quiet", "HEAD")
	return checkoutHead{branch: branch, commit: commit}, err
}

func restrictProjectAgent(ctx context.Context, executable string, args, env []string) (string, []string, []string) {
	session, _ := ctx.Value(turnScopeKey{}).(*coordinatorSession)
	if session == nil {
		return executable, args, env
	}
	env = slices.DeleteFunc(slices.Clone(env), func(value string) bool {
		key, _, _ := strings.Cut(value, "=")
		switch key {
		case "PWD", "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE",
			"GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CEILING_DIRECTORIES", "AIDLC_PLANNING_ARTIFACTS":
			return true
		}
		return false
	})
	env = append(env, "PWD="+session.store.Root())
	if session.planning != nil {
		env = append(env, "AIDLC_PLANNING_ARTIFACTS="+session.planning.Path)
	}
	if len(session.protected) == 0 {
		return executable, args, env
	}
	var policy strings.Builder
	policy.WriteString("(version 1)(allow default)(deny file-write*")
	for _, root := range session.protected {
		fmt.Fprintf(&policy, " (subpath %s)", strconv.Quote(root))
	}
	policy.WriteByte(')')
	return "/usr/bin/sandbox-exec", append([]string{"-p", policy.String(), executable}, args...), env
}

func canRestrictProjectAgent() bool {
	if runtime.GOOS != "darwin" {
		return false
	}
	file, err := os.Stat("/usr/bin/sandbox-exec")
	return err == nil && file.Mode().IsRegular() && file.Mode().Perm()&0o111 != 0
}

func verifyProjectProtection(ctx context.Context, root string) error {
	check, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	executable, arguments, env := restrictProjectAgent(ctx, "/usr/bin/true", nil, os.Environ())
	command := exec.CommandContext(check, executable, arguments...)
	command.Dir, command.Env = root, env
	if err := command.Run(); err != nil {
		return fmt.Errorf("%w: não foi possível ativar a proteção de escrita do macOS: %w", ErrProjectAccessUnavailable, err)
	}
	return nil
}
