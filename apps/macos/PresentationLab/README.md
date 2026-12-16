# Presentation Lab

Presentation Lab is a development-only macOS app that renders shared chat views with synthetic inputs. Its executable also runs the tests described below. Build it with the `PresentationLab` scheme or run these commands from the repository root.

```sh
scripts/aidlc-ui list --json
scripts/aidlc-ui preview markdown.code-long --width 340 --theme dark
scripts/aidlc-ui capture markdown --theme both
scripts/aidlc-ui replay connection-interrupted --step 6
scripts/aidlc-ui test --suite core --json
scripts/aidlc-ui test --suite replay --json
scripts/aidlc-ui test --suite interaction
scripts/aidlc-ui test --suite interaction tool-app.inspect
```

Search for a scenario by title or ID. Select a width and theme, change its synthetic input in the inspector, then use **Restaurar** to recover the original. **Copiar código** records the copied bytes in the inspector. The inspector also shows the command to reopen the current profile.

## Checks and evidence

| Suite | What runs |
| --- | --- |
| `core` | Schema, ordering, Markdown output and project-link policy |
| `rendering` | Off-screen AppKit snapshots, viewport bounds, and the real Copy code action |
| `visual` | Exact pixel and geometry comparison against reviewed captures |
| `interaction` | Native composer focus and Shift+Return, plus a separate sandboxed tool panel case |
| `replay` | Real conversation state with a fake transport, including disconnection and stale events |
| `performance` | Repeated streaming reduction measurement and preservation of all input |

Runs record their status and evidence under `.build/presentation/<run-id>/`. A graphical macOS session is required for rendering and interaction. Check exit codes with `0` for pass, `1` for regression, `2` for invalid input, `3` for unavailable infrastructure, and `4` for a timeout. Use the existing fixture app for the end-to-end Harness keyboard walkthrough. Complete VoiceOver validation manually in a graphical session.

To compare captures from two local runs, use the IDs in their reports.

```sh
scripts/aidlc-ui diff <reference-run> <candidate-run> markdown.code-long --width 340 --theme dark
```

The output includes images, a difference mask, dimensions, and an HTML gallery. A candidate never updates a checked-in baseline. Review a candidate in both themes and widths and verify its profile before adding it under `apps/macos/tests/Presentation/References/`. Each PNG needs a JSON sidecar with its capture report's `profile`, `os`, `architecture`, `xcode`, and `scale`, plus `pngSHA256` and `reviewedBy`. Visual checks are informational until baseline stability is established on independent machines. Run `scripts/aidlc-ui test --visual` to compare the four approved profiles of `markdown.code-long` on the matching macOS and Xcode versions.

Add a scenario to `tests/Presentation/PresentationScenarios.swift` using a stable family and ID. Share a production view, provide a normal case and a limit case, and write independent assertions about the visible result and effects. For example, a Markdown copy fixture keeps exact expected bytes, including its final line feed. A capture alone cannot detect a truncated copy.

The affected check selector runs core and logical replay in applicable macOS checks. Use `python3 scripts/check.py --layer presentation-gui` on a Mac with a graphical session to run the selected graphical checks.

`scripts/aidlc-ui test --suite rendering` runs the full catalog. Pass a family or a scenario ID to run only its profiles.

## Local agent inspection

Register an MCP stdio server with the absolute path to `scripts/aidlc-ui` as its command and `["mcp"]` as its arguments. The service accepts synthetic scenario IDs, known capture profiles, replay steps, and local execution UUIDs. It returns reports under the same local run root. Run `python3 apps/macos/tests/Presentation/verify_mcp.py` to verify the protocol and compare results with the standalone commands.

## Experimental interactions

The native question and form adapters are opt-in while live compatibility is being verified. Use `AIDLC_NATIVE_QUESTIONS=1` for a supported Codex App Server session or `AIDLC_NATIVE_FORMS=1` for an ACP fixture that supports form elicitation. The form adapter supports bounded text, string choices, and booleans. Each answer has a local receipt. An interrupted write remains uncertain after reopening the conversation.

`question.codex-fixture` loads the same request and expected response as the Codex integration fixture. Its observation is required. `question.multiple` is the form exploration case. Its optional observation is hidden when the user selects **Outro**. Run `scripts/aidlc-ui test --suite interaction question` to exercise both behaviors.

Artifact previews use text and recheck the project path when opened. The isolated tool panel has a synthetic test and a textual fallback. Provider-delivered tool panels require a verified capability before activation.
