# Repository guide for agents

AI-DLC Harness is a SwiftUI macOS app with a bundled Go CLI. Start with the [README](README.md) for build and run commands and [CONTRIBUTING](CONTRIBUTING.md) for toolchain setup and agent fixtures. [Architecture notes](docs/inventario-orquestracao-ai-dlc.md) explain the workflow and runtime decisions.

## Where to start

| Change | Entry points |
| --- | --- |
| macOS setup, project selection, or chat | [JourneyModel](apps/macos/AIDLC/JourneyModel.swift), [ProjectWorkspaceModel](apps/macos/AIDLC/ProjectWorkspaceModel.swift), and [ConversationViewModel](apps/macos/AIDLC/ConversationViewModel.swift). Read the [SwiftUI and MVVM skill](.agents/skills/swiftui-mvvm/SKILL.md) first. |
| CLI commands or agent connections | [CLI entry point](cmd/aidlc/main.go) and [agent adapters](internal/agents/). |
| Workflow state, approvals, or import | [Workflow](internal/workflow/), [harness](internal/harness/), and [project import](internal/projectimport/). Keep the recorded state in `aidlc-docs/aidlc-state.md`, preserve historical approvals, and require explicit authorization before implementation. |

## Verification

- For Go changes, run `go test -race ./...` and `go vet ./...` from the repository root.
- For workflow or import changes, also run `apps/macos/tests/verify-lifecycle.sh` or `apps/macos/tests/verify-import.sh` as appropriate. These use disposable projects and local fixtures.
- For macOS changes, build the `AIDLC` scheme and run the relevant [GUI regression](CONTRIBUTING.md#run-the-checks). Use the fixture modes for changes that can be verified without a provider account.
- Keep generated builds, local plans, provider credentials, and real project data out of commits. Use [CONTRIBUTING](CONTRIBUTING.md#prepare-a-change) for commit conventions and [CHANGELOG.md](CHANGELOG.md) for releases.

Use the [pull request skill](.agents/skills/aidlc-pull-request/SKILL.md) to prepare, open, or update GitHub PRs.

Use the [release skill](.agents/skills/aidlc-release/SKILL.md) to publish macOS release candidates and stable builds on GitHub.
