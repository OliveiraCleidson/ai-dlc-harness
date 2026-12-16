# Repository guide for agents

AI-DLC Harness is a SwiftUI macOS app with a bundled Go CLI. Start with the [README](README.md) for build and run commands and [CONTRIBUTING](CONTRIBUTING.md) for toolchain setup and agent fixtures. [Architecture notes](docs/inventario-orquestracao-ai-dlc.md) explain the workflow and runtime decisions. Record credits and links to external design references in the [external references catalog](docs/referencias-externas.md).

## Where to start

| Change | Entry points |
| --- | --- |
| macOS startup and setup | [App](apps/macos/AIDLC/App/) composes the app and launches the helper. [Onboarding](apps/macos/AIDLC/Onboarding/) owns setup and agent discovery. Read the [SwiftUI and MVVM skill](.agents/skills/swiftui-mvvm/SKILL.md) for macOS changes. |
| Conversations and reconnection | [Conversations](apps/macos/AIDLC/Conversations/) contains the chat, recovery reducer, transport, and SQLite history. The ViewModel runs the effects returned by the recovery reducer. Go transports live in [agent adapters](internal/agents/). |
| AI-DLC workflow and approvals | [Workflow UI](apps/macos/AIDLC/Workflow/) presents decisions. [Methodology state](internal/workflow/) reads `aidlc-docs/aidlc-state.md`. [Harness policies](internal/harness/) decide turn admission and lifecycle changes from snapshots. The adapter holds the project lease and persists receipts. Preserve historical approvals and require explicit authorization before Construction. |
| Project creation, import, and navigation | [Projects](apps/macos/AIDLC/Projects/) handles the forms. [Import policies](internal/projectimport/) validate the inspected snapshot, and [Workspace](apps/macos/AIDLC/Workspace/) owns the active project, tabs, and navigation. |
| Artifacts and links | [Artifacts](apps/macos/AIDLC/Artifacts/) contains the file tree, readers, and link policy. The filesystem adapter supplies canonical paths and file existence to that flow. |
| CLI commands | [CLI entry point](cmd/aidlc/main.go) connects the project and agent commands to their Go packages. |

## Verification

- For Go changes, run `go test -race ./...` and `go vet ./...` from the repository root.
- For workflow or import changes, also run `apps/macos/tests/verify-lifecycle.sh` or `apps/macos/tests/verify-import.sh` as appropriate. These use disposable projects and local fixtures.
- For macOS changes, build the `AIDLC` scheme and run the relevant [GUI regression](CONTRIBUTING.md#run-the-checks). Use the fixture modes for changes that can be verified without a provider account.
- `apps/macos/tests/verify-onboarding.sh` builds and runs [the recovery and artifact policy regression](apps/macos/tests/ArchitectureCoreRegression.swift) on its own before opening the app. Keep time, subprocesses, SQLite, and filesystem reads at the boundary of these policies.
- Keep generated builds, local plans, provider credentials, and real project data out of commits. Use [CONTRIBUTING](CONTRIBUTING.md#prepare-a-change) for commit conventions and [CHANGELOG.md](CHANGELOG.md) for releases.

Use the [pull request skill](.agents/skills/aidlc-pull-request/SKILL.md) to prepare, open, or update GitHub PRs.

Use the [release skill](.agents/skills/aidlc-release/SKILL.md) to update `CHANGELOG.md` and publish macOS release candidates and stable builds on GitHub.
