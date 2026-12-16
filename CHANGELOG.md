# Changelog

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
- Artifact and file navigation in workspace tabs, with HTML prototypes, Excalidraw previews, and explicit visual design reviews.
- Project handoff with saved artifacts and a separate authorization step before the harness starts implementation.
- Optional ElevenLabs speech-to-text and playback, and a standalone Go helper with build targets for macOS, Linux, and Windows.
- Contributor setup instructions, local regression suites with agent fixtures, and an animated onboarding preview.

[0.3.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/releases/tag/v0.3.0
[0.2.1]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.2.1
[0.2.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.2.0
[0.1.0]: https://github.com/OliveiraCleidson/ai-dlc-harness/tree/v0.1.0
