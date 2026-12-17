# ADR 0003 — Durable AI-DLC journey with Harness authority

**Status** Accepted

## Context

People often build the project vision and technical environment gradually in conversation. Preparation needed to be part of the same journey that eventually asks requirements questions and presents reviews. The first implementations could leave the stage implicit in agent text or depend on the presence of a Markdown file. After a restart, an agent change, or an interrupted write, the app needed a reliable answer to the question of which action was next.

The product is a guided AI-DLC workflow. A planning handoff is a valid outcome and the person must explicitly authorize implementation. Approvals must survive a provider switch, a retry, and an upgrade without turning a casual chat message into authorization.

## Decision

The Go Harness owns admission, state transitions, and recovery for a managed journey. The agent contributes analysis, proposes next steps, and produces artifacts in its permitted workspace. Swift presents the current snapshot and sends typed user intents. Human decisions that authorize a transition bind to the evidence and revision shown at review. [Journey policy](../../internal/harness/journey_policy.go) · [Turn admission](../../internal/harness/turn_policy.go)

| Stage or action | Evidence that controls the next transition |
| --- | --- |
| Preparation | The person reviews the current `vision.md` and `tech-env.md` revision. The artifacts can be refined across several turns. |
| First Inception questions | The approved preparation checkpoint permits preparation of the questions. A valid staged question document opens the response cards. |
| Review and approval | The intentional action matches the active gate and document or package revision. A changed artifact requires a fresh review. |
| Handoff | An explicit exit produces `aidlc-docs/handoff.md` and closes execution at a recorded point. |
| Construction | An explicit human decision authorizes the approved package. Where the current unit requires plan review, approval of the current plan revision controls its execution. |

Present the managed journey in one project conversation, including when a stage change opens a different provider session. Store checkpoints, intents, and receipts in the project's `.aidlc-interface/workflow.sqlite3`. Keep Markdown as readable evidence and preserve the methodology's state document. Use the persisted checkpoint to project operational progress while an artifact is pending. The app can therefore know it is preparing questions before `aidlc-docs/aidlc-state.md` has been published. Unmanaged legacy projects can still derive progress from their methodology documents until adoption establishes a managed checkpoint. [State projection](../../internal/workflow/state.go) · [Journey persistence](../../internal/harness/journey.go) · [Compatibility](0007-inspect-and-confirm-imports-and-migrations.md)

Apply decisions under the project lease. Reusing the same intent ID with the same request returns the recorded result where the operation supports replay. Stale revisions and conflicting evidence require review. For publication, journal the intended changes and validate their expected contents during recovery. Preserve a concurrent edit and surface the discrepancy. [Publication and recovery](../../internal/harness/snapshot.go) · [Lifecycle decisions](../../internal/harness/lifecycle.go)

## Alternatives considered

- **Let the agent infer and advance every stage.** This makes a conversation flexible. It also makes authorization and restart behavior depend on prose and provider memory.
- **Derive each transition from Markdown alone.** Documents are portable and readable. A partially written artifact or a repeated request needs a durable record to show which approval actually took effect.
- **Require a new conversation for each phase.** This matches the lifetime of a provider session. It would split the chronology of preparation and review that the person needs to consult as a single project history.

## Consequences

- The workflow can recover after the UI or provider stops. The app must surface revision conflicts and pending steps, including the gap before the first state document exists.
- Conversational suggestions can help the person decide. Only the appropriate revision-bound action changes the formal workflow.
- A new transition needs a policy case and a durable receipt or explicit recovery contract. Update fixture journeys and preserve previous approvals when evolving the format.

## Evidence

The managed model was introduced in `ce207cd` and surfaced in one conversation in `5529db0`. Go coverage includes duplicate requests, partial publication, conflicting edits, historical approvals, handoff, and the Construction boundary. Fixture journeys exercise incremental preparation, relaunch, a drop after saving answers, and continuation into a later question round. [Journey regressions](../../internal/harness/journey_test.go) · [Lifecycle regressions](../../internal/harness/lifecycle_test.go) · [Graphical fixture entry point](../../apps/macos/tests/verify-onboarding.sh)
