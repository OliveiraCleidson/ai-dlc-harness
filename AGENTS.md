# Repository guide for agents

- [README](README.md) covers the app, local startup, Debug and Release builds, and the standalone CLI.
- [Contributing](CONTRIBUTING.md) covers tool installation, optional integrations, regression commands, and commit conventions.
- [SwiftUI and MVVM](.agents/skills/swiftui-mvvm/SKILL.md) describes the state and view boundaries for macOS changes.
- [Architecture notes](docs/inventario-orquestracao-ai-dlc.md) describe how the workspace, harness, and agents interact.

The desktop app lives in `apps/macos/AIDLC/`. The helper entry point is `cmd/aidlc/` and the shared implementation lives in `internal/`. Use the checks in the contributor guide that cover the path you change.
