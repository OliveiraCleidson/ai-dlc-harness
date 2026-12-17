# ADR 0002 — Local agents behind protocol adapters

**Status** Accepted

## Context

The setup wizard needs to connect the coding tools teammates already use. An executable on disk only proves that a command can be located. A usable integration also depends on the local CLI version, adapter installation, authentication, a successful protocol handshake, and support for the operations the current conversation needs.

The chat initially needed streaming and tool activity. Later requests added images, native questions, model and effort controls, session recovery, and work in the selected project. Providers expose different subsets of those capabilities. Forcing them into a single assumed feature set would create misleading controls and unsafe recovery behavior.

## Decision

Run local providers behind Go adapters. Use ACP where the provider or a local adapter exposes it. Prefer Codex App Server for new Codex sessions when its handshake succeeds. Keep its ACP path available where appropriate, including when a previously created session requires its original transport. Swift consumes normalized helper events and commands. [Discovery](../../internal/agents/discovery.go) · [Transport selection](../../internal/agents/chat.go) · [Codex adapter](../../internal/agents/codex_chat.go)

| Integration | Local boundary |
| --- | --- |
| Claude Code | An installed ACP adapter mediates the local CLI integration |
| Kiro CLI and Antigravity | Discovery probes the ACP entry point exposed by the CLI |
| Codex | Discovery probes App Server and can verify an installed ACP adapter when needed |

Probe supported transports before treating a provider as ready. Surface unavailable, unverified, missing-adapter, and update-required states when discovery can distinguish them. Offer a supported installation path when the user asks for it. Use the provider's local authentication flow. Discovery readiness establishes that the transport initialized. A successful authenticated turn, image support, and session resumption require their own evidence. [Setup and provider notes](../../docs/referencias-externas.md#agent-connections)

The selected project agent controls the main AI-DLC conversation. Auxiliary tabs choose from discovered providers and inherit the workspace role defined in [ADR 0004](0004-shared-checkout-and-role-based-writes.md). An agent can advertise capabilities for the current connection. The UI binds model choices, effort, context usage, attachments, and interaction controls to that connection and clears stale options on a switch. ACP and App Server retain their protocol-specific session identifiers. [Conversation binding](../../apps/macos/AIDLC/Conversations/ConversationIdentity.swift)

## Alternatives considered

- **One provider.** This would simplify setup and the initial capability model. It would require users to abandon supported local tools they already use and would bind the workflow to a single provider's session behavior.
- **Use ACP for every provider.** A single transport would simplify part of the runtime. Using the local App Server path where available gives the app access to richer Codex features and keeps continuity tied to the transport that created each session.
- **Call model APIs directly for the AI-DLC agent.** A shared API client could supply completion streaming. The app would then need to recreate the local provider's tool execution, workspace access, authenticated session, and session history. API options remain useful for distinct optional capabilities such as conversation metadata.

## Consequences

- The adapter boundary requires contract and fixture tests for every capability the UI exposes. Live interoperability needs its own verification by agent and transport. Native questions and forms have opt-in paths with separate live acceptance criteria. [Interaction coverage](../../apps/macos/PresentationLab/README.md)
- Setup can surface legitimate provider prerequisites, including an adapter or a login. The app keeps those details in setup and diagnostics so a normal conversation can focus on the task.
- Provider-specific limits and session identifiers remain relevant during recovery. A rejected resumption needs the recovery path described in [ADR 0006](0006-local-history-and-safe-session-recovery.md).

## Evidence

Discovery, CLI startup, and conversation fixtures cover the local transport boundary. The helper contract suite exercises ACP forms and Codex App Server with synthetic providers. Earlier workspace validation also exercised authenticated local agents against disposable projects. That validation covered checkout reads and staged planning artifact publication. [Agent tests](../../internal/agents/) · [Contract catalog](../../contracts/aidlc-cli/manifest.json)
