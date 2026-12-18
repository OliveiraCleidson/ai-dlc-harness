# ADR 0009 — Mode-based process surface

**Status** Accepted

## Context

The main project tab used to be a chat with the decision card squeezed into the composer. Questions, approvals, and the Construction boundary competed for the same few lines, and the person could not see where the project stood without reading the conversation. Seven of the twelve AI-DLC v1 stages that require approval had no stop at all, so Construction ran almost without a human decision on screen.

The redesign had to keep the guarantees from earlier decisions. The Harness owns revision-bound decisions and the Construction authorization [ADR 0003](0003-durable-journey-with-harness-authority.md). Questions stay in Markdown with native review [ADR 0005](0005-markdown-questions-with-native-review-cards.md). Policies stay pure, with effects at the boundary [ADR 0008](0008-feature-oriented-functional-core-and-imperative-shell.md).

## Decision

Replace the chat-centered tab with a fixed frame and a center that changes with the work at hand. The frame has the stage rail, the center, a decision bar, and a side panel with the agent and the artifacts.

| Mode | When | Main view | One click away | Agent |
| --- | --- | --- | --- | --- |
| Situar-se | Resuming without a pending decision, end of Inception, recovery, closure | Stage map | Timeline | Side panel, consultation |
| Conversar | Preparation, agent working in Inception | Conversation | Documents in progress | Center |
| Responder | Any question batch | Current question | Question list, document | Side panel, consultation |
| Revisar | Any approval | Best lens for the stage | Document, always | Side panel, consultation |
| Acompanhar | Construction in progress | Board by unit | Matrix, dependencies, code plan | Side panel, execution session |

- **Every human stop comes from the Harness.** Go now emits a stop for each v1 approval, including Reverse Engineering, User Stories, the Construction design stages, Code Generation, and Build and Test. Each stop also offers a way out, and the Construction authorization is preserved across stops. Swift treats an unknown stop as unknown and never falls back to another stage's approval text.
- **A pure policy chooses the mode.** `ProcessModePolicy` maps a supplied situation to a mode, a reason, and the available actions. A table of cases covers it in the `process` suite. Views emit actions; the workspace model executes them through the same lifecycle and decision calls as before.
- **Canonical AI-DLC documents are the source.** The rail reads `stages` from `project status`. Everything else comes from the read-only `project overview` route, which reads the documents and the receipts and writes nothing. A document the app cannot interpret is shown as it is, with the reason, and the lenses that depend on it are disabled instead of guessed.
- **The board is read-only.** The Harness owns the state, so dragging a card would suggest a change that does not exist.
- **Comments anchor to blocks.** Review comments attach to headings, paragraphs, list items, and table rows, then go out in a single adjustment request. Drafts use the existing local SQLite table with compare-and-swap, so two windows add up instead of overwriting each other. The adjustment of a code plan stays with the Codex reviewer or the file, never the agent that may write code.
- **Mermaid renders offline.** Mermaid `11.17.2` is bundled, pinned by digest, and runs in an isolated WebView without network access.

## Alternatives considered

- **Keep the chat and enlarge the card.** This is cheaper, but the composer still competes with the decision, and Construction would still lack stops.
- **A separate tab for questions.** This gives questions more room, but it adds another place to look for the pending decision. Responder takes the whole center instead.
- **Read the board live from `project status`.** `project status` reports divergence while a Construction turn changes the state file. A separate read route shows provisional data during the turn and rereads the official progress at the end.
- **Free-text selection for comments.** It is more flexible, but it is harder to reach with the keyboard and VoiceOver, and it survives a new revision less reliably than block anchors.

## Consequences and evidence

- The old card, the boundary panels, and the header phase steps were removed. A version from before the change opens a project with the new receipts. An unknown stop disappears, the conversation becomes free again, and no approval is lost.
- The `process` suite covers the mode policy, the overview projections, the lenses, the dependency layers, the board, and the comments. The `diagrams` suite covers the Mermaid viewer. The `--process-journey` GUI scenario follows three units through a cancelled turn, an adjustment, an approval, closure, and reopening. [Process regression](../../apps/macos/tests/ProcessRegression.swift) · [GUI scenarios](../../CONTRIBUTING.md#run-the-checks)
- The FA05 exceptions of `WorkflowDecision.swift` remain. The decision model still sends through the conversation, and removing that dependency is a separate change. [Architecture exceptions](../../contracts/architecture/swift-exceptions.json)
