# Repository guide for agents

AI-DLC Harness is a SwiftUI macOS app with a bundled Go CLI. Start with the [README](README.md) for build and run commands and [CONTRIBUTING](CONTRIBUTING.md) for toolchain setup and agent fixtures. [Architecture notes](docs/inventario-orquestracao-ai-dlc.md) explain the workflow and runtime decisions. Record credits and links to external design references in the [external references catalog](docs/referencias-externas.md).

## Where to start

| Change | Entry points |
| --- | --- |
| macOS startup and setup | [App](apps/macos/AIDLC/App/) composes the app and launches the helper. [Onboarding](apps/macos/AIDLC/Onboarding/) owns setup and agent discovery. Read the [SwiftUI and MVVM skill](.agents/skills/swiftui-mvvm/SKILL.md) for macOS changes. |
| Conversations and reconnection | [Conversations](apps/macos/AIDLC/Conversations/) contains the chat, recovery reducer, transport, and SQLite history. The ViewModel runs the effects returned by the recovery reducer. Go transports live in [agent adapters](internal/agents/). |
| Chat presentation and regression tests | Use the [Presentation Lab skill](.agents/skills/presentation-lab/SKILL.md) to reproduce scenarios, verify interaction payloads and recovery, or review visual differences in the [Lab](apps/macos/PresentationLab/). |
| AI-DLC workflow and approvals | [Workflow UI](apps/macos/AIDLC/Workflow/) presents decisions. [Methodology state](internal/workflow/) reads `aidlc-docs/aidlc-state.md`. [Harness policies](internal/harness/) decide turn admission and lifecycle changes from snapshots. The adapter holds the project lease and persists receipts. Preserve historical approvals and require explicit authorization before Construction. |
| Project creation, import, and navigation | [Projects](apps/macos/AIDLC/Projects/) handles the forms. [Import policies](internal/projectimport/) validate the inspected snapshot, and [Workspace](apps/macos/AIDLC/Workspace/) owns the active project, tabs, and navigation. |
| Artifacts and links | [Artifacts](apps/macos/AIDLC/Artifacts/) contains the file tree, readers, and link policy. The filesystem adapter supplies canonical paths and file existence to that flow. |
| CLI commands | [CLI entry point](cmd/aidlc/main.go) connects the project and agent commands to their Go packages. |

## Verification

- Run `python3 scripts/check.py --explain` to see affected suites, then run the selector or the relevant [test layers](CONTRIBUTING.md#run-the-checks). Use `--base` when checking committed changes against a target branch.
- Run Swift policy, persistence, and conversation tests with `apps/macos/tests/verify-headless.sh`. For macOS UI changes, run the selected Accessibility scenarios with `apps/macos/tests/verify-onboarding.sh` in an unlocked macOS session. Use deterministic fixtures when a provider account is unnecessary.
- For Go ↔ Swift changes, maintain the [route inventory](contracts/aidlc-cli/routes.json) and run the affected `contracts` and `architecture` layers. See the [fitness commands](CONTRIBUTING.md#verify-architectural-fitness).
- Keep time, subprocesses, SQLite, and filesystem reads at the boundary of policy tests. Use the CLI lifecycle and import fixtures to verify those paths across the Go helper boundary.
- Keep generated builds, local plans, provider credentials, and real project data out of commits. Use [CONTRIBUTING](CONTRIBUTING.md#prepare-a-change) for commit conventions and [CHANGELOG.md](CHANGELOG.md) for releases.

Use the [pull request skill](.agents/skills/aidlc-pull-request/SKILL.md) to prepare, open, or update GitHub PRs.

Use the [release skill](.agents/skills/aidlc-release/SKILL.md) to update `CHANGELOG.md` and publish macOS release candidates and stable builds on GitHub.
