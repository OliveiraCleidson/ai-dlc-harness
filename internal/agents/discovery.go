package agents

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

type provider struct {
	id      string
	cli     string
	adapter string
	pkg     string
}

var providers = []provider{
	{id: "claude", cli: "claude", adapter: "claude-agent-acp", pkg: "@agentclientprotocol/claude-agent-acp@0.117.1"},
	{id: "codex", cli: "codex", adapter: "codex-acp", pkg: "@agentclientprotocol/codex-acp@2.16.0"},
	{id: "antigravity", cli: "agy"},
	{id: "kiro", cli: "kiro-cli"},
}

type Availability struct {
	ID                string `json:"id"`
	CLIPath           string `json:"cliPath,omitempty"`
	CLIVersion        string `json:"cliVersion,omitempty"`
	ACPPath           string `json:"acpPath,omitempty"`
	State             string `json:"state"`
	ProtocolVersion   int    `json:"protocolVersion,omitempty"`
	ACPVersion        string `json:"acpVersion,omitempty"`
	CanInstallAdapter bool   `json:"canInstallAdapter"`
	Transport         string `json:"transport,omitempty"`
}

func Discover(ctx context.Context) []Availability {
	result := make([]Availability, len(providers))
	for item := range discoverResults(ctx) {
		result[item.index] = item.status
	}
	return result
}

func StreamDiscovery(ctx context.Context, output io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	results := discoverResults(ctx)
	defer func() {
		cancel()
		for range results {
		}
	}()
	encoder := json.NewEncoder(output)
	for item := range results {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := encoder.Encode(item.status); err != nil {
			return err
		}
	}
	return ctx.Err()
}

type discoveryResult struct {
	index  int
	status Availability
}

func discoverResults(ctx context.Context) <-chan discoveryResult {
	search := newSearchPath()
	results := make(chan discoveryResult, len(providers))
	var workers sync.WaitGroup
	for index, item := range providers {
		workers.Go(func() {
			results <- discoveryResult{index: index, status: detect(ctx, search, item)}
		})
	}
	go func() {
		workers.Wait()
		close(results)
	}()
	return results
}

func detect(ctx context.Context, search searchPath, item provider) Availability {
	cli := search.find(item.cli)
	executable, arguments := item.acpCommand(search)
	status := Availability{ID: item.id, CLIPath: cli, ACPPath: executable, State: "missingCLI"}
	if item.id == "codex" && cli != "" {
		status.CLIVersion = version(ctx, search.env(), cli)
		if connection, err := startCodex(ctx, search.env(), cli); err == nil {
			connection.close()
			status.State = "ready"
			status.Transport = "app-server"
			return status
		}
	}
	if status.ACPPath == "" {
		if cli != "" && item.adapter != "" {
			status.State = "missingAdapter"
			status.CanInstallAdapter = search.installer(ctx, item) != ""
		}
		return status
	}

	status.State = "unverified"
	if details, ok := initialize(ctx, search.env(), status.ACPPath, arguments); ok {
		status.State = "ready"
		status.ProtocolVersion = details.ProtocolVersion
		status.ACPVersion = details.AgentInfo.Version
	}
	if cli != "" && (item.id == "antigravity" || item.id == "kiro") {
		status.CLIVersion = version(ctx, search.env(), cli)
	}
	if status.State == "unverified" && item.id == "antigravity" && predatesAntigravityACP(status.CLIVersion) {
		status.State = "updateCLI"
	}
	if status.State == "unverified" && item.adapter != "" {
		status.CanInstallAdapter = search.installer(ctx, item) != ""
	}
	return status
}

func (item provider) acpCommand(search searchPath) (string, []string) {
	if item.adapter != "" {
		return search.find(item.adapter), nil
	}
	return search.find(item.cli), []string{"acp"}
}

var semanticVersion = regexp.MustCompile(`[0-9]+\.[0-9]+\.[0-9]+`)

func version(parent context.Context, env []string, executable string) string {
	ctx, cancel := context.WithTimeout(parent, 2*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, executable, "--version")
	command.Dir = os.TempDir()
	command.Env = env
	command.WaitDelay = 250 * time.Millisecond
	output, err := command.Output()
	if err != nil {
		return ""
	}
	return semanticVersion.FindString(string(output))
}

func predatesAntigravityACP(version string) bool {
	major, rest, ok := strings.Cut(version, ".")
	if !ok {
		return false
	}
	minor, _, _ := strings.Cut(rest, ".")
	majorNumber, _ := strconv.Atoi(major)
	minorNumber, _ := strconv.Atoi(minor)
	return majorNumber < 1 || (majorNumber == 1 && minorNumber < 5)
}

func InstallAdapter(ctx context.Context, id string) error {
	return newSearchPath().installAdapter(ctx, id)
}

func (search searchPath) installAdapter(ctx context.Context, id string) error {
	index := slices.IndexFunc(providers, func(item provider) bool { return item.id == id })
	if index < 0 || providers[index].pkg == "" {
		return errors.New("esse agente usa ACP nativo ou não é reconhecido")
	}
	item := providers[index]
	npm := search.installer(ctx, item)
	if npm == "" {
		return errors.New("Node.js, npm ou pasta de dados do aplicativo indisponível")
	}
	if err := os.MkdirAll(search.managed, 0700); err != nil {
		return err
	}

	command := exec.CommandContext(ctx, npm, "install", "--prefix", search.managed, "--engine-strict", "--save-exact", "--no-audit", "--no-fund", item.pkg)
	command.Dir = search.managed
	command.Env = search.env()
	return command.Run()
}

type searchPath struct {
	dirs    []string
	managed string
}

func newSearchPath() searchPath {
	home, _ := os.UserHomeDir()
	config, _ := os.UserConfigDir()
	var search searchPath
	if config != "" {
		search.managed = filepath.Join(config, "AI DLC", "acp")
		search.dirs = append(search.dirs, filepath.Join(search.managed, "node_modules", ".bin"))
	}
	search.dirs = append(search.dirs, filepath.SplitList(os.Getenv("PATH"))...)
	if home != "" {
		for _, relative := range []string{".local/bin", "Library/pnpm/bin", "Library/pnpm", ".local/share/pnpm", ".npm-global/bin", ".volta/bin", ".bun/bin", ".asdf/shims"} {
			search.dirs = append(search.dirs, filepath.Join(home, relative))
		}
		nodeBins, _ := filepath.Glob(filepath.Join(home, ".nvm", "versions", "node", "*", "bin"))
		slices.Reverse(nodeBins)
		search.dirs = append(search.dirs, nodeBins...)
	}
	search.dirs = append(search.dirs, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin")
	search.dirs = slices.DeleteFunc(search.dirs, func(dir string) bool { return !filepath.IsAbs(dir) })
	return search
}

func (search searchPath) find(name string) string {
	for _, dir := range search.dirs {
		if path, err := exec.LookPath(filepath.Join(dir, name)); err == nil {
			return path
		}
	}
	return ""
}

func (search searchPath) installer(ctx context.Context, item provider) string {
	node := search.find("node")
	if search.managed == "" || node == "" {
		return ""
	}
	if item.id == "claude" {
		major, _, _ := strings.Cut(version(ctx, search.env(), node), ".")
		number, _ := strconv.Atoi(major)
		if number < 22 {
			return ""
		}
	}
	return search.find("npm")
}

func (search searchPath) env() []string {
	return append(os.Environ(), "PATH="+strings.Join(search.dirs, string(os.PathListSeparator)))
}
