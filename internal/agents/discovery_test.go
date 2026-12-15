package agents

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestDetectionRequiresACPHandshake(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	dir := t.TempDir()
	search := searchPath{dirs: []string{dir, "/bin"}}
	writeCommand(t, dir, "kiro-cli", `
if [ "$1" = "--version" ]; then printf 'kiro-cli 3.10.2\n'; exit; fi
IFS= read -r request
case "$request" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
printf '%s\n' 'starting ACP' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
`)
	kiro := detect(t.Context(), search, provider{id: "kiro", cli: "kiro-cli"})
	if kiro.State != "ready" || kiro.ProtocolVersion != 1 || kiro.CLIVersion != "3.10.2" {
		t.Fatalf("Kiro status = %+v", kiro)
	}

	writeCommand(t, dir, "agy", `if [ "$1" = "--version" ]; then printf '1.4.8\n'; else exit 2; fi`)
	old := detect(t.Context(), search, provider{id: "antigravity", cli: "agy"})
	if old.State != "updateCLI" || old.CLIVersion != "1.4.8" {
		t.Fatalf("old Antigravity status = %+v", old)
	}

	writeCommand(t, dir, "claude", `exit 0`)
	missing := detect(t.Context(), search, providers[0])
	if missing.State != "missingAdapter" || missing.CLIPath == "" || missing.ACPPath != "" {
		t.Fatalf("Claude should need an adapter: %+v", missing)
	}
}

func TestInstallUsesAppPrefixAndPinnedPackage(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	dir := t.TempDir()
	prefix := filepath.Join(dir, "AI DLC", "acp")
	search := searchPath{dirs: []string{dir, "/bin"}, managed: prefix}
	writeCommand(t, dir, "node", `printf 'v24.22.0\n'`)
	writeCommand(t, dir, "npm", `printf '%s\n' "$@" > npm-arguments`)

	if err := search.installAdapter(t.Context(), "kiro"); err == nil {
		t.Fatal("attempted to install an adapter for a native ACP CLI")
	}
	if err := search.installAdapter(t.Context(), "claude"); err != nil {
		t.Fatal(err)
	}
	file, err := os.ReadFile(filepath.Join(prefix, "npm-arguments"))
	if err != nil {
		t.Fatal(err)
	}
	arguments := strings.Split(strings.TrimSpace(string(file)), "\n")
	if len(arguments) != 8 || arguments[0] != "install" || arguments[1] != "--prefix" ||
		arguments[2] != prefix || arguments[7] != providers[0].pkg {
		t.Fatalf("unexpected installer arguments: %q", arguments)
	}
}

func writeCommand(t *testing.T, dir, name, body string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte("#!/bin/sh\n"+body+"\n"), 0700); err != nil {
		t.Fatal(err)
	}
}

func TestDiscoveryWithFinderPATH(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")

	localBin := filepath.Join(home, ".local", "bin")
	pnpmBin := filepath.Join(home, "Library", "pnpm", "bin")
	nodeBin := filepath.Join(home, ".nvm", "versions", "node", "v24.22.0", "bin")
	for _, dir := range []string{localBin, pnpmBin, nodeBin} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}

	const handshake = `
IFS= read -r request
case "$request" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
`
	for _, name := range []string{"claude", "codex"} {
		writeCommand(t, localBin, name, "exit 0")
	}
	for _, item := range []struct{ name, version string }{{"kiro-cli", "3.10.2"}, {"agy", "1.5.31"}} {
		writeCommand(t, localBin, item.name, `
case "$1" in --version) printf '%s\n' '`+item.version+`'; exit ;; acp) ;; *) exit 1 ;; esac
`+handshake)
	}

	// The pnpm entrypoints need Node even when Finder did not inherit the shell's NVM path.
	writeCommand(t, nodeBin, "node", handshake)
	for _, name := range []string{"claude-agent-acp", "codex-acp"} {
		writeCommand(t, pnpmBin, name, "exec /usr/bin/env node")
	}
	for _, status := range Discover(t.Context()) {
		if status.State != "ready" || status.ProtocolVersion != 1 || status.CLIPath == "" || status.ACPPath == "" {
			t.Errorf("Finder PATH failed to discover %s: %+v", status.ID, status)
		}
		if !strings.HasPrefix(status.CLIPath, home+string(filepath.Separator)) ||
			!strings.HasPrefix(status.ACPPath, home+string(filepath.Separator)) {
			t.Errorf("discovery used a host executable instead of a fixture: %+v", status)
		}
	}
}

func TestCodexDiscoveryStates(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture uses a POSIX shell")
	}
	p := provider{id: "codex", cli: "codex", adapter: "codex-acp"}
	dir := t.TempDir()
	search := searchPath{dirs: []string{dir, "/bin"}}
	if got := detect(t.Context(), search, p); got.State != "missingCLI" {
		t.Fatalf("expected a missing CLI, got %+v", got)
	}
	writeCommand(t, dir, p.cli, "exit 0")
	if got := detect(t.Context(), search, p); got.State != "missingAdapter" {
		t.Fatalf("expected a missing adapter, got %+v", got)
	}
	writeCommand(t, dir, p.adapter, "exit 1")
	if got := detect(t.Context(), search, p); got.State != "unverified" || got.CLIPath == "" || got.ACPPath == "" {
		t.Fatalf("expected a detected adapter with failed ACP initialization, got %+v", got)
	}
}
