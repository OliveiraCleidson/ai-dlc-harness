# ADR 0005 — Markdown questions with native review cards

**Status** Accepted

## Context

AI-DLC already defines a portable question document with numbered prompts, lettered alternatives, and `[Answer]` fields. Early agents directed people to open a Markdown file and fill it in. The Harness should present those decisions in the working conversation while keeping an artifact that the agent and other tools can read. This matters for requirements, planning rounds, and later design or unit decisions.

A person may answer several questions, close the app, or ask for an adjustment before sending. A provider can lose its connection after the app saves answers. These are different points in the lifecycle and need separate records. A decision identified only by the visible alternative label would also be fragile when the label contains Markdown or the wording changes.

## Decision

Use the active, revisioned Markdown document as the question and final-answer record. Go selects the document for the current gate, parses question and option IDs, and returns a batch to the app. SwiftUI presents the batch, offers a free-text field for **Other** when the option supports it, and lets the person review the answers before dispatch. A displayed label and its option ID serve different purposes. [Question parser and writer](../../internal/workflow/questions.go) · [Question cards and review](../../apps/macos/AIDLC/Workflow/WorkflowDecision.swift)

Keep the author-supplied question and its context readable in both the card and the review. Preserve formatted labels through parsing and interpret Markdown for display. Keep choice selection bound to the option ID, with the person's free-text response treated as a literal value. Context can exist in the question body or around the batch. The presentation should keep that material accessible within the existing card and preserve access to the source document. These requirements address the defects found in this session, where plain text exposed formatting markers, label trimming damaged closing markers, and context could disappear or become hard to read.

| User action or event | Persistence and delivery |
| --- | --- |
| Choose an option or edit **Other** | Update the local SQLite draft for that project, document, and revision. This happens as the person edits. |
| Move between questions or review the batch | Keep the editable choices in SQLite. The document remains available for review with its current answer fields. |
| Confirm **Send answers** | Recheck the gate and document revision, validate the pending questions, and write only the applicable `[Answer]` fields. |
| Notify the agent | Send a separate workflow instruction using the saved document and revision. Retain the local write confirmation if delivery becomes uncertain. |
| Reopen after interruption | Restore the draft or read the recorded answers. Offer an explicit continuation action when the agent's receipt is missing. |

The Go write path verifies the revision, required answers, option IDs, and the current gate. It preserves all document bytes outside the answer fields. SQLite drafts use revision checks to prevent an obsolete window from replacing newer choices. When a revision changes, the app can carry over choices whose question definitions still match. Preserve the formal review and authorization boundaries of [ADR 0003](0003-durable-journey-with-harness-authority.md).

## Alternatives considered

- **Keep the Markdown as the only editing surface.** This already works in any editor and keeps a portable artifact. It asks the user to learn the answer syntax and move between the editor and chat for an action the application can guide.
- **Store final answers only in the app database.** It simplifies the UI state but makes agent continuity and review depend on the local app database. The Markdown artifact is useful for versioning, sharing, and inspecting a project's decisions.
- **Require native provider questions for every workflow gate.** A provider can offer a native response interface. Gate questions also need to run across providers, bind to a project revision, and survive a provider change. Native assistant requests use their own protocol contract and receipts.

## Consequences and evidence

- Cloning or sharing a checkout carries the submitted decisions with the project. Draft portability would require moving the app's local SQLite data through an explicit export or migration.
- The same choice stays valid across presentation changes when the underlying question and reviewed revision still match. Automated checks must verify the submitted ID, the literal detail, and the saved bytes as well as the visible formatting.
- Fixture coverage exercises choice editing, **Other**, reopen, simultaneous windows, changed revisions, and recovery after a drop between the file write and the agent notification. The Markdown characterization confirmed why the visual fix is needed. Its follow-up in the working tree verified context and formatting in both views. [Question round-trip tests](../../internal/workflow/workspace_test.go) · [Answer receipts](../../internal/harness/answer_receipt.go) · [Graphical journey](../../apps/macos/tests/OnboardingRegression.swift)
