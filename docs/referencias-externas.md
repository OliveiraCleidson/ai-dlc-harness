# External references

## Product and architecture studies

| Reference | How it informed AI-DLC Harness |
| --- | --- |
| [Orca](https://github.com/stablyai/orca) | Studied the chat shell, model and context controls, command activity, prompt queues, session restoration, file and browser tabs, and multi-agent dispatch. The native workspace applies selected interaction and persistence patterns to its own workflow. The account usage panel was exploratory. |
| [Kiro Crew](https://github.com/kirodotdev/KiroCrew) | Used profile resolution, skill selection, per-session tool configuration, and adapter capabilities as references for configuring project agents. |
| [Open WebUI](https://github.com/open-webui/open-webui) | Informed the asynchronous generation of contextual follow-up suggestions and conversation titles as separate requests from the conversation turn. |
| [OpenUI](https://github.com/thesysdev/openui) | Evaluated as a reference for rendering structured agent questions and forms. The current shell presents decisions in native controls. |
| [Penpot](https://github.com/penpot/penpot) | Evaluated for embeddable low-fidelity mockups. The app uses local HTML prototypes in its own preview shell. |
| [Working Backwards and Tech Env](https://github.com/mavimariasme/working-backwards-skill/tree/9c6d98b7edab7a772d01c6ecd90316f7aae25811) | Informed the sequence of the two original project preparation skills, which produce the vision and technical environment documents. |
| [Mermaid](https://github.com/mermaid-js/mermaid) | Provides the text diagram format referenced by the workflow, which keeps diagrams reviewable alongside their source. Version 11.17.2 is bundled, pinned by digest, and rendered offline in an isolated viewer. [Bundled copy](../apps/macos/AIDLC/Resources/Mermaid/README.md) |
| [Excalidraw](https://github.com/excalidraw/excalidraw) | Provides the editable scene format used for visual design artifacts. The [CLI](https://github.com/excalidraw/cli) is an optional local renderer. |
| [Lefthook](https://github.com/evilmartians/lefthook) | Considered for future local hooks that call the repository's affected-check selector. |
| [AWS AI-DLC Workflows](https://github.com/awslabs/aidlc-workflows) | Source of the bundled methodology rules. The [provenance manifest](../internal/workflow/assets/aws-source.json) records the exact revision and checksums. The rules retain their [MIT-0 license](../internal/workflow/assets/aws/LICENSE). |

## Agent connections

These providers run as separate local installations. The harness uses [Agent Client Protocol](https://github.com/agentclientprotocol/agent-client-protocol) for compatible sessions. The [Model Context Protocol](https://github.com/modelcontextprotocol/modelcontextprotocol) and [MCP Apps](https://github.com/modelcontextprotocol/ext-apps) are protocol references for tools and interactive artifacts.

| Agent | Connection and upstream links |
| --- | --- |
| Claude Code | Connects through the [Claude ACP adapter](https://github.com/agentclientprotocol/claude-agent-acp). See the [provider repository](https://github.com/anthropics/claude-code). |
| Codex | Uses the [Codex App Server](https://developers.openai.com/codex/app-server/) when available and the [ACP adapter](https://github.com/agentclientprotocol/codex-acp) as a fallback. See the [CLI repository](https://github.com/openai/codex). Read-only assisted import and Construction plan review require the verified App Server. Its native sessions also offer skill completion and turn steering when supported. |
| Antigravity | Connects using native `agy acp`. See the [CLI release notes](https://antigravity.google/docs/changelog/?tab=cli) for supported releases. |
| Kiro CLI | Connects using native `kiro-cli acp`. See the [ACP guide](https://kiro.dev/docs/cli/acp/) and the [public issue tracker](https://github.com/kirodotdev/Kiro). If the isolated workflow configuration asks for authentication, run the command the app shows and reconnect. |

The authenticated fixtures use `--workflow-real` for Kiro CLI and `--codex-real` for Codex. Use them to check a live provider integration separately from deterministic fixture regressions.

### Metadata and voice

Contextual suggestions and automatic titles can use a signed-in Codex CLI or an [OpenAI API](https://developers.openai.com/api/docs/) key. Optional speech recognition and playback use the [ElevenLabs API](https://elevenlabs.io/docs/api-reference/introduction). The app stores API keys in the system keychain.

### Diagram renderer setup

To enable PNG previews, install the optional diagram CLI and a supported browser. Keep the CLI on the app's executable search path. The original scene stays available under **View Source**.

```sh
npm install -g @excalidraw/cli
excalidraw --version
```

See the [CLI documentation](https://plus.excalidraw.com/docs/cli) for renderer requirements.

## Development toolchain

| Tool or reference | Role |
| --- | --- |
| [Xcode](https://developer.apple.com/xcode/) | macOS compiler, debugger, and build tooling. See the [command-line build guide](https://developer.apple.com/library/archive/technotes/tn2339/_index.html) and [notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/). |
| [Swift](https://github.com/swiftlang/swift) and [SwiftUI](https://developer.apple.com/documentation/swiftui) | Desktop implementation and native interface. |
| [Go](https://github.com/golang/go), [SQLite](https://sqlite.org/src/), and [Git](https://github.com/git/git) | Helper implementation, local persistence, and project branch operations. See the [Go installation guide](https://go.dev/doc/install). |
| [Python](https://github.com/python/cpython) | Regression orchestration and simulated agents. |
| [Node.js](https://github.com/nodejs/node) and [npm](https://github.com/npm/cli) | Optional adapter and renderer installation. See the [runtime downloads](https://nodejs.org/en/download). |
| [swift-format](https://github.com/swiftlang/swift-format) and [SwiftLint](https://github.com/realm/SwiftLint) | Candidates for formatting checks and static style rules. |
| [SwiftSyntax](https://github.com/swiftlang/swift-syntax) | Reference for checking architectural boundaries structurally. Align any implementation with the compiler version. |
| [Swift Subprocess](https://github.com/swiftlang/swift-subprocess) | Candidate for simplifying process adapters after validating the deployment target. |
| [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture) and [Perception](https://github.com/pointfreeco/swift-perception) | References for coordinating state and effects and for backporting observation. Reconsider adoption when a concrete feature warrants it. |
| [Swift Testing](https://developer.apple.com/documentation/testing), [XCUIAutomation](https://developer.apple.com/documentation/xcuiautomation), and [fitness functions](https://www.thoughtworks.com/insights/articles/fitness-function-driven-development) | References for unit tests, interface automation, and repeatable architecture checks. |

## Native interface guidance

The development guides use these platform references for native interaction, state, concurrency, and verification.

- [Acessibilidade](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- [Adotar Liquid Glass](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass)
- [Auditorias de acessibilidade](https://developer.apple.com/documentation/accessibility/performing-accessibility-audits-for-your-app)
- [Busca em SwiftUI](https://developer.apple.com/documentation/swiftui/adding-a-search-interface-to-your-app)
- [Concorrência do Swift](https://docs.swift.org/latest/documentation/the-swift-programming-language/concurrency/)
- [ContentUnavailableView](https://developer.apple.com/documentation/swiftui/contentunavailableview)
- [Cores](https://developer.apple.com/design/human-interface-guidelines/color)
- [Desfazer e refazer](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo)
- [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos/)
- [Diretrizes de design de APIs Swift](https://www.swift.org/documentation/api-design-guidelines/)
- [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback)
- [Foco e seleção](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection/)
- [Gerenciar dados no SwiftUI](https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app)
- [Identidade e ciclo de vida no SwiftUI](https://developer.apple.com/videos/play/wwdc2021/10022/)
- [Inspector](https://developer.apple.com/documentation/swiftui/view/inspector%28ispresented%3Acontent%3A%29/)
- [Isolamento e data-race safety no Swift 6](https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/dataracesafety/)
- [Janelas](https://developer.apple.com/design/human-interface-guidelines/windows)
- [Menu em SwiftUI](https://developer.apple.com/documentation/swiftui/building-and-customizing-the-menu-bar-with-swiftui)
- [Migração para Observation](https://developer.apple.com/documentation/swiftui/migrating-from-the-observable-object-protocol-to-the-observable-macro)
- [Modo de linguagem Swift 6](https://www.swift.org/documentation/concurrency/)
- [Métricas de desempenho no XCTest](https://developer.apple.com/documentation/xctest/xctossignpostmetric)
- [Navegação em SwiftUI](https://developer.apple.com/documentation/swiftui/migrating-to-new-navigation-types)
- [NSViewRepresentable](https://developer.apple.com/documentation/swiftui/nsviewrepresentable)
- [Observação em alvos anteriores ao macOS 14](https://developer.apple.com/documentation/swiftui/monitoring-model-data-changes-in-your-app)
- [Panels](https://developer.apple.com/design/human-interface-guidelines/panels)
- [Progresso](https://developer.apple.com/design/human-interface-guidelines/progress-indicators)
- [Semântica de isolamento desde o Swift 6.2](https://docs.swift.org/latest/documentation/diagnostics/nonisolated-nonsending-by-default/)
- [Settings](https://developer.apple.com/documentation/foundation/adding-a-settings-interface-to-your-app)
- [Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars)
- [Swift 6.4](https://www.swift.org/blog/swift-6.4-released/)
- [SwiftUI no Instruments](https://developer.apple.com/videos/play/wwdc2025/306/)
- [Table](https://developer.apple.com/documentation/swiftui/table)
- [Tarefas dependentes de identidade](https://developer.apple.com/documentation/swiftui/view/task%28id%3Aname%3Apriority%3Afile%3Aline%3A_%3A%29)
- [Teclado](https://developer.apple.com/design/human-interface-guidelines/keyboards/)
- [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
