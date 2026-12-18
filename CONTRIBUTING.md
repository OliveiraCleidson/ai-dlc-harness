# Contributing to AI-DLC Harness

## Install the development tools

| Tool | When you need it |
| --- | --- |
| Xcode 16 or later with Swift 6 | Build and run the macOS app. Install the full Xcode app and open it once to finish setup. |
| Go 1.27 or later | Build the CLI or the desktop app. The module specifies the minimum version. [go.mod](go.mod) |
| Git | Clone the repository and run the import regressions. |
| Python 3 | Run the regression scripts and their simulated agents. The GUI test fixtures use the system Python at `/usr/bin/python3`. |
| Node.js 22 or later and npm | Install optional ACP adapters through the app or render diagram previews. |

See the [toolchain sources and installation references](docs/referencias-externas.md#development-toolchain). Verify the tools and download Go modules from the repository root.

```sh
xcode-select -p
xcodebuild -version
swiftc --version
go version
git --version
python3 --version
go mod download
```

If the active developer directory points to standalone Command Line Tools, select the installed Xcode in **Xcode → Settings → Locations → Command Line Tools**. To use a specific Xcode for the current shell, set `DEVELOPER_DIR` to its `Contents/Developer` directory. [Toolchain documentation](docs/referencias-externas.md#development-toolchain)

Xcode may start with a different `PATH` from your terminal. The [Go build phase](apps/macos/build-go-helper.sh) searches the inherited path plus `/opt/homebrew/bin`, `/usr/local/bin`, and `/usr/local/go/bin`. If it cannot find Go, check that the executable is visible from one of those paths or launch the build from a shell with the toolchain on its path.

Follow the [local run and build instructions](README.md#run-locally) to open the app.

## Configure optional integrations

### Agent connections

Install the CLI for the provider you want to exercise and sign in using that provider's CLI. Open **Settings → Connection and Voice Settings** (`Ajustes → Ajustes de conexão e voz`) to refresh discovery, verify the connection, and save a default agent. The [agent connection catalog](docs/referencias-externas.md#agent-connections) describes which transport each integration uses.

- For agents with native ACP support, use a CLI release that exposes that command. If the app shows a command to authenticate its isolated workflow configuration, run it and reconnect.
- When **Install ACP** (`Instalar ACP`) is available, the app uses npm and writes the adapter under `~/Library/Application Support/AI DLC/acp/`. You can check discovery directly with `go run ./cmd/aidlc agents discover`.
- To test a real ACP conversation from a Debug build, select a verified agent, open **Test ACP** (`Testar ACP`), and send a short prompt. The fixture tests below run without a provider account.

### Voice

In setup, open **Customize → Voice** (`Personalizar → Voz`) and enter a [voice provider API key](docs/referencias-externas.md#metadata-and-voice) with speech-to-text and text-to-speech access. The app stores the key in macOS Keychain. Use the conversation test to grant microphone access, record a short message, and confirm that you hear the reply after the agent finishes. Voice is optional for development and for text chat.

### Diagram previews

Follow the [renderer setup instructions](docs/referencias-externas.md#diagram-renderer-setup) to enable PNG previews of editable diagrams. The original scene stays available from **View Source** (`Ver fonte`).

## Run the checks

Run the selector from the repository root. By default, it includes staged, unstaged, and untracked paths. Use `--base` to compare committed work against the merge base of a branch, or `--staged` to preview the paths in the Git index.

```sh
python3 scripts/check.py --explain
python3 scripts/check.py --base origin/main --explain
python3 scripts/check.py --layer go --layer swift --layer cli --layer contracts --layer architecture
python3 scripts/check.py --layer gui
```

The selector reports the changed paths behind each suite. Use `--paths PATH ...` to preview specific changes. Documentation in `docs/` can skip regression tests. Embedded workflow assets under `internal/workflow/` affect the helper and its consumers. The Go selection includes reverse dependencies for source changes and the owning package for test-only changes. A path without a classification selects the full verification.

| Layer | Coverage |
| --- | --- |
| `selector` | Suite selection, dependencies, and Git path handling |
| `go` | Affected Go packages with the race detector and `go vet` |
| `swift` | Policies, the process modes and their projections, the Mermaid viewer, transcript and Markdown, file links, temporary SQLite, and conversation effects with a fake transport |
| `cli` | Lifecycle and import through the actual Go helper with simulated agents. Both can share one helper build. |
| `contracts` | Production Go and Swift exchanging synthetic payloads for chat, projects, discovery, files, and media |
| `architecture` | Go dependency direction, policy purity, Swift component isolation, and advisory cohesion |
| `build` | Compile the macOS app with its bundled helper |
| `gui` | Selected Accessibility scenarios through the app, sharing one build and harness per invocation |

The [PR workflow](.github/workflows/checks.yml) reports all selected layers and runs the headless checks on macOS when needed. Run the GUI layer locally in a logged-in, unlocked macOS session with Accessibility enabled for the terminal under **System Settings → Privacy & Security → Accessibility**. Run GUI scenarios sequentially because they share the desktop.

Individual layers and scenarios can also run directly.

```sh
apps/macos/tests/verify-headless.sh policies
apps/macos/tests/verify-headless.sh storage conversation
apps/macos/tests/verify-headless.sh process diagrams
apps/macos/tests/verify-onboarding.sh --build-only
apps/macos/tests/verify-onboarding.sh --workspace-shell --workspace-restore
```

| Option | Coverage |
| --- | --- |
| `--onboarding` | Agent selection, text chat, keyboard shortcuts, and entry into the first project |
| `--import-project` | Folder selection, import preview, editable branch, and reopening the imported project |
| `--workspace-shell` | Project creation, workspace panels, tabs, artifacts, and design review |
| `--workspace-restore` | Per-project chat focus and draft restoration, provider reconnection, closed tabs, and explicit recovery |
| `--agent-context` | Agent preference and context across workspace tabs |
| `--workflow-fixture` | AI-DLC lifecycle using a simulated agent |
| `--codex-fixture` | Codex streaming, image preview, and session resume with a simulated App Server |
| `--process-journey` | Construction of three imported units across the modes: board, matrix, dependencies, code plan, a cancelled turn, an adjustment, an approval, closure, and reopening in the dark theme |

The suite also offers `--workflow-real` and `--codex-real`. See the [agent connection catalog](docs/referencias-externas.md#agent-connections) for their authenticated providers. Use these modes to verify a live integration separately from the fixture checks.

Use `python3 scripts/check.py --all` for the full fixture regression. For a future pre-commit hook, use the Git index for file-based checks and `--staged --explain` to preview suite selection. For pre-push, pass the target branch with `--base` and select the headless layers. The selector runs tests against the working tree, so validate from a clean checkout when the pushed commit differs from local edits.

## Project format and upgrades

The app build and the project's on-disk format have independent versions. The helper reports its build and supported write format through `aidlc version`. A new project writes `.aidlc-interface/project.json`. The existing `resources.json` tracks the installed rules and skills by digest.

Use `aidlc project inspect-upgrade <path>` to inspect a project without writing to it. The macOS app shows the same preview. A known upgrade is applied through `project apply-upgrade` using the confirmed fingerprint and operation ID. Keep released migrations in order and add a new entry to the [catalog](internal/projectupgrade/policy.go) whenever a format change requires one. Update the changelog and test a historical fixture for each added migration.

Upgrades store receipts in the local workflow database. A receipt points to the backup outside the checkout, which contains a SQLite snapshot when a database existed and copies of files that the upgrade replaces. The backup plan identifies newly created files by an empty `before` digest. To test restoration, start from a copy, restore the backed-up files and database together, and remove only the files introduced by the recorded upgrade after checking their digests. Verify the restored copy with the matching build. If the project has changed since the upgrade, protect those edits in a separate copy before restoring.

When the Harness detects an edited bundled skill, the preview can preserve a copy under `.aidlc-interface/custom-skills` before restoring the official resource. The copy remains available for reference. The optional `update-project` skill reviews an isolated copy and returns a diagnosis. The approved preview controls all writes.

## Verify architectural fitness

Use the affected checks for pull requests and a direct case when investigating a failure. Each run writes synthetic results, durations, and reproduction commands under `.build/fitness/`.

```sh
python3 scripts/check.py --base origin/main --layer contracts --layer architecture
python3 scripts/verify_contracts.py --case chat.codex-question.v1
python3 scripts/verify_architecture.py --suite cohesion --base origin/main
```

Use [routes.json](contracts/aidlc-cli/routes.json) and [manifest.json](contracts/aidlc-cli/manifest.json) when adding or changing a helper route. Register its actual consumer and a case that observes whether it accepts the response and produces the intended effect. Keep prior wire samples under [history](contracts/aidlc-cli/history/). For an existing protocol, `--base` reads these samples from the trusted merge base. The first rollout may read the candidate copy when the declared source revision is the merge base.

The architecture suite also reports [known structural exceptions](contracts/architecture/swift-exceptions.json). Keep each exception tied to a source, symbol, reason and removal condition. Direct state accesses across responsibilities are advisory. The report compares the configured groups for both ViewModels against the base.

## Inspect chat presentation

Use [Presentation Lab](apps/macos/PresentationLab/README.md) to reproduce a synthetic chat scenario, capture its layout, or replay an interrupted turn. Run `scripts/aidlc-ui list` to see the scenario IDs.

## Package for macOS

From the repository root, run `apps/macos/package-release.sh` to make an ad hoc-signed DMG for local testing. The DMG and its SHA-256 checksum appear under `.build/distribution/`. The DMG name ends in `-local-test.dmg`.

For direct distribution, install a **Developer ID Application** certificate and its private key in the macOS Keychain. Store your Apple notary credentials in a Keychain profile and pass its name to the packaging script. The following commands use an app-specific password entered at the secure prompt. [Signing and notarization resources](docs/referencias-externas.md#development-toolchain)

```sh
xcrun notarytool store-credentials ai-dlc-harness --apple-id '<apple-id>' --team-id '<team-id>'

MACOS_DEVELOPER_ID='Developer ID Application: <certificate name> (<team-id>)' \
MACOS_NOTARY_PROFILE=ai-dlc-harness \
apps/macos/package-release.sh --distribute
```

The script signs the bundled helper and app with Hardened Runtime, submits the DMG to Apple, and validates the attached notarization ticket before writing the package and checksum. On a target Mac running macOS 13 or later, open the DMG and drag **AI-DLC Harness** into **Applications**. Launch it from Applications and connect a supported agent CLI.

## Publish on GitHub

The [release workflow](.github/workflows/release.yml) builds a universal DMG and publishes it with its SHA-256 checksum when you push a tag such as `v0.3.0-rc.1` or `v0.3.0`. The numeric version must match `MARKETING_VERSION` in the Xcode project. Candidate tags publish as GitHub pre-releases. Follow the [release skill](.agents/skills/aidlc-release/SKILL.md) to update the changelog, verify the remote tag, and check publication when the task depends on it. The workflow runs in the background after the push.

The default build uses an ad hoc signature and has `-adhoc` in the filename. Gatekeeper may block the downloaded app without an Apple notarization ticket.

Configure the following GitHub Actions settings for automated Developer ID signing and notarization.

| Type | Name | Value |
| --- | --- | --- |
| Variable | `MACOS_DEVELOPER_ID` | Full Developer ID Application certificate identity |
| Variable | `MACOS_NOTARY_TEAM_ID` | Apple Developer team ID |
| Secret | `MACOS_CERTIFICATE_BASE64` | Base64-encoded PKCS#12 file containing the Developer ID Application certificate and its private key |
| Secret | `MACOS_CERTIFICATE_PASSWORD` | Password for the PKCS#12 file |
| Secret | `MACOS_NOTARY_APPLE_ID` | Apple ID used for notarization |
| Secret | `MACOS_NOTARY_APP_PASSWORD` | App-specific password for that Apple ID |
| Variable | `MACOS_SIGNING_ENABLED` | Set to `true` after configuring the other values |

The signed workflow stores signing material in a temporary runner keychain and publishes only after Developer ID signing, notarization, and ticket validation succeed. [Signing and notarization resources](docs/referencias-externas.md#development-toolchain)

## Prepare a change

- For SwiftUI changes, follow the repository's [SwiftUI and MVVM guide](.agents/skills/swiftui-mvvm/SKILL.md). Views render state and send user actions. Workspace, conversation, and setup models own the corresponding state transitions.
- Keep behavior shared by the desktop app and CLI in Go. Run the relevant regressions when changing the CLI contract, project state, or agent connection.
- Keep commits focused and write Conventional Commit subjects in English. Explain the change and its reason in the body. In a pull request, list the checks you ran and the integrations you tested with fixtures or real agents.
