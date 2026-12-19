# Changelog

## Unreleased

### Added

- Per-project format detection, an upgrade preview, and recoverable local migrations that preserve AI-DLC decisions and restore the active stage.
- Assisted review for customized skills, with an option to preserve a local copy before updating bundled resources.
- A durable AI-DLC journey that keeps preparation, requirement questions, and later approvals in one project conversation.
- Revision-bound confirmation of the project vision and technical environment before Inception begins.
- A recoverable project journal for publishing workflow artifacts and handoff documents, with receipts for saved answers and human decisions.
- Go and Swift contract checks for helper routes, historical data, and native agent interactions, plus architectural checks selected by change scope.
- A process surface whose center follows the work: a stage map and timeline, the conversation, one question batch at a time, reviews on their best lens, and Construction by unit on a read-only board with a matrix, dependencies, and the code plan.
- Human stops for every AI-DLC v1 approval, including the Construction design stages, Code Generation, and Build and Test, each with a way out.
- Review comments anchored to headings, paragraphs, list items, and table rows, sent in a single adjustment request.
- Offline Mermaid rendering from a bundled copy pinned by digest, and a read-only `project overview` helper route.

### Changed

- Open requirements questions as cards after preparation is approved. Resume from saved answers after a connection interruption.
- Restore project chat history across profile changes and preserve explicit Construction authorization.
- Present decisions in the decision bar of each mode instead of a card in the composer.
- Switch between a decision and its conversation with a selector or ⌥⌘C. The selector points out a new agent answer, and an interrupted session shows its recovery actions in a notice.
- Open collapsible sections from anywhere on their title row.
- A pending `units` approval now covers the units, their dependencies, and the story map, so it is presented again after the update. A version from before this change ignores the new stops, frees the conversation, and keeps every recorded approval.

### Fixed

- Reject extra or oversized JSON input before running a one-shot helper command. Keep diagnostics separate from helper responses.
- Keep Go and Swift aligned on native question identifiers and choice labels.
- Reap voice helper processes reliably when they terminate immediately.

## [0.7.0] - 2026-12-16

### Added

- A native Presentation Lab for synthetic chat scenarios, off-screen captures, replay, and local agent inspection.
- Bounded, static text previews for project artifacts linked in chat.
- Opt-in native questions and ACP forms with local delivery receipts.

### Changed

- Adapt the model picker to the available screen space and preserve long model names. Use consistent agent logos across setup and chat.
- Keep detailed tool activity collapsed until expanded and show elapsed time in the conversation timeline.
- Select regression tests from changed paths and document Presentation Lab and SwiftUI verification in the agent skills.

### Fixed

- Preserve confirmed question delivery when SQLite is unavailable. Retry saving the local receipt without sending the answer again.
- Capture presentation scenarios with fractional layout heights and compare the full answer emitted by question cards.

## [0.6.0] - 2026-12-16

### Added

- Highlight Markdown as you write, quote a message in the composer, and recall earlier prompts from the current conversation with the arrow keys.
- Complete project files and folders with `@`, agent commands with `/`, and eligible Codex skills with `$` at the cursor. Project references send relative paths.
- Attach up to three PNG or JPEG images in sessions that support image input, with a preview and size limits.
- Use Command+Enter to steer an active Codex App Server turn when available, or choose to stop the current turn and send the next message after the stop is confirmed.

### Changed

- Save structured drafts and queued messages per conversation. Restore the queue after reopening, and let users edit waiting messages or recover them as drafts.
- Keep the composer available during an AI-DLC review. Open a read-only consultation in another tab while the formal decision stays in the review card.

### Fixed

- Hold queued messages when delivery cannot be confirmed or when session options have changed. Require a separate action to send again after reviewing the conversation.
- Preserve cursor position and native undo when completing commands and project references.

## [0.5.0] - 2026-12-16

### Added

- Add a searchable model and effort picker to the chat composer, with a compact agent icon and speed or reasoning options where the agent offers them.
- Show context window usage and token counts in the composer for Codex App Server and compatible ACP agents. Flag usage at 90% and restore the saved reading when the resumed session, model, and context can be verified.
- Show the effective project folder and the conversation's access role in diagnostics.

### Changed

- Open the main conversation and auxiliary chats in the selected project folder so they share the same Git branch, local edits, and artifacts.
- Give auxiliary chats read-only access to the checkout. During Preparation and Inception, stage and validate workflow artifacts before publishing them. Require explicit authorization for Construction.
- Preserve the history and drafts of conversations started in cached project copies. Offer to continue in a new conversation in the project folder when the original session cannot be resumed there.
- Document how to update the changelog and publish a tag while GitHub Actions builds and publishes the installer in the background.

### Fixed

- Render HTML previews directly in file tabs, with controls to switch to source or open the report in the workspace browser. Explain when a JavaScript-based page needs the project's server to render.
- Show rejected model or effort changes beside the picker. Keep the draft available and separate option changes from the state of a running response.
- Clear context readings that are no longer valid after a model change or compaction, and discard readings from other conversations or earlier connection attempts.

## [0.4.2] - 2026-12-16

### Changed

- Organize the macOS app by feature, with separate areas for onboarding, projects, conversations, workflow, artifacts, and workspace navigation.
- Separate conversation recovery, AI-DLC turn and approval decisions, import validation, and artifact link resolution from their process, storage, and filesystem adapters. Add regression tests for these policies, including stale approvals and concurrent authorization.

### Fixed

- Keep the conversation viewport stable while scrolling past contextual reply suggestions. Suggestions appear at the end of the transcript, with Tab still available to complete a draft.

## [0.4.1] - 2026-12-16

### Added

- Restore the last focused conversation and its unsent text draft when reopening a project, including conversations in auxiliary tabs. Browse other saved sessions from the **Conversations** menu.
- Keep saved messages visible during reconnection. When a saved session is unavailable, offer to start a new conversation at the project's current AI-DLC stage while preserving the original history.
- Add opt-in automatic titles and up to three reply suggestions based on the latest response and the current AI-DLC stage. Use the signed-in Codex CLI or an OpenAI API key stored in macOS Keychain.
- Rename conversations manually. Saved titles appear in the chat header, history, and auxiliary tabs.
- Add a conversation diagnostics panel with connection and response timings, the last agent event, and the failure reason when available. Operational logs are available in macOS Console.

### Changed

- Use contextual replies in place of fixed follow-up prompts. Clicking a suggestion or pressing Tab on a matching completion inserts an editable draft. Sending remains a separate action.
- Show elapsed response time, the active tool, and pending permission requests in the chat. Transport details are available from the diagnostics panel.
- Document recovery, conversation settings, and the `--workspace-restore` regression scenario.

### Fixed

- Reconnect to the same ACP or Codex App Server session after a disconnection, including during a response. Retry up to three times with increasing delays and reset the limit after a stable connection.
- Preserve partial replies after an interruption and indicate when delivery is uncertain. Keep queued messages and pending AI-DLC approvals for explicit confirmation after reconnection.
- Offer to start a new conversation when the agent rejects the previous session, with the earlier transcript available in project history.
- Keep concurrent title and suggestion requests in order and report provider errors in the conversation settings.
- Keep explicitly closed auxiliary tabs closed on relaunch while retaining their conversations in project history.
- Show completed ACP tool calls in the activity timeline when their results arrive as text or lists. Indicate when a finished turn contains a tool whose completion was unconfirmed.

## [0.3.0] - 2026-12-16

### Added

- Add a macOS app icon based on Pétala and a universal DMG build with an Applications shortcut, a checksum, and an optional Developer ID and notarization workflow.
- Add project actions for renaming, archiving, restoring, removing from the list, and moving a project folder to the Trash.
- Highlight common source and configuration formats in the artifact reader.
- Add a read-only Codex review chat for the current Construction unit plan, with proposal preview and explicit application before approval.
- Publish universal macOS DMGs and SHA-256 checksums from version tags through GitHub Actions.
- License AI-DLC Harness under MIT and include the license in the distributed app.

### Fixed

- Hide HTML comments in Markdown previews while preserving examples and the original source.
- Resolve project-relative Markdown references and open linked documents in their own tabs. Show missing references in the reader.
- Keep pin and close controls within their tabs.

## [0.2.1] - 2026-12-16

### Changed

- Use consistent pointer, pressed, keyboard focus, and selection feedback in the workspace, command suggestions, and AI-DLC question choices.
- Highlight the file behind the active document or report tab in both Artifacts and Files. Mark pinned tabs so their state stays visible as you switch between documents.

### Fixed

- Keep the active tab and preview in sync when opening, pinning, or closing a file. A pinned tab retains its Preview or Source mode while you open other files.
- Distinguish folders that are loading from empty folders. Refresh the active document when the window regains focus and surface read failures with a retry.
- Let AppKit manage the resize cursor over the workspace dividers.

## [0.2.0] - 2026-12-16

### Added

- Tab or Enter inserts the highlighted agent command. Clicking a next-message suggestion or typing its prefix and pressing Tab inserts an editable draft. A separate Enter sends the draft.
- A Workspace menu with shortcuts to return to the main tab, switch tabs, toggle the artifact panel, and focus artifact search.
- A review step for imported Construction plans. The shell opens the exact plan revision, records approval separately from session authorization, and surfaces the audit when delivery is uncertain.

### Changed

- AI-DLC question cards cover requirements, user stories, application design, and units of work. They show progress, link to unanswered questions, and return to the batch review after an individual edit. Each document keeps its own draft.
- While a document, browser, or consultation tab is open, the project header offers a shortcut back to a running conversation, pending question, or review.
- The pending decision is centered when a project opens without conversation history.
- The session status shows when an agent is waiting for a permission decision. Decisions that apply to future requests are available in the permission menu.
- The artifact panel includes all workflow groups and can filter by title or path. Enter opens the sole match.

### Fixed

- The selected tab stays visible when switching tabs in a narrow workspace.
- Reopening an imported Construction project resumes from the saved stage after authorization when no plan review is pending.
- When an imported Construction review lacks enough information to identify its document, the shell shows the issue and waits for the user's next instruction after session authorization.
- Returning to a question form refreshes answers from another window. A batch that changed after review must be reviewed again before submission.
- When the workflow is waiting for answers and the expected question document is missing, the question card can ask the project agent to prepare it.

## [0.1.0] - 2026-12-15

Initial release of AI-DLC Harness.

### Added

- A native macOS workspace that guides projects through preparation, Inception, and Construction. It shows the current stage, requirements questions, approval steps, and workflow artifacts alongside the chat.
- Agent discovery and connections for Claude Code, Codex, Antigravity, and Kiro CLI. The chat supports streaming, tool activity, Markdown, attachments, local history, and session resume where supported.
- A folder-based import flow that previews changes, suggests a local Git branch, preserves recorded progress and audit history, and can resume an interrupted import.
- Artifact and file navigation in workspace tabs, with HTML prototypes, editable diagram previews, and explicit visual design reviews.
- Project handoff with saved artifacts and a separate authorization step before the harness starts implementation.
- Optional ElevenLabs speech-to-text and playback, and a standalone Go helper with build targets for macOS, Linux, and Windows.
- Contributor setup instructions, local regression suites with agent fixtures, and an animated onboarding preview.

[0.7.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.7.0
[0.6.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.6.0
[0.5.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.5.0
[0.4.2]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.4.2
[0.4.1]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.4.1
[0.3.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.3.0
[0.2.1]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.2.1
[0.2.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.2.0
[0.1.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.1.0
