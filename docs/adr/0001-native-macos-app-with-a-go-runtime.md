# ADR 0001 — Native macOS app with a Go runtime

**Status** Accepted

## Context

AI-DLC Harness started as a small desktop app for a team using Macs. The product needed a native macOS experience and a practical way to run shared project and agent operations on Linux and Windows. The original goal of a single distributable was about installation. A teammate should be able to install an app with its helper already present. A developer on another operating system should be able to run a standalone command.

Some responsibilities need desktop APIs. The app manages windows, tabs, the composer, keyboard focus, accessibility, filesystem pickers, and a local conversation history. Project inspection, agent process management, and workflow rules also need to work without a desktop window.

## Decision

Keep SwiftUI and AppKit in the macOS app and put reusable workflow and agent operations in Go. Keep both in the same repository, with the Go executable as the process boundary.

| Surface | Ownership |
| --- | --- |
| macOS app | Present setup and the workspace, capture user intent, retain local UI state, and coordinate the helper |
| Go runtime | Discover and connect agents, inspect and modify projects under workflow policy, and produce typed results |
| CLI entry point | Expose the same Go packages to scripts, fixtures, and headless callers |
| Build | Bundle the Go helper as `Contents/MacOS/aidlc-cli` inside the macOS app and build standalone Go executables independently |

The desktop app launches the bundled helper. One-shot operations return JSON and use standard error for diagnostics. Interactive conversations exchange JSON Lines over standard input and output. Keep route semantics and wire compatibility explicit so both callers exercise the same implementation. [CLI entry point](../../cmd/aidlc/main.go) · [Helper launcher](../../apps/macos/AIDLC/App/AIDLCHelper.swift) · [Route inventory](../../contracts/aidlc-cli/routes.json)

The macOS app and its helper ship together. Linux and Windows are supported Go build targets. Runtime capabilities depend on the local agent and platform. Verify checkout protection on the target platform before enabling a role that requires it. [Build instructions](../../README.md#run-or-build-the-cli) · [Workspace policy](0004-shared-checkout-and-role-based-writes.md)

## Alternatives considered

- **Swift for the entire stack.** This would give the first macOS app a single language and build pipeline. The team would still need a portable distribution and a headless boundary for the shared operations it wanted to run outside macOS.
- **A cross-platform desktop UI from the start.** A shared desktop shell could widen GUI coverage early. The initial users were on macOS and asked for a native experience, so the second desktop target could wait until the product needed it.
- **Embed the Go runtime through a library interface.** That could avoid launching a subprocess for each command. It would add a cross-language ABI and make the desktop and standalone CLI entry points differ. The process boundary is inspectable and easy to exercise with fixtures.

## Consequences

- A desktop build needs both Xcode and Go. The packaged app carries a helper built for the same architecture. [Build phase](../../apps/macos/build-go-helper.sh)
- Changes to a helper route can affect the GUI, CLI users, and fixtures. Keep process launch and wire encoding at the boundary and use affected contract checks. [Contract checks](../../CONTRIBUTING.md#verify-architectural-fitness)
- The app can preserve its interface when the helper or a provider process exits. It still needs an explicit recovery policy for in-flight work. [Conversation recovery](0006-local-history-and-safe-session-recovery.md)

## Evidence

The initial native app and CLI were introduced in `8d60e8d` and `b29ef17`. Debug builds verified the bundled executable and native setup. Disposable fixtures exercise the app and the CLI separately. See the [build and test instructions](../../CONTRIBUTING.md#run-the-checks).
