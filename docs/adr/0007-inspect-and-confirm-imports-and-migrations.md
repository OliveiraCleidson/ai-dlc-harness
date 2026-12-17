# ADR 0007 — Inspect and confirm imports and project migrations

**Status** Accepted

## Context

People already have AI-DLC projects created outside the app or with earlier Harness builds. Some are active and have approvals, handwritten changes, custom skills, or a local database. Opening a folder should reveal whether work can continue safely and what adaptation would be required before modifying it.

A release version describes the application build. The project's required write format changes only when the persisted contract changes. The installed rule and skill bundle can also change independently. Treating all three as the same version would force unnecessary migrations and make restore decisions ambiguous.

## Decision

Separate adoption from format migration. Both begin with a read-only inspection that returns an explicit plan or compatibility result. Apply only the plan confirmed by the person, and revalidate it under the project lease before writing. [Import inspection](../../internal/projectimport/inspect.go) · [Migration catalog](../../internal/projectupgrade/policy.go)

| Concern | Source and handling |
| --- | --- |
| Existing foreign or legacy project | Inspect layout, state, audit history, and evidence. Keep the project's existing source and document layout. Offer assisted analysis on an isolated read-only copy when evidence is ambiguous. |
| Project format | Record the required portable format in `.aidlc-interface/project.json`. Apply ordered migrations from a recognized legacy format. Refuse writes when the project claims a newer format than the helper supports. |
| Bundled resources | Record installed resources and digests in `.aidlc-interface/resources.json`. Surface conflicts with edited bundled skills and allow preserving a selected copy before replacing resources. |
| App build | Report build and supported project format independently. The migration receipt records the build that applied the approved change. |

For a suitable clean Git checkout, offer a new local branch as the suggested write strategy. Verify the confirmed branch choice and base. Git protects tracked changes, while the backup also covers replaced files and a consistent snapshot of the project SQLite database when present. Keep the backup outside the checkout. [Format contract](../../internal/workflow/project_format.go) · [Upgrade and restore guide](../../CONTRIBUTING.md#project-format-and-upgrades)

Import records progress so interrupted adoption can resume. Upgrade records the operation ID, preview fingerprint, and intended file changes in a durable journal. On recovery, recognize effects already applied, apply remaining approved effects, and stop on divergent evidence. Write the completion receipt after verifying the resulting project format, resources, and preserved evidence. Clear the pending journal only after completion. The helper controls writes. An optional skill-based analysis returns evidence and a proposal for the person to review. [Import apply](../../internal/projectimport/apply.go) · [Upgrade publication](../../internal/projectupgrade/publication.go) · [Update-project skill](../../internal/agents/update-project/SKILL.md)

## Alternatives considered

- **Automatically rewrite projects on open.** It reduces clicks for fully known inputs. It can alter approvals, customizations, or a working checkout before the person sees the impact.
- **Let an agent perform the migration directly.** It could interpret unusual legacy layouts. A deterministic plan and post-write verification provide a reproducible mutation boundary, with an agent available to help assess ambiguous evidence.
- **Use the app release or Git branch as the compatibility and recovery mechanism.** Both are useful context. A checked-in format version describes what a project needs, and a journal and database backup cover local state that source control alone cannot restore.

## Consequences and evidence

- A format change requires a new catalog entry and a historical fixture. Existing confirmed decisions, history, drafts, and workflow evidence are compatibility obligations.
- A preview becomes stale if its relevant evidence changes. The user can inspect the new proposal. Backups and journals consume local storage and should remain outside published project artifacts and commits.
- Adoption was introduced in `ae39c7a`. Format migrations and the UI preview landed in `596ec67` and `80df55d`. The regression in `a04b9d0` seeded a legacy conversation and verified the same ID, draft, saved answer, and review after relaunch. Local tests included backup, stale plans, changed files, interrupted migration, and future-format refusal. Those checks used disposable project data and a simulated analysis agent. [Upgrade regressions](../../internal/projectupgrade/upgrade_test.go) · [Project-upgrade GUI scenario](../../apps/macos/tests/verify-onboarding.sh)
