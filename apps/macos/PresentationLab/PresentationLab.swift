import AppKit
import SwiftUI

@main
@MainActor
enum PresentationLab {
    static var initialProfile: PresentationExecution.Profile?

    static func main() {
        if CommandLine.arguments.dropFirst().isEmpty {
            PresentationLabApp.main()
        } else if CommandLine.arguments.dropFirst().first == "--preview" {
            do {
                initialProfile = try PresentationExecution.previewProfile(Array(CommandLine.arguments.dropFirst(2)))
                PresentationLabApp.main()
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(2)
            }
        } else {
            exit(PresentationExecution.run(Array(CommandLine.arguments.dropFirst())))
        }
    }
}

private struct PresentationLabApp: App {
    var body: some Scene {
        WindowGroup("Presentation Lab") { LabWindow() }
            .defaultSize(width: 1240, height: 720)
    }
}

@MainActor
final class LabIntents: ObservableObject {
    struct Entry: Identifiable, Codable {
        let id: Int
        let kind: String
        let value: String?
        var questionResponse: ChatQuestionResponse? = nil

        var displayValue: String {
            guard let questionResponse else { return value ?? "" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(questionResponse) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }

    @Published private(set) var entries: [Entry] = []
    func record(_ kind: String, _ value: String) {
        guard entries.count < 100 else { return }
        entries.append(.init(id: entries.count, kind: kind, value: value))
    }
    func recordQuestionResponse(_ response: ChatQuestionResponse) {
        guard entries.count < 100 else { return }
        entries.append(.init(id: entries.count, kind: "question-response", value: nil, questionResponse: response))
    }
    func clear() { entries.removeAll() }
}

struct LabCodexQuestionContract: Decodable {
    let request: ChatQuestionRequest
    let response: ChatQuestionResponse

    static let shared: Self? = {
        guard let url = Bundle.main.url(forResource: "codex-question-v1", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let contract = try? JSONDecoder().decode(Self.self, from: bytes),
              contract.request.response(contract.response.values, turn: contract.response.turn) == contract.response else {
            return nil
        }
        return contract
    }()
}

private struct LabWindow: View {
    @StateObject private var intents = LabIntents()
    @State private var selection = PresentationLab.initialProfile?.scenario ?? PresentationScenario.catalog[0].id
    @State private var query = ""
    @State private var width = PresentationLab.initialProfile?.width ?? 340
    @State private var dark = PresentationLab.initialProfile?.dark ?? false
    @State private var edition: String?
    @State private var inspector = true
    @State private var replay: PresentationReplay?
    @State private var replayPosition = 0
    @State private var replayError: String?
    @State private var resetID = 0
    @State private var playback: Task<Void, Never>?
    @State private var speed = 1

    private var scenario: PresentationScenario {
        PresentationScenario.catalog.first { $0.id == selection } ?? PresentationScenario.catalog[0]
    }
    private var matches: [PresentationScenario] {
        PresentationScenario.catalog.filter {
            query.isEmpty || $0.id.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
        }
    }
    private var replayCommand: String {
        "scripts/aidlc-ui preview \(scenario.id) --width \(width) --theme \(dark ? "dark" : "light")"
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Buscar cenário", text: $query).textFieldStyle(.roundedBorder)
                List(matches, selection: Binding(get: { Optional(selection) }, set: { next in
                    if let next { selection = next }
                })) { item in
                    VStack(alignment: .leading) {
                        Text(item.title)
                        Text(item.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }.tag(item.id)
                }
                .listStyle(.sidebar)
            }
            .padding(10)
            .frame(minWidth: 165, idealWidth: 215, maxWidth: 225)
            VStack(spacing: 0) {
                ViewThatFits {
                    HStack { Text(scenario.title).font(.headline); Spacer(); profiles }
                    VStack(alignment: .leading, spacing: 6) { Text(scenario.title).font(.headline); profiles }
                }.padding(10)
                Divider()
                ScrollView([.horizontal, .vertical]) {
                    LabSurface(scenario: scenario, source: edition ?? scenario.source, dark: dark,
                               intents: intents, replay: replay)
                        .id(resetID)
                        .frame(width: CGFloat(width), alignment: .leading)
                        .padding(12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if scenario.id == "transcript.interrupted" { timeline }
            }.frame(minWidth: 335, maxWidth: .infinity)
            if inspector { inspection.frame(minWidth: 175, idealWidth: 255, maxWidth: 275) }
        }
        .frame(minWidth: 690, minHeight: 430)
        .onChange(of: selection) { _ in restore() }
        .onDisappear { stopPlayback() }
        .toolbar {
            ToolbarItem {
                Button { inspector.toggle() } label: { Label("Inspetor", systemImage: "sidebar.right") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }

    private var profiles: some View {
        HStack {
            Picker("Largura", selection: $width) {
                ForEach(scenario.widths, id: \.self) { Text("\($0) pt").tag($0) }
            }.fixedSize()
            Picker("Tema", selection: $dark) {
                Text("Claro").tag(false)
                Text("Escuro").tag(true)
            }.fixedSize()
        }
    }

    private var inspection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Inspetor").font(.headline)
            Text(scenario.id).font(.caption.monospaced()).textSelection(.enabled)
            if edition != nil { Text("Edição temporária").font(.caption).foregroundStyle(.secondary) }
            TextEditor(text: Binding(get: { edition ?? scenario.source }, set: { value in
                guard value.utf8.count <= 65_536 else { return }
                edition = value == scenario.source ? nil : value
            }))
            .font(.system(.caption, design: .monospaced))
            .frame(minHeight: 105)
            .disabled(scenario.id == "question.codex-fixture")
            .accessibilityLabel("Fonte sintética")
            HStack {
                Button("Restaurar", action: restore)
                Button("Limpar ações", action: intents.clear)
            }
            Divider()
            Text("Ações observadas").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(intents.entries) { entry in
                        Text(entry.kind).font(.caption.bold())
                            .accessibilityIdentifier("lab-intent-\(entry.id)-kind")
                        Text(entry.displayValue).font(.caption.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("lab-intent-\(entry.id)-value")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 80)
            Text(replayCommand).font(.caption.monospaced()).textSelection(.enabled)
                .accessibilityLabel("Comando de reprodução")
            Button("Registrar comando") { intents.record("copy-command", replayCommand) }
                .disabled(edition != nil)
        }.padding(12)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let replayError { Text(replayError).foregroundStyle(.red) }
            if let step = replay?.frames.last {
                Text("\(step.step) · \(step.connection) · \(step.writes) envio(s)").font(.caption)
            }
            HStack {
                Button("Voltar") { stopPlayback(); seek(replayPosition - 1) }.disabled(replayPosition == 0)
                Button("Avançar") { stopPlayback(); seek(replayPosition + 1) }
                    .disabled(replayPosition >= PresentationReplay.steps.count)
                Button(playback == nil ? "Reproduzir" : "Pausar") {
                    if playback == nil { play() } else { stopPlayback() }
                }
                Picker("Velocidade", selection: $speed) {
                    Text("1×").tag(1)
                    Text("2×").tag(2)
                    Text("4×").tag(4)
                }.fixedSize()
            }
        }.padding(10)
    }

    private func play() {
        if replayPosition >= PresentationReplay.steps.count { seek(0) }
        playback = Task { @MainActor in
            while replayPosition < PresentationReplay.steps.count {
                do { try await Task.sleep(for: .milliseconds(700 / speed)) } catch { return }
                guard !Task.isCancelled else { return }
                seek(replayPosition + 1)
                if replayError != nil { break }
            }
            playback = nil
        }
    }

    private func stopPlayback() {
        playback?.cancel()
        playback = nil
    }

    private func seek(_ position: Int) {
        do {
            replay = try PresentationReplay.run(to: position)
            replayPosition = position
            replayError = nil
        } catch {
            replayError = error.localizedDescription
        }
    }

    private func restore() {
        stopPlayback()
        edition = nil
        intents.clear()
        replay = nil
        replayPosition = 0
        replayError = nil
        resetID += 1
    }
}

struct LabSurface: View {
    let scenario: PresentationScenario
    let source: String
    let dark: Bool
    let intents: LabIntents
    var replay: PresentationReplay? = nil
    @State private var draft = ""
    @State private var input = ChatComposerInput()
    @State private var submitted = false
    @State private var collapsed = false

    private var colors: ChatColors { ChatColors(dark: dark) }
    private var imageArtifact: ChatArtifact {
        .init(id: scenario.id, path: "/synthetic/preview.png", mimeType: "image/png")
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colors.pane)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "pt_BR"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .environment(\.copyChatText, { intents.record("copy", $0) })
            .environment(\.loadChatImage, { artifact in
                guard artifact.id == "image.preview" else { return nil }
                return NSImage(size: NSSize(width: 220, height: 115), flipped: false) { frame in
                    NSColor.systemIndigo.setFill()
                    frame.fill()
                    NSColor.systemTeal.setFill()
                    NSBezierPath(ovalIn: frame.insetBy(dx: 55, dy: 24)).fill()
                    return true
                }
            })
            .environment(\.openURL, OpenURLAction { url in
                guard let link = ProjectDocumentLink(url),
                      let candidate = link.candidates(under: "/synthetic", canonicalAbsolutePath: nil).first else {
                    return .discarded
                }
                intents.record("open-document", candidate)
                return .handled
            })
            .onChange(of: source) { draft = $0 }
            .onAppear { if scenario.surface == .composer { draft = source } }
    }

    @ViewBuilder private var content: some View {
        switch scenario.surface {
        case .markdown:
            ChatMarkdownView(source: source, dark: dark, projectLinks: true).equatable()
        case .message:
            message(.init(role: .agent, text: source))
        case .activity:
            activity(failed: scenario.id.hasSuffix(".failed"))
        case .image:
            ChatImageCard(artifact: imageArtifact) { _ in intents.record("preview-image", scenario.id) }
        case .permission:
            let request = ConversationViewModel.PermissionRequest(
                request: "lab-permission", toolCall: .init(toolCallId: "lab", title: source),
                options: [.init(optionId: "allow", name: "Permitir uma vez", kind: "allow_once"),
                          .init(optionId: "reject", name: "Recusar", kind: "reject_once")], details: nil)
            ChatPermissionCard(request: request, pendingCount: 1, colors: colors,
                               submitting: submitted || scenario.id.hasSuffix(".duplicate")) { option in
                guard !submitted else { return }
                submitted = true
                intents.record("permission", option?.optionId ?? "cancel")
            }
        case .decision:
            ChatDecisionFrame(title: "Revisar requisitos", collapsed: $collapsed) {
                Text(source)
                Button("Abrir plano") { intents.record("open-review", "docs/requisitos.md") }
            }
        case .suggestion:
            VStack(alignment: .leading, spacing: 12) {
                ChatSuggestionRow(text: source, colors: colors, completesWithTab: false) {
                    draft = source
                    intents.record("insert-draft", source)
                }
                composer.onAppear { draft = "" }
            }
        case .composer:
            composer
        case .transcript:
            VStack(alignment: .leading, spacing: 12) {
                if let replay {
                    ForEach(replay.model.transcript.messages) { entry in
                        message(entry)
                        if let state = replay.model.transcript.activities[entry.id] {
                            ChatActivityRow(activity: state, colors: colors, images: [:], onPreview: { _ in },
                                            elapsedOverride: .seconds(1))
                        }
                    }
                } else {
                    message(.init(role: .user, text: "Mostre o resumo"))
                    activity(failed: scenario.id.hasSuffix(".interrupted"))
                    message(.init(role: .agent, text: source))
                }
            }
        case .question:
            if scenario.id == "question.write-unknown" || submitted {
                Text(submitted ? "Resposta registrada no Lab." : ChatQuestionReceipt.State.uncertain.title)
                    .font(AppTypography.metadata)
            } else if scenario.id == "question.codex-fixture" {
                if let question = LabCodexQuestionContract.shared?.request {
                    questionCard(question)
                } else {
                    Text("Contrato de integração indisponível.")
                }
            } else {
                let question = ChatQuestionRequest(version: 1, id: "lab-question", turn: "lab-turn", fields: [
                    .init(id: "format", header: "Formato", prompt: source,
                          options: [.init(label: "Relatório curto", description: "Resumo das decisões"),
                                    .init(label: "Relatório completo", description: "Decisões, detalhes e próximos passos")],
                          custom: true),
                    .init(id: "comment", header: "Observação", prompt: "Qual detalhe devemos incluir?", options: [],
                          custom: true, optional: true, hideWhenOtherSelectedFor: "format"),
                ], timeout: 120)
                questionCard(question)
            }
        case .toolApp:
            ChatToolAppHost(tool: .init(invocation: UUID(uuidString: "67cdd704-95b6-480d-861c-28378ecdd660")!,
                                        resourceURI: URL(string: "ui://presentation/result")!, html: Self.toolAppHTML,
                                        fallback: source), negotiated: scenario.id == "tool-app.inspect", inspect: {
                intents.record("tool-app-inspect", "synthetic")
                return "Prévia autorizada"
            })
        case .artifact:
            let preview: ChatProjectArtifactCard.Preview = collapsed ? .collapsed :
                (scenario.id == "artifact.revoked" ? .unavailable : .text(source))
            ChatProjectArtifactCard(path: "docs/mock.html", preview: preview,
                                    togglePreview: { collapsed.toggle() }) {
                if scenario.id != "artifact.revoked" { intents.record("open-document", "docs/mock.html") }
            }
        }
    }

    private func questionCard(_ question: ChatQuestionRequest) -> some View {
        ChatQuestionCard(question: question) { answers, action in
            guard !submitted, let response = question.response(answers, turn: question.turn, action: action) else { return }
            submitted = true
            intents.recordQuestionResponse(response)
        }
    }

    static let toolAppHTML = """
    <p id="result">Aguardando resultado</p>
    <button id="inspect">Consultar resultado</button>
    <script>
      const send = (method, params, id) => parent.postMessage({jsonrpc:'2.0', method, params, id}, '*');
      document.querySelector('#inspect').onclick = () => send('tools/call', {name:'inspect', arguments:{}}, 2);
      window.addEventListener('message', event => {
        if (event.source !== parent) return;
        if (event.data.id === 1) send('ui/notifications/initialized', {});
        const content = event.data.params?.content ?? event.data.result?.content;
        if (content?.[0]?.text) document.querySelector('#result').textContent = content[0].text;
      });
      send('ui/initialize', {protocolVersion:'2026-01-26', appInfo:{name:'Lab', version:'1'}, appCapabilities:{}}, 1);
    </script>
    """

    private var composer: some View {
        ChatComposer(placeholder: "Digite sua mensagem", text: $draft, send: {
            guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            intents.record("send-draft", draft)
        }, input: input)
        .padding(8)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 9))
    }

    private func message(_ message: ChatTranscript.Message) -> some View {
        ChatMessageRow(message: message, colors: colors, read: nil, stop: {},
                       onPreview: { _ in intents.record("preview-image", scenario.id) }, projectLinks: true)
    }

    private func activity(failed: Bool) -> some View {
        var activity = ChatActivity()
        activity.started = Date(timeIntervalSince1970: 42)
        activity.ended = Date(timeIntervalSince1970: 43)
        activity.state = failed ? .failed : .running
        activity.update(.init(toolCallId: "lab-tool", title: "Gerar relatório", status: failed ? "failed" : "in_progress",
                              output: source))
        return ChatActivityRow(activity: activity, colors: colors, images: [:], onPreview: { _ in },
                               elapsedOverride: .seconds(1))
    }
}
