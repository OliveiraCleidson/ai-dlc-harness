import AppKit
import SwiftUI

struct ChatColors {
    let dark: Bool
    var pane: Color { dark ? Color(white: 0.085) : Color(nsColor: .textBackgroundColor) }
    var surface: Color { dark ? Color(white: 0.119) : Color(white: 0.975) }
    var bubble: Color { dark ? Color(white: 0.145) : Color(white: 0.941) }
    var line: Color { .primary.opacity(dark ? 0.11 : 0.12) }
    static let width: CGFloat = 680
}

struct ChatMessageRow: View {
    @Environment(\.copyChatText) private var copyChatText
    let message: ChatTranscript.Message
    let colors: ChatColors
    let read: ((String) -> Void)?
    let stop: () -> Void
    let onPreview: (NSImage) -> Void
    var projectLinks = false
    var reply: (() -> Void)?
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 2) {
                Text(message.text)
                    .font(AppTypography.body)
                    .lineSpacing(AppTypography.readingLineSpacing)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(colors.bubble, in: RoundedRectangle(cornerRadius: 11))
                HStack(spacing: 8) {
                    copyButton("Copiar mensagem")
                    replyButton
                }
                .opacity(hovering || focused ? 1 : 0)
            }
            .frame(maxWidth: 520, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .onHover { hovering = $0 }

        case .agent:
            VStack(alignment: .leading, spacing: 6) {
                if !message.text.isEmpty {
                    ChatMarkdownView(source: message.text, dark: colors.dark, projectLinks: projectLinks).equatable()
                }
                ForEach(message.artifacts ?? []) { artifact in
                    ChatImageCard(artifact: artifact, onPreview: onPreview)
                }
                if !message.text.isEmpty {
                    HStack(spacing: 8) {
                        copyButton("Copiar resposta")
                            .opacity(hovering || focused ? 1 : 0)
                        replyButton
                        if let read {
                            Button { read(message.text) } label: { Image(systemName: "speaker.wave.2") }
                                .help("Ouvir resposta")
                                .accessibilityLabel("Ouvir resposta")
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .opacity(hovering || focused ? 1 : 0)
                            Button(action: stop) { Image(systemName: "stop.fill") }
                                .help("Parar áudio")
                                .accessibilityLabel("Parar áudio")
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .opacity(hovering || focused ? 1 : 0)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hovering = $0 }

        case .status:
            Label(message.text, systemImage: "info.circle")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder private var replyButton: some View {
        if let reply {
            Button(action: reply) { Image(systemName: "arrowshape.turn.up.left").font(AppTypography.metadata) }
                .buttonStyle(.plain)
                .focused($focused)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Responder")
                .accessibilityIdentifier("chat-quote-\(message.id.uuidString)")
                .help("Citar no rascunho")
        }
    }

    private func copyButton(_ label: String) -> some View {
        Button {
            copyChatText(message.text)
        } label: {
            Image(systemName: "doc.on.doc").font(AppTypography.metadata)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .focused($focused)
        .accessibilityLabel(label)
        .help(label)
    }
}

@MainActor
final class ChatImageViewer: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: NSPanel?

    func show(_ image: NSImage) {
        show(image, title: "Imagem gerada", imageLabel: "Imagem gerada ampliada")
    }

    func show(_ image: NSImage, title: String, imageLabel: String) {
        let parent = panel?.parent ?? NSApp.keyWindow ?? NSApp.mainWindow
        guard let visibleFrame = (parent?.screen ?? NSScreen.main)?.visibleFrame else { return }
        close()

        let size = CGSize(width: visibleFrame.width * 0.92, height: visibleFrame.height * 0.92)
        let frame = CGRect(x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2,
                           width: size.width, height: size.height)
        let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                             backing: .buffered, defer: true)
        window.title = title
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.contentMinSize = CGSize(width: 240, height: 180)
        window.contentView = NSHostingView(rootView: VStack(alignment: .trailing, spacing: 8) {
            Button("Fechar") { [weak window] in window?.performClose(nil) }
                .keyboardShortcut(.cancelAction)
            Image(nsImage: image).resizable().scaledToFit()
                .accessibilityLabel(imageLabel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(12))
        window.setFrame(frame, display: false)
        window.delegate = self
        panel = window
        parent?.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        panel.parent?.removeChildWindow(panel)
        self.panel = nil
    }
}

private struct ChatImageLoaderKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (ChatArtifact) -> NSImage? = { _ in nil }
}

extension EnvironmentValues {
    var loadChatImage: @MainActor @Sendable (ChatArtifact) -> NSImage? {
        get { self[ChatImageLoaderKey.self] }
        set { self[ChatImageLoaderKey.self] = newValue }
    }
}

struct ChatImageCard: View {
    @Environment(\.loadChatImage) private var loadChatImage
    let artifact: ChatArtifact
    var inActivity = false
    let onPreview: (NSImage) -> Void
    @State private var image: NSImage?
    @State private var loaded = false

    var body: some View {
        Group {
            if let image {
                Button {
                    onPreview(image)
                } label: {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: inActivity ? 200 : 410, maxHeight: inActivity ? 135 : 300)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Abrir imagem gerada")
                .accessibilityIdentifier(inActivity ? "chat-artifact-operation-open" : "chat-artifact-open")
                .help("Ampliar imagem")
            } else if loaded {
                Label("Imagem indisponível", systemImage: "photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: artifact.id) {
            loaded = true
            image = loadChatImage(artifact)
        }
    }
}

@MainActor
func loadCachedChatImage(_ artifact: ChatArtifact) -> NSImage? {
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
    let cache = support.appendingPathComponent("AI DLC/artifacts").resolvingSymlinksInPath()
    let file = URL(fileURLWithPath: artifact.path).resolvingSymlinksInPath()
    guard file.deletingLastPathComponent().path == cache.path,
          file.deletingPathExtension().lastPathComponent == artifact.id,
          let preview = NSImage(contentsOf: file), preview.isValid else { return nil }
    return preview
}

struct ChatActivityRow: View {
    let activity: ChatActivity
    let colors: ChatColors
    let images: [String: [ChatArtifact]]
    let onPreview: (NSImage) -> Void
    var elapsedOverride: Duration?
    @State private var expanded = false

    private var title: String {
        let seconds = Int(max(0, (activity.ended ?? activity.started).timeIntervalSince(activity.started)).rounded())
        switch activity.state {
        case .running: return "Trabalhando…"
        case .completed: return "Trabalhou por \(seconds) s"
        case .cancelled: return "Turno interrompido"
        case .interrupted: return "Sessão interrompida"
        case .failed: return "Turno com erro"
        }
    }

    var body: some View {
        let entries = activity.entries
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if entries.isEmpty {
                    statusTitle
                } else {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                                .accessibilityHidden(true)
                            statusTitle
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chat-activity-details")
                    .accessibilityValue(expanded ? "Expandida" : "Recolhida")
                    .help(expanded ? "Recolher atividade" : "Ver atividade")
                }
                if activity.state == .running {
                    Group {
                        if let elapsedOverride {
                            Text(elapsedOverride.formatted(.time(pattern: .minuteSecond)))
                        } else {
                            Text(activity.started, style: .timer)
                        }
                    }
                        .monospacedDigit()
                        .accessibilityIdentifier("chat-activity-elapsed")
                        .accessibilityLabel("Tempo de trabalho")
                }
                if !expanded && activity.tools.contains(where: \.needsAttention) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Há comandos que precisam de atenção")
                }
            }
            if expanded && !entries.isEmpty {
                timeline(entries)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(colors.line).frame(width: 2) }
            }
        }
        .font(AppTypography.detail)
        .foregroundStyle(.secondary)
    }

    private var statusTitle: some View {
        HStack(spacing: 6) {
            if activity.state == .running { ProgressView().controlSize(.small).accessibilityHidden(true) }
            Text(title).monospacedDigit()
        }
    }

    private func timeline(_ entries: [ChatActivity.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(entries) { entry in
                switch entry {
                case .comment(let note):
                    Label(note.text, systemImage: "text.bubble").textSelection(.enabled)
                case .tool(let tool):
                    ChatToolRow(tool: tool, status: tool.displayStatus(in: activity.state))
                    ForEach(images[tool.id] ?? []) { artifact in
                        ChatImageCard(artifact: artifact, inActivity: true, onPreview: onPreview)
                    }
                }
            }
        }
    }
}

private struct ChatToolRow: View {
    let tool: ChatTool
    let status: ChatTool.Status
    @State private var expanded = false

    private var indicator: (symbol: String, text: String) {
        switch status {
        case .pending: ("circle.dotted", "Pendente")
        case .inProgress: ("circle.dotted", "Em andamento")
        case .completed: ("checkmark.circle", "Concluído")
        case .failed: ("exclamationmark.circle", "Falhou")
        case .interrupted: ("exclamationmark.circle", "Interrompido")
        case .previewUnavailable: ("exclamationmark.circle", "Prévia indisponível")
        case .cancelled: ("stop.circle", "Cancelado")
        case .unconfirmed: ("questionmark.circle", "Conclusão não confirmada")
        }
    }

    var body: some View {
        let contents = tool.content ?? []
        if !contents.isEmpty || tool.output?.isEmpty == false {
            VStack(alignment: .leading, spacing: 5) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        label
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat-tool-\(tool.id)")
                .accessibilityValue(indicator.text)
                .help(expanded ? "Recolher detalhes" : "Ver detalhes")
                if expanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(contents.indices, id: \.self) { index in
                            let output = contents[index]
                            if let text = output.content?.text {
                                Text(text).font(AppTypography.code).textSelection(.enabled)
                            }
                            if output.type == "diff" {
                                if let path = output.path { Text(path).font(AppTypography.label) }
                                diff(output.oldText, prefix: "−", tint: .red)
                                diff(output.newText, prefix: "+", tint: .green)
                            }
                        }
                        if let output = tool.output, !output.isEmpty {
                            Text("Saída").font(AppTypography.label)
                            Text(output).font(AppTypography.code).lineSpacing(3).textSelection(.enabled)
                        }
                    }
                    .padding(.leading, 17)
                }
            }
        } else {
            label.accessibilityValue(indicator.text)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(tool.title ?? tool.id, systemImage: indicator.symbol)
            if status == .unconfirmed {
                Text(indicator.text)
                    .font(AppTypography.metadata)
                    .accessibilityHidden(true)
            }
        }
    }

    private func diff(_ text: String?, prefix: String, tint: Color) -> some View {
        Group {
            if let text, !text.isEmpty {
                Text(text.split(separator: "\n", omittingEmptySubsequences: false).map { "\(prefix) \($0)" }.joined(separator: "\n"))
                    .font(AppTypography.code)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(5)
                    .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}


struct ChatSuggestionRow: View {
    let text: String
    let colors: ChatColors
    let completesWithTab: Bool
    let insert: () -> Void

    var body: some View {
        Button {
            insert()
        } label: {
            HStack(spacing: 8) {
                Label(text, systemImage: "arrow.turn.down.right")
                    .lineLimit(2)
                Spacer(minLength: 4)
                Text(completesWithTab ? "Tab" : "Inserir")
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WorkspaceButtonStyle())
        .font(AppTypography.detail)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("Sugestão de próxima mensagem: \(text)")
        .accessibilityHint("Insere um rascunho editável.")
        .accessibilityIdentifier("chat-reply-suggestion")
        .help("Clique para inserir. Ao digitar o início do texto, Tab completa a sugestão. Esc para dispensar.")
    }


}
struct ChatPermissionCard: View {
    let request: ConversationViewModel.PermissionRequest
    let pendingCount: Int
    let colors: ChatColors
    var submitting = false
    let answer: (ConversationViewModel.PermissionRequest.Option?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Permitir esta ação?", systemImage: "shield")
                    .font(AppTypography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                if pendingCount > 1 {
                    Spacer()
                    Text("\(pendingCount) solicitações pendentes")
                        .font(AppTypography.metadata)
                        .foregroundStyle(AppTypography.secondaryText)
                }
            }
            Text(request.toolCall.title ?? request.toolCall.id)
                .font(AppTypography.detail)
                .textSelection(.enabled)
            if let details = request.details ?? request.toolCall.content?.compactMap({ $0.content?.text }).first {
                ScrollView {
                    Text(details)
                        .font(AppTypography.code)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { permissionOptions(request) }
                VStack(alignment: .leading, spacing: 5) { permissionOptions(request) }
            }
            .controlSize(.small)
        }
        .disabled(submitting)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(colors.line).allowsHitTesting(false) }
    }

    @ViewBuilder
    private func permissionOptions(_ request: ConversationViewModel.PermissionRequest) -> some View {
        let broaderKinds = ["allow_always", "reject_always"]
        let broader = request.options.filter { broaderKinds.contains($0.kind) }
        ForEach(request.options.filter { !broaderKinds.contains($0.kind) }) { option in
            Button(option.name) { answer(option) }
                .accessibilityIdentifier("chat-permission-\(option.kind)")
        }
        if !broader.isEmpty {
            Menu("Pedidos futuros…") {
                ForEach(broader) { option in
                    Button(option.name) { answer(option) }
                        .accessibilityIdentifier("chat-permission-\(option.kind)")
                }
            }
            .help("Responde a este pedido. O agente pode aplicar a mesma decisão a pedidos futuros.")
        }
        Button("Cancelar pedido") { answer(nil) }
    }
}

struct ChatDecisionFrame<Content: View>: View {
    let title: String
    @Binding var collapsed: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(AppTypography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(collapsed ? "Expandir" : "Recolher") { collapsed.toggle() }
                    .buttonStyle(.link)
            }
            if !collapsed { content() }
        }
        .font(AppTypography.detail)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ChatProjectArtifactCard: View {
    enum Preview: Equatable {
        case collapsed, loading, text(String), unavailable
    }

    let path: String
    let preview: Preview
    let togglePreview: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label((path as NSString).lastPathComponent, systemImage: "doc.text")
                .font(AppTypography.label)
            Text(path)
                .font(AppTypography.metadata)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Button(preview == .collapsed ? "Prévia" : "Recolher prévia", action: togglePreview)
                    .accessibilityIdentifier("chat-project-artifact-preview")
                Button("Abrir artefato", action: open)
                    .accessibilityIdentifier("chat-project-artifact-open")
            }
            switch preview {
            case .collapsed: EmptyView()
            case .loading: ProgressView("Carregando prévia…").controlSize(.small)
            case .text(let text):
                ScrollView(.vertical) {
                    Text(text).font(AppTypography.code).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 110)
            case .unavailable:
                Label("Prévia indisponível", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(AppTypography.detail)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
    }
}
