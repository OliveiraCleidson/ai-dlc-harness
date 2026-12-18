# Repository guide for agents

AI-DLC Harness guides a project from preparation through AI-DLC reviews, with an option to finish after delivering the planning artifacts. It is a SwiftUI macOS app with a bundled Go CLI. Use the [README](README.md#run-locally) to build and run it, [CONTRIBUTING](CONTRIBUTING.md) for setup and checks, and the [architecture notes](docs/inventario-orquestracao-ai-dlc.md) for design context. Record external design references in the [external references catalog](docs/referencias-externas.md).

## Where to start

| Change | Entry points |
| --- | --- |
| macOS startup and setup | [App](apps/macos/AIDLC/App/) composes the app and launches the helper. [Onboarding](apps/macos/AIDLC/Onboarding/) owns setup and agent discovery. Read the [SwiftUI and MVVM skill](.agents/skills/swiftui-mvvm/SKILL.md) for macOS changes. |
| AI-DLC journey and approvals | The [Harness](internal/harness/) owns revision-bound decisions, turn admission, staged publication, and recovery. [Workflow UI](apps/macos/AIDLC/Workflow/) presents decisions and [methodology state](internal/workflow/) reads `aidlc-docs/aidlc-state.md`. |
| AI-DLC process surface | [Process](apps/macos/AIDLC/Process/) holds the mode policy, the overview projections, and the five modes. Workspace stages such as [ProjectReviewStage](apps/macos/AIDLC/Workspace/ProjectReviewStage.swift) connect them to the Harness. The [overview route](internal/harness/overview.go) reads canonical documents without writing. See [ADR 0009](docs/adr/0009-mode-based-process-surface.md). |
| AI-DLC question cards | The [Go question parser](internal/workflow/questions.go) reads context, question text, and option IDs. [WorkflowDecision](apps/macos/AIDLC/Workflow/WorkflowDecision.swift) renders Markdown and saves drafts to local SQLite. Explicit submission writes the `[Answer]` fields before notifying the agent. |
| Conversations and reconnection | [Conversations](apps/macos/AIDLC/Conversations/) owns the transcript, drafts, transport, and recovery reducer. The ViewModel executes the reducer's effects. [Agent adapters](internal/agents/) handle the provider protocols. |
| Conversation diagnostics | [ConversationViewModel](apps/macos/AIDLC/Conversations/ConversationViewModel.swift) correlates app and helper events by connection attempt and turn. The [conversation menu](apps/macos/AIDLC/Onboarding/ACPDebugView.swift) offers **Copiar diagnóstico**. Use the macOS Console category `conversation` for local logs. |
| Project creation, import, and navigation | [Projects](apps/macos/AIDLC/Projects/) handles creation and import forms, [project import](internal/projectimport/) validates existing folders, and [Workspace](apps/macos/AIDLC/Workspace/) owns the active project and tabs. |
| Project format and upgrades | The [migration catalog](internal/projectupgrade/policy.go) owns format transitions. `.aidlc-interface/project.json` tracks the workspace format and `.aidlc-interface/resources.json` tracks installed resources. See the [upgrade workflow](CONTRIBUTING.md#project-format-and-upgrades). |
| Artifacts and links | [Artifacts](apps/macos/AIDLC/Artifacts/) contains the file tree, readers, and link policy. The filesystem adapter supplies canonical paths and file existence to that flow. |
| Chat presentation and regression tests | Use the [Presentation Lab skill](.agents/skills/presentation-lab/SKILL.md) to reproduce scenarios, verify interaction payloads and recovery, or review visual differences in the [Lab](apps/macos/PresentationLab/). |
| CLI commands | [CLI entry point](cmd/aidlc/main.go) connects the project and agent commands to their Go packages. |

## Invariants

- Keep workflow decisions in the Go Harness. Preserve historical approvals and require explicit human authorization before Construction. Project imports and upgrades inspect first and apply the confirmed plan.
- Keep policy decisions deterministic. Run clocks, subprocesses, SQLite, and filesystem effects at the boundary. Preserve project and conversation identity when resuming, and require a user action to resend after an uncertain delivery.
- Record bounded diagnostic metadata such as event codes, timings, and process status. Exclude prompts, responses, credentials, file contents, and raw stderr from logs and copied reports.

## Verification

- Run `python3 scripts/check.py --explain` to see the affected suites. Use `--paths` for a specific change or `--base` for a branch comparison. Run the applicable [test layers](CONTRIBUTING.md#run-the-checks).
- Run Swift tests by suite with `apps/macos/tests/verify-headless.sh`. For macOS UI changes, run the relevant Accessibility scenarios with `apps/macos/tests/verify-onboarding.sh` in an unlocked session. Start with `--workflow-fixture` for journey and question cards, `--process-journey` for the Construction modes, `--workspace-restore` for session recovery, and `--project-upgrade` for older project formats.
- For Go ↔ Swift changes, check the [route inventory](contracts/aidlc-cli/routes.json) and run the affected `contracts` and `architecture` layers. Use deterministic fixtures to exercise the actual helper boundary. [Fitness commands](CONTRIBUTING.md#verify-architectural-fitness)
- Keep generated builds, local plans, provider credentials, and real project data out of commits. Follow the [commit conventions](CONTRIBUTING.md#prepare-a-change).

Use the [pull request skill](.agents/skills/aidlc-pull-request/SKILL.md) for GitHub PRs and the [release skill](.agents/skills/aidlc-release/SKILL.md) for [changelog](CHANGELOG.md) updates and macOS releases.
