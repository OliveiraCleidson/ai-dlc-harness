# ADR 0004 — Shared checkout and role-based writes

**Status** Accepted

## Context

A separate cached project copy makes it easy to start an agent with a clean folder. It can also make a reviewer read a different branch, miss uncommitted edits, or see a stale version of the artifact the person has open. The team asked for one project checkout across agents and deferred automatic worktree management.

Sharing the checkout brings a responsibility boundary. A consultation needs to inspect code and plans. A planning turn needs to prepare reviewable artifacts. An implementation turn must wait until the applicable human decision authorizes it. The process that sees the project should have the permissions of its assigned role.

## Decision

Run the main project conversation and auxiliary agents in the selected, canonical project folder. Where the folder is part of a Git checkout, use that checkout and its current local files. Clear inherited Git and workspace overrides that could redirect the agent to another directory. The Harness uses an explicit role for each project session. [Coordinator](../../internal/agents/coordinator.go) · [Checkout access enforcement](../../internal/agents/project_access.go)

| Role | Read context | Write path |
| --- | --- | --- |
| Consultation | The current checkout and its artifacts | The protected checkout stays read-only. Consultation returns discussion or a proposal for review. |
| Planning | The current checkout, project rules, and the planning area | Write candidate workflow artifacts to the staging area. The Harness validates and publishes the applicable paths after an eligible turn. |
| Construction | The current checkout and the approved package | Implementation uses the real checkout after authorization and any applicable unit-plan decision. |

On macOS, roles that require checkout protection use process-level write restrictions. Include discovered Git metadata paths in the protected scope. If the required protection cannot be established, refuse the affected session. Prompt wording and provider tool settings supplement this boundary. The staging directory is a place for candidate files, and the helper checks which artifacts can be published. [Access rules](../../internal/agents/project_access.go) · [Staged publication](../../internal/harness/snapshot.go)

Use revisions and the project lease for workflows that change approved artifacts. A reviewer can suggest changes to a Construction plan while operating in consultation. Applying a reviewed proposal creates a new plan revision, which goes through approval before implementation. [Plan review](../../internal/harness/plan_review.go)

## Alternatives considered

- **A cached copy per agent.** It provides a simple write boundary. A copy can drift from the branch and local files that the person is reviewing, and old session IDs can bind the provider to the wrong directory.
- **One writable checkout for every role.** It removes the staging step. A request for advice would then have the same write path as an authorized implementation turn.
- **A worktree per task.** This can help isolate intentionally parallel implementation. It requires task ownership, branch and worktree lifecycle, evidence for the base revision, and an explicit way to integrate results. The current workflow has one project checkout and one primary execution path.

## Consequences

- Selecting another project changes the execution context. Selecting an auxiliary agent within a project changes the provider and role while keeping the same checkout.
- A saved chat from the cached-copy design remains readable. Recovery checks workspace suitability and can offer a fresh session in the selected folder while preserving useful history. [Conversation recovery](0006-local-history-and-safe-session-recovery.md)
- Staging adds validation and publication work to planning turns. Any future parallel writer needs an explicit isolation and integration decision in addition to the project lease.

## Evidence

Commit `ae747a6` moved sessions to the shared checkout and retained a continuation path for older sessions. The session validation exercised reading branch and file markers and publishing planning artifacts in disposable repositories. It used authenticated agents for the scoped read and planning checks, with fixture coverage for Construction and recovery. [Lifecycle fixtures](../../apps/macos/tests/verify-lifecycle.sh) · [Workspace and recovery scenarios](../../apps/macos/tests/OnboardingRegression.swift)
