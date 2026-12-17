# ADR 0006 — Local history and safe session recovery

**Status** Accepted

## Context

Reopening a project should bring the person back to the conversation they were actually using. The most recently modified chat may be an auxiliary conversation, so timestamp order alone can reopen the wrong one. Provider processes may close while idle, during a reply, or after accepting a request. A disconnected transport often cannot establish which commands ran.

This matters when messages can generate files, request permissions, or carry workflow decisions. Blindly replaying a still-unconfirmed message could duplicate writes or advance an action the user intended to reconsider.

## Decision

Persist the transcript, per-project conversation focus, draft, and queue in the macOS app's local SQLite store. Restore the last focused conversation when it still belongs to the selected project, with a history fallback when the focus entry is absent. Use the local conversation ID for visible history. Track the remote session ID and transport separately, and scope stream events to the current connection attempt. [History store](../../apps/macos/AIDLC/Conversations/ChatHistoryStore.swift) · [Connection identity](../../apps/macos/AIDLC/Conversations/ConversationIdentity.swift)

Resume a compatible saved provider session with bounded backoff if its identity and project context still match. For project sessions, validate applicable profile and workspace compatibility as part of recovery. Preserve the saved conversation when an old cached checkout or a rejected remote ID prevents resumption. Offer a fresh provider session configured for the current stage. The managed journey keeps one visible project conversation across deliberate profile transitions. [Recovery policy](../../apps/macos/AIDLC/Conversations/ConversationRecovery.swift) · [Conversation effects](../../apps/macos/AIDLC/Conversations/ConversationViewModel.swift)

| Situation | Behavior |
| --- | --- |
| Project reopened | Restore the previous conversation and its draft. The transcript remains visible while the provider reconnects. |
| Idle disconnect | Retry the compatible remote session within a bounded budget. |
| In-flight disconnect | Retain partial replies and mark the outcome as uncertain when the result cannot be confirmed. Hold queued messages for review. |
| Same session ready again | Restore the ability to send. The person chooses whether to continue, resend, or discard a held message. |
| Resumption refused or incompatible | Keep the historical transcript and offer a continuation in a new provider session. |
| Old event or permission arrives | Apply events only to the active attempt and retain tool permissions only for the turn that requested them. |

The project workflow database records decisions and artifact publication. The app's history database handles conversation continuity and drafts. This separation lets a restored workspace show the project at its recorded gate without replaying messages or granting Construction authorization. See [ADR 0003](0003-durable-journey-with-harness-authority.md) and [ADR 0005](0005-markdown-questions-with-native-review-cards.md).

## Alternatives considered

- **Rely on provider history.** It avoids part of local persistence. Providers differ in resumption support, and a remote session does not describe the app's active tab, unsent draft, queue, or local decisions.
- **Replay the interrupted turn automatically.** It can produce a seamless recovery for idempotent requests. The Harness can send messages that act on the checkout, and an interrupted stream may leave no proof that those effects were absent.
- **Start a fresh thread on every failure.** It simplifies process restart at the cost of provider context. A bounded attempt to resume preserves continuity when the provider supports it, with a fresh-session path for a real rejection.

## Consequences and evidence

- Recovery needs identifiers for the local conversation, remote session, and attempt. Tests must cover old events arriving after replacement and rejection of a mismatched connection.
- Agent resumption depends on the installed transport. A connection that closes because a turn deadline is reached may reconnect successfully while the earlier turn remains interrupted. Local logs in this session showed that exact distinction. The time-budget policy can evolve independently of the recovery and replay decision.
- Project focus restoration landed in `5e101f1`. Bounded reconnect and retention of uncertain work landed in `cef32aa`. Fixture checks exercise restart, project focus, partial replies, stale events, and the absence of automated prompt replay. [Conversation regressions](../../apps/macos/tests/ConversationRegression.swift) · [Workspace restore scenario](../../apps/macos/tests/verify-onboarding.sh)
