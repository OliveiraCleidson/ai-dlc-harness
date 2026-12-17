# ADR 0008 — Feature-oriented architecture with a functional core

**Status** Accepted

## Context

As onboarding, the workspace, chat recovery, imports, and workflow approvals grew, broad UI and helper entry points began to combine unrelated decisions with process launch, persistence, and filesystem effects. The user saw a concrete symptom when the interface sometimes described the wrong agent. A reliable architecture needs a clear owner for project selection, conversation identity, and the active workflow decision. It also needs a way to test the logic without opening a window, connecting an account, or waiting for a real retry.

The refactor goals were feature-oriented directories, Flux-style intent flow, and MVVM at SwiftUI boundaries. The operational requirement was to preserve behavior during the refactor, especially human approvals and safe recovery.

## Decision

Organize the code around product capabilities. Use a functional core for policies where their decisions can be expressed over supplied values, with an imperative shell for effects. In SwiftUI, views render a projection and emit intentions. Views can hold ephemeral presentation state such as focus or disclosure. ViewModels own the relevant feature state, execute effects, and verify that asynchronous results still belong to the current context. [SwiftUI and MVVM guidance](../../.agents/skills/swiftui-mvvm/SKILL.md) · [Architecture guidance](../../.agents/skills/swiftui-mvvm/references/arquitetura-e-apresentacao.md)

| Boundary | Policy or projection | Effects |
| --- | --- | --- |
| Conversation | The connection and recovery reducers evaluate attempts, resumption access, and retry budgets | The ViewModel schedules retries. The transport starts processes and passes frames. The store reads and writes SQLite. |
| Project and workspace | Selection and tabs determine the active project and surface | Workspace models coordinate folder selection, discovery, navigation, and the matching conversation |
| AI-DLC | Go evaluates a snapshot of phase, revision, authority, evidence, and intent | Adapters acquire leases, write receipts, and publish artifacts or handoff documents |
| Import and upgrade | Policy classifies evidence and selects the admissible change | The entry points inspect the filesystem and Git, reserve operations, and apply confirmed changes |
| Artifact navigation | Link policy resolves references within the current project context | Filesystem adapters supply path resolution and existence checks. The UI opens the resulting tab. |

Keep app composition under `App/` and the user-facing features under `Onboarding/`, `Projects/`, `Conversations/`, `Workflow/`, `Artifacts/`, and `Workspace/`. In Go, keep CLI composition in `cmd/aidlc/`. Group agent integration, project operations, and workflow rules in their respective `internal/` packages. Put policy near the behavior it governs. An extraction earns its place when it exposes a decision that can be verified independently or shared by real callers. [Repository guide](../../AGENTS.md)

The app should derive its agent display from the selected conversation and its confirmed provider state. Recovery and provider capabilities belong to the active connection. Decision gates come from the Harness snapshot. Thread those values through the owning feature models so a label or a stale callback cannot silently choose an agent or advance a stage.

## Alternatives considered

- **Keep global state and large controllers.** It can be quicker to add a feature. As multiple conversations and project states overlap, implicit ownership makes event ordering and test setup harder to reason about.
- **Use one global reducer for all features.** A single store can make it easy to inspect a small app. Independent chat, workspace, workflow, and setup lifecycles benefit from owning their own state and publishing explicit transitions at feature boundaries.
- **Organize only by technical layer.** Broad view, controller, and service folders are familiar. A feature-oriented layout makes the entry point and its checks discoverable by the name of the user task.

## Consequences and evidence

- Policy tests use injected time, synthetic snapshots, and explicit events. Integration tests exercise the real storage, provider boundary, and UI effects where applicable.
- Additions to the helper contract need compatibility checks across Go and Swift. Use the affected-path selector and architectural fitness checks to catch dependency and isolation regressions. Cohesion checks provide advisory evidence about existing coupling. [Fitness checks](../../CONTRIBUTING.md#verify-architectural-fitness)
- The pattern defines direction of travel. Existing ViewModels still coordinate several features, and gradual extraction should preserve tested behavior. Refactor `75e191f` established the feature layout and the first pure boundaries. Commit `1ddaa96` added selected architectural checks to CI. [Recovery reducer](../../apps/macos/AIDLC/Conversations/ConversationRecovery.swift) · [Lifecycle policy](../../internal/harness/lifecycle_policy.go) · [Check selector](../../scripts/check.py)
