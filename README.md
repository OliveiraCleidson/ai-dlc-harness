# AI-DLC Harness

AI-DLC Harness is a native macOS app for running the AI-Driven Development Life Cycle. It connects to a local coding agent, tracks the project's current stage, and puts questions, approvals, and workflow artifacts alongside the conversation.

The desktop app uses SwiftUI. A Go helper handles agent connections, project inspection, and workflow state. Xcode bundles the helper inside the macOS app, and the helper also builds as a standalone CLI.

Current stable release **v0.4.2**. Download macOS builds from [GitHub Releases](https://github.com/OliveiraCleidson/ai-dlc-harness/releases) and see the changes in the [changelog](CHANGELOG.md).

## Preview

![AI-DLC Harness walkthrough showing the welcome screen, agent selection, and preparation of the project vision and technical environment](docs/assets/ai-dlc-preview.webp)

## Run locally

Building the desktop app requires Xcode 16 or later and Go 1.27 or later. The built app targets macOS 13 or later. For installation, toolchain checks, and optional integrations, see the [contributor setup guide](CONTRIBUTING.md).

```sh
git clone https://github.com/oliveiracleidson/ai-dlc-harness.git
cd ai-dlc-harness
open apps/macos/AIDLC.xcodeproj
```

In Xcode, select the **AIDLC** scheme and **My Mac** as the destination, then press **⌘R**. On first launch, choose an available agent and select **Start Project** (`Iniciar projeto`) or **Open Existing Folder** (`Abrir pasta existente`). The app remembers the selected project between launches.

### Build from the terminal

Run these commands from the repository root.

```sh
xcodebuild -project apps/macos/AIDLC.xcodeproj -scheme AIDLC \
  -configuration Debug -destination 'generic/platform=macOS' \
  -derivedDataPath .build/macos build

open .build/macos/Build/Products/Debug/AIDLC.app
```

For a Release build, run the same build command with `-configuration Release`. The product is `.build/macos/Build/Products/Release/AIDLC.app`. Both configurations contain the Go executable at `Contents/MacOS/aidlc-cli`.

To create a universal macOS disk image with an Applications shortcut, follow the [distribution instructions](CONTRIBUTING.md#package-for-macos). The installed app includes the Go helper. Set up one of the supported agent CLIs to use the AI-DLC workflow.

### Run or build the CLI

```sh
go run ./cmd/aidlc
mkdir -p .build/cli
go build -o .build/cli/aidlc ./cmd/aidlc
```

The first command prints the helper's greeting. To build standalone CLI executables for Linux and Windows on x86-64, run the following commands.

```sh
mkdir -p .build/cli
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -o .build/cli/aidlc-linux-amd64 ./cmd/aidlc
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -o .build/cli/aidlc-windows-amd64.exe ./cmd/aidlc
```

The SwiftUI desktop app runs on macOS. The Linux and Windows binaries contain the Go helper.

## Connect an agent

The setup wizard detects local CLI installations and verifies their connection. The saved preference selects the default agent for the AI-DLC tab. Use **+** in the workspace to open a separate conversation with another available agent.

| Agent | Connection |
| --- | --- |
| Claude Code | `claude-agent-acp` adapter. [Claude ACP adapter](https://github.com/agentclientprotocol/claude-agent-acp) |
| Codex | Codex App Server when available, with `codex-acp` as an ACP fallback. [Codex ACP adapter](https://github.com/agentclientprotocol/codex-acp) |
| Antigravity | Native `agy acp`. [Antigravity CLI release notes](https://antigravity.google/docs/changelog/?tab=cli) |
| Kiro CLI | Native `kiro-cli acp`. [Kiro ACP documentation](https://kiro.dev/docs/cli/acp/) |

When an adapter is available for installation, **Install ACP** (`Instalar ACP`) installs it and verifies the connection again. Debug builds offer **Test ACP** (`Testar ACP`) for agents with verified ACP connections. The test session runs in a temporary folder.

## Work on an AI-DLC project

- **Start a project.** Enter a name and confirm or edit the suggested folder under `~/AI-DLC/Projetos/`. New projects use `code/` for implementation, `docs/` for deliverables, and `tmp/` for temporary files. The workflow uses `vision.md` and `tech-env.md` at the project root and stores its records under `aidlc-docs/`.
- **Import an existing project.** The preview shows the detected stage, available evidence, and proposed changes before writing. For a clean Git checkout, the app suggests a new local branch. Confirmation applies the harness resources and keeps the project's layout, source files, and audit history. Ambiguous state can be reviewed with an optional Codex analysis of a read-only snapshot. Interrupted imports can resume from their receipt.
- **Ask another agent.** The main conversation and auxiliary tabs share the selected project folder and see the same Git checkout. Auxiliary tabs have read-only access to that checkout. The conversation diagnostics show the effective folder and role.
- **Review the work.** Answer decision questions for requirements, user stories, application design, and units of work in the chat. Review the batch before sending. Open requirements, diagrams, and HTML prototypes from **Artifacts** (`Artefatos`), and use the project header to return to a pending review. The phase indicator follows `aidlc-docs/aidlc-state.md`. When an imported project is waiting for a Construction plan review, open the plan for the current unit before approving it.
- **Hand off or build.** After the applicable Inception reviews, use **Exit with Artifacts** (`Encerrar com artefatos`) to save a handoff in `aidlc-docs/handoff.md`, or use **Start Construction** (`Iniciar Construction`) to authorize implementation. During Preparation and Inception, the agent reads the real project folder and stages workflow artifacts for the helper to validate and publish.

Filter the artifact panel by title or path, then press Enter when one match remains. Use **Files** (`Arquivos`) in the same panel to browse the project tree.

The selected row follows the active document or report tab. Pin a preview to keep its tab and its reading mode while you open other files. Markdown previews hide HTML comments. Switch to **View Source** (`Ver fonte`) to read the original. Common source, configuration, and diagram files use syntax highlighting.

Open a project's **…** menu in the sidebar to rename its display name, archive it, remove it from the list, or move its folder to the macOS Trash. Restore archived projects from **Archived** (`Arquivados`). Removing a project from the list keeps its files and lets you recover the entry by opening the folder again.

When a Construction unit plan is waiting for review, use **Ask** (`Perguntar`) or **Request Changes** (`Pedir ajustes`) beside the review card, even before authorizing a Construction session. The reviewer uses the verified Codex App Server in read-only mode. Review the proposal and choose **Apply to Plan** (`Aplicar ao plano`) to update the plan and record the change. Open and approve the new revision in the execution session before implementing it with the project's selected agent.

If the workflow is waiting for answers while the question document is missing, use **Ask Agent for Questions** (`Pedir perguntas ao agente`) in the decision card.

The chat supports streaming responses, tool activity, Markdown, text attachments, and up to three PNG or JPEG images when the agent supports images. Each image can be up to 2 MiB and 4096 pixels per side. Conversation history and queued messages stay in local SQLite. Session resume is available when the connection supports it. ElevenLabs voice is optional and uses a Keychain-stored API key.

Reopening a project brings back the last conversation in focus and its unsent text draft. Open **Conversas** in the project tab bar to find other sessions. The saved transcript stays visible while the agent reconnects. If the saved session is unavailable, **Continuar em nova conversa** opens a new one using the project's current AI-DLC stage. Approvals and messages still require an explicit action.

Type `@` to reference a file or folder in the current project, `/` for available commands, or `$` for eligible Codex skills. Use ↑ or ↓ to choose a result and Tab or Enter to insert it. With an empty editor, ↑ recalls a prompt from the current conversation. Use **Responder** beside a message to quote it in the draft. Escape dismisses the selector, history, or quotation.

Shift+Enter adds a newline. Enter sends when the agent is ready and queues a follow-up during an active turn. For compatible Codex turns, Command+Enter steers the current turn. Use **Interromper e enviar** to request a stop and send after the previous turn ends. During an AI-DLC review, keep writing or use **Abrir consulta** to ask the agent in a read-only chat. Use the review card for the formal decision.

Open the model button beside the composer to change the model, effort, or speed options offered by the agent. A context ring appears when the session reports token usage and its context window. Click it to see token counts and whether the agent supplied an estimate.

Open **Opções da conversa → Sugestões e títulos** to enable contextual suggestions and automatic titles. Choose the signed-in Codex CLI or an OpenAI API key, which the app stores in the macOS Keychain. The selected provider receives bounded excerpts of the conversation and its AI-DLC stage. Click a suggestion, or type its prefix and press Tab, to insert an editable draft. Enter sends the draft and Escape dismisses suggestions. Use **Renomear conversa** to set a title manually.

When a connection drops, the app retries the same session up to three times when the agent supports resumption. An interrupted turn keeps its partial reply and indicates when its outcome could not be confirmed. Sending queued messages or confirming approvals after recovery requires an explicit action. **Opções da conversa → Diagnóstico** shows the last connection and turn timings. Operational events are also available in macOS Console under the app's bundle identifier and the `conversation` category.

The **Workspace** (`Área de trabalho`) menu lists the shell shortcuts.

| Shortcut | Action |
| --- | --- |
| ⌘1 | Return to the main tab |
| ⌥⌘← / ⌥⌘→ | Switch to the previous or next tab |
| ⌥⌘2 | Show or hide the artifact panel |
| ⇧⌘F | Open the artifact panel and focus its search field |
| ⌥⌘B | Open a browser tab |

The harness includes AWS AI-DLC v1.0.1 rules under MIT-0 and local skills for project preparation and visual design. [Rule provenance](internal/workflow/assets/aws-source.json) · [AWS AI-DLC rules license](internal/workflow/assets/aws/LICENSE)

## Repository layout

| Path | Responsibility |
| --- | --- |
| `apps/macos/AIDLC/` | SwiftUI desktop app, workspace state, chat, and local history |
| `apps/macos/tests/` | macOS regressions and agent fixtures |
| `cmd/aidlc/` | Go CLI entry point |
| `internal/` | Agent transports, workflow engine, harness, import, and voice |
| `docs/` | Architecture notes and reference material |

For tool installation, integration setup, and the regression commands, see [CONTRIBUTING.md](CONTRIBUTING.md). [AGENTS.md](AGENTS.md) provides an index for repository agents.

## License

AI-DLC Harness is available under the [MIT License](LICENSE). The bundled AWS AI-DLC rules retain their [MIT-0 license](internal/workflow/assets/aws/LICENSE).
