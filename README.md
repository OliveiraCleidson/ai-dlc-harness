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

See [supported agents and connection details](docs/referencias-externas.md#agent-connections) for upstream CLI and adapter links.

When an adapter is available for installation, **Install ACP** (`Instalar ACP`) installs it and verifies the connection again. Debug builds offer **Test ACP** (`Testar ACP`) for agents with verified ACP connections. The test session runs in a temporary folder.

## Work on an AI-DLC project

- **Start a project.** Enter a name and confirm or edit the suggested folder under `~/AI-DLC/Projetos/`. New projects use `code/` for implementation, `docs/` for deliverables, and `tmp/` for temporary files. The workflow uses `vision.md` and `tech-env.md` at the project root and stores its records under `aidlc-docs/`.
- **Import an existing project.** The preview shows the detected stage, available evidence, and proposed changes before writing. For a clean Git checkout, the app suggests a new local branch. Confirmation applies the harness resources and keeps the project's layout, source files, and audit history. Ambiguous state can be reviewed by the supported analysis agent using a read-only snapshot. Interrupted imports can resume from their receipt.
- **Ask another agent.** The main conversation and auxiliary tabs share the selected project folder and see the same Git checkout. Auxiliary tabs have read-only access to that checkout. The conversation diagnostics show the effective folder and role.
- **Follow the process.** The stage rail follows `aidlc-docs/aidlc-state.md`, and the center changes with the work at hand. **Situar-se** shows the stage map and the timeline when you resume without a pending decision. **Conversar** keeps the agent in the center during Preparation and Inception turns. **Responder** shows one question batch at a time. **Revisar** opens each approval on its best lens, such as the route, diagrams, prototype, unit dependencies, or code plan, with the document always one click away. **Acompanhar** shows Construction by unit on a read-only board, with a matrix, dependencies, and the code plan, and the execution session in the side panel.
- **Review the work.** Every AI-DLC v1 approval stops for a decision, including the Construction design stages, Code Generation, and Build and Test. Comment on headings, paragraphs, list items, or table rows; the comments go out in one adjustment request. Use the **Decisão** / **Conversa do AI-DLC** selector above a decision to read the agent's conversation; it points out a new answer. Use the project header to return to a pending review. When an imported project is waiting for a Construction plan review, open the plan for the current unit before approving it.
- **Hand off or build.** After the applicable Inception reviews, use **Exit with Artifacts** (`Encerrar com artefatos`) to save a handoff in `aidlc-docs/handoff.md`, or use **Start Construction** (`Iniciar Construction`) to authorize implementation. During Preparation and Inception, the agent reads the real project folder and stages workflow artifacts for the helper to validate and publish.

Filter the artifact panel by title or path, then press Enter when one match remains. Use **Files** (`Arquivos`) in the same panel to browse the project tree.

The selected row follows the active document or report tab. Pin a preview to keep its tab and its reading mode while you open other files. Markdown previews hide HTML comments. Switch to **View Source** (`Ver fonte`) to read the original. Common source, configuration, and diagram files use syntax highlighting.

Open a project's **…** menu in the sidebar to rename its display name, archive it, remove it from the list, or move its folder to the macOS Trash. Restore archived projects from **Archived** (`Arquivados`). Removing a project from the list keeps its files and lets you recover the entry by opening the folder again.

When a Construction unit plan is waiting for review, use **Ask** (`Perguntar`) or **Request Changes** (`Pedir ajustes`) in the review, even before authorizing a Construction session. The reviewer uses a [verified read-only session](docs/referencias-externas.md#agent-connections). Review the proposal and choose **Apply to Plan** (`Aplicar ao plano`) to update the plan and record the change. Open and approve the new revision in the execution session before implementing it with the project's selected agent.

If a stop is waiting while its document is missing, use **Ask the agent to prepare the questions** (`Pedir ao agente para preparar as perguntas`) or **Ask the agent to prepare the document** (`Pedir ao agente para preparar o documento`) in the decision bar.

The chat supports streaming responses, tool activity, Markdown, text attachments, and up to three PNG or JPEG images when the agent supports images. Each image can be up to 2 MiB and 4096 pixels per side. Conversation history and queued messages stay in local SQLite. Session resume is available when the connection supports it. Optional voice uses a [provider API key](docs/referencias-externas.md#metadata-and-voice) stored in Keychain.

Reopening a project brings back the last conversation in focus and its unsent text draft. Open **Conversas** in the project tab bar to find other sessions. The saved transcript stays visible while the agent reconnects. If the saved session is unavailable, **Continuar em nova conversa** opens a new one using the project's current AI-DLC stage. Approvals and messages still require an explicit action.

Type `@` to reference a file or folder in the current project, `/` for available commands, or `$` for skills offered by the active agent. Use ↑ or ↓ to choose a result and Tab or Enter to insert it. With an empty editor, ↑ recalls a prompt from the current conversation. Use **Responder** beside a message to quote it in the draft. Escape dismisses the selector, history, or quotation.

Shift+Enter adds a newline. Enter sends when the agent is ready and queues a follow-up during an active turn. For compatible turns, Command+Enter steers the current turn. Use **Interromper e enviar** to request a stop and send after the previous turn ends. During an AI-DLC review, ask the agent in the read-only consultation in the side panel. Use the decision bar for the formal decision.

Open the model button beside the composer to change the model, effort, or speed options offered by the agent. A context ring appears when the session reports token usage and its context window. Click it to see token counts and whether the agent supplied an estimate.

Open **Opções da conversa → Sugestões e títulos** to enable contextual suggestions and automatic titles. Choose a [supported metadata provider](docs/referencias-externas.md#metadata-and-voice). The app stores any API key in Keychain. The selected provider receives bounded excerpts of the conversation and its AI-DLC stage. Click a suggestion, or type its prefix and press Tab, to insert an editable draft. Enter sends the draft and Escape dismisses suggestions. Use **Renomear conversa** to set a title manually.

When a connection drops, the app retries the same session up to three times when the agent supports resumption. An interrupted turn keeps its partial reply and indicates when its outcome could not be confirmed. Sending queued messages or confirming approvals after recovery requires an explicit action. **Opções da conversa → Diagnóstico** shows the last connection and turn timings. Operational events are also available in macOS Console under the app's bundle identifier and the `conversation` category.

The **Workspace** (`Área de trabalho`) menu lists the shell shortcuts.

| Shortcut | Action |
| --- | --- |
| ⌘1 | Return to the main tab |
| ⌥⌘← / ⌥⌘→ | Switch to the previous or next tab |
| ⌥⌘2 | Show or hide the artifact panel |
| ⇧⌘F | Open the artifact panel and focus its search field |
| ⌥⌘C | Switch between the decision and its conversation |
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
