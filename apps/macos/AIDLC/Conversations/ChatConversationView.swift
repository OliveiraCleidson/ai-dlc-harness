import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ChatColors {
    let dark: Bool
    var pane: Color { dark ? Color(white: 0.085) : Color(nsColor: .textBackgroundColor) }
    var surface: Color { dark ? Color(white: 0.119) : Color(white: 0.975) }
    var bubble: Color { dark ? Color(white: 0.145) : Color(white: 0.941) }
    var line: Color { .primary.opacity(dark ? 0.11 : 0.12) }
    static let width: CGFloat = 680
}

struct ChatConversationView: View {
    private var agent: SetupAgent? { session.agent }
    private var agentName: String { agent?.name ?? "agente" }
    @ObservedObject var session: ConversationViewModel
    let readReplies: Bool
    var voice: ElevenVoiceSettings?
    var decision: WorkflowDecision?
    var gate: WorkflowDecision.Gate?
    var openArtifact: ((String) -> Void)?
    var openDocumentLink: ((ProjectDocumentLink.Destination) -> Void)?
    var showsComposer = true
    var approvalBlocked = false
    var continueInNewConversation: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var voiceTurn = VoiceTurn()
    @State private var followsLatest = true
    @State private var speech = AVSpeechSynthesizer()
    @State private var choosingFile = false
    @State private var linkError: String?
    @State private var attachmentError: String?
    @State private var dismissedCommandDraft: String?
    @State private var selectedCommandID: String?
    @State private var dismissedReply: UUID?
    @State private var composerInput = ChatComposerInput()
    @StateObject private var imageViewer = ChatImageViewer()

    private let endID = "end-of-transcript"
    private var colors: ChatColors { ChatColors(dark: colorScheme == .dark) }

    var body: some View {
        let centersDecision = showsComposer && gate != nil && session.transcript.messages.isEmpty
        VStack(spacing: 0) {
            if let linkError {
                Label(linkError, systemImage: "exclamationmark.circle")
                    .font(AppTypography.detail).padding(8).textSelection(.enabled)
            }
            if centersDecision {
                Spacer(minLength: 0)
            } else {
                transcript.frame(maxHeight: .infinity)
            }
            if showsComposer {
                composerSurface
            } else if session.offersNewConversation || session.isRecovering {
                connectionFeedback.padding(.horizontal, 18).padding(.vertical, 8)
            }
            if centersDecision { Spacer(minLength: 0) }
        }
        .background(colors.pane)
        .onDisappear {
            imageViewer.close()
            voiceTurn.reset()
            speech.stopSpeaking(at: .immediate)
        }
        .onChange(of: voiceTurn.phase) { phase in
            if phase != .idle { speech.stopSpeaking(at: .immediate) }
        }
        .onChange(of: session.draft) { _ in
            dismissedCommandDraft = nil
            selectedCommandID = nil
        }
        .onChange(of: session.conversationID) { _ in
            linkError = nil
            dismissedCommandDraft = nil
            selectedCommandID = nil
            dismissedReply = nil
        }
        .onChange(of: matchingCommands.first?.id) { _ in
            guard let first = matchingCommands.first else { return }
            composerInput.announce("Comando sugerido: /\(first.name). \(first.description) Use Tab ou Enter para inserir.")
        }
        .onChange(of: session.permissions.first?.id) { _ in
            guard let request = session.permissions.first else { return }
            let title = request.toolCall.title ?? "ação do agente"
            composerInput.announce("Permissão solicitada: \(title)", priority: .high)
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.text]) { result in
            do {
                try session.attachTextFile(result.get())
                attachmentError = nil
            } catch {
                attachmentError = error.localizedDescription
            }
        }
    }

    private var composerSurface: some View {
        composer
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(maxWidth: ChatColors.width)
            .frame(maxWidth: .infinity)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let request = session.permissions.first {
                permissionCard(request)
            }
            if let gate, let decision, let openArtifact {
                WorkflowDecisionCard(gate: gate, decision: decision, session: session, openArtifact: openArtifact,
                                     approvalBlocked: approvalBlocked)
                    .id(gate.kind)
                if session.status != .ready || decision.busy {
                    connectionFeedback
                }
            } else {
                normalComposer
            }
        }
    }

    private var normalComposer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let voice, voice.hasKey, let agent {
                VoiceTurnControls(agent: agent, session: session, settings: voice, turn: voiceTurn)
            }
            if let attachmentError {
                Text(attachmentError).font(AppTypography.detail)
            }
            if !session.queue.isEmpty { queuedMessages }
            if !matchingCommands.isEmpty {
                commandSuggestions
            }

            VStack(alignment: .leading, spacing: 8) {
                if let attachment = session.attachment {
                    HStack(spacing: 5) {
                        Label(attachment.name, systemImage: "doc.text").lineLimit(1)
                        Button { session.removeAttachment() } label: {
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remover anexo")
                    }
                    .font(AppTypography.detail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(colors.bubble, in: RoundedRectangle(cornerRadius: 6))
                }

                ChatComposer(placeholder: session.commands.isEmpty ? "Pergunte a \(agentName)" : "Pergunte ou digite / para comandos",
                             text: Binding(get: { session.draft }, set: { session.updateDraft($0) }), send: send, input: composerInput,
                             suggestion: composerSuggestion,
                             dismissSuggestion: dismissSuggestion, moveSuggestion: moveCommand)
                    .padding(.horizontal, 3)
                    .padding(.top, 2)

                HStack(spacing: 7) {
                    Button { choosingFile = true } label: {
                        Image(systemName: "plus").frame(width: 23, height: 23)
                    }
                    .accessibilityLabel("Anexar arquivo de texto")
                    .help("Anexar arquivo de texto")
                    .disabled(session.status != .ready)

                    modePicker

                    Spacer(minLength: 4)
                    modelPicker

                    if let voice, voice.hasKey, voiceTurn.phase == .idle {
                        Button {
                            speech.stopSpeaking(at: .immediate)
                            voiceTurn.start(using: voice, session: session)
                        } label: {
                            Image(systemName: "mic").frame(width: 20, height: 25)
                        }
                        .disabled(session.status != .ready)
                        .accessibilityLabel("Falar")
                        .help("Falar")
                    }

                    primaryButton
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(9)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(colors.line).allowsHitTesting(false)
            }

            connectionFeedback
        }
    }

    @ViewBuilder private var connectionFeedback: some View {
        if statusText != nil || session.status == .closed {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) { sessionStatus }
                VStack(alignment: .leading, spacing: 5) { sessionStatus }
            }
            .padding(.horizontal, 3)
        }
    }

    @ViewBuilder
    private var sessionStatus: some View {
        let status = statusText
        if let status {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !session.permissions.isEmpty && !session.stopping {
                    Image(systemName: "shield").accessibilityHidden(true)
                } else if session.isRecovering || session.status == .opening ||
                            (session.status == .waiting && !session.stopping) || decision?.busy == true {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: session.stopping ? "stop.circle" : session.status == .ready ? "checkmark.circle" : "bolt.slash")
                        .accessibilityHidden(true)
                }
                if session.status == .waiting, let start = session.diagnostics.turnStartedAt, !session.stopping,
                   session.permissions.isEmpty {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        let seconds = max(0, Int(context.date.timeIntervalSince(start)))
                        Text("\(status) · \(seconds) s")
                            .monospacedDigit()
                            .accessibilityIdentifier("chat-session-status")
                    }
                } else {
                    Text(status).textSelection(.enabled).accessibilityIdentifier("chat-session-status")
                }
            }
            .font(AppTypography.detail)
            .foregroundStyle(AppTypography.secondaryText)
        }
        if session.status == .closed && !session.isRecovering {
            if session.canReconnect {
                let failedToOpen = session.diagnostics.failure != nil && session.diagnostics.openingDuration == nil
                let retryLabel = if session.showingSavedConversation && failedToOpen { "Tentar novamente" }
                    else if session.transcript.resumeID == nil { "Reconectar" }
                    else { "Retomar" }
                Button(retryLabel) { session.reconnect() }
                    .buttonStyle(.link)
                    .font(AppTypography.detail)
            }
            if let continueInNewConversation, session.offersNewConversation {
                Button("Continuar em nova conversa", action: continueInNewConversation)
                    .buttonStyle(.link)
                    .font(AppTypography.detail)
            } else if session.target?.project == nil, session.offersNewConversation, gate == nil {
                Button("Abrir nova sessão") { session.reconnectWithoutContext() }
                    .buttonStyle(.link)
                    .font(AppTypography.detail)
            }
        }
    }

    private var statusText: String? {
        if decision?.busy == true && session.status == .ready { return "Registrando decisão…" }
        return session.activityLabel
    }

    private var queuedMessages: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(session.queue) { pending in
                HStack {
                    Label(String(pending.text.prefix(110)), systemImage: "clock")
                        .lineLimit(1)
                    Spacer()
                    Button { session.removeQueued(pending.id) } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Remover da fila")
                    .buttonStyle(.plain)
                }
            }
            if session.status == .ready {
                Button("Enviar a próxima mensagem") { session.sendNextQueued() }
                    .buttonStyle(.link)
            }
        }
        .padding(8)
        .font(AppTypography.detail)
        .foregroundStyle(.secondary)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private var matchingCommands: [ConversationViewModel.SlashCommand] {
        let draft = session.draft
        guard gate == nil, session.status == .ready, session.permissions.isEmpty, draft != dismissedCommandDraft,
              draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let query = draft.dropFirst()
        return Array(session.commands.filter { query.isEmpty || $0.name.hasPrefix(query) }.prefix(5))
    }

    private var selectedCommand: ConversationViewModel.SlashCommand? {
        let commands = matchingCommands
        return commands.first { $0.id == selectedCommandID } ?? commands.first
    }

    private func composerSuggestion() -> ChatComposer.Suggestion? {
        if let selectedCommand {
            return .init(text: "/\(selectedCommand.name) ", acceptsReturn: true)
        }
        guard followsLatest else { return nil }
        return replySuggestions.first?.completion.map { .init(text: $0, acceptsReturn: false) }
    }

    private func moveCommand(_ offset: Int) -> String? {
        let commands = matchingCommands
        guard commands.count > 1, let selectedCommand,
              let selected = commands.firstIndex(where: { $0.id == selectedCommand.id }) else { return nil }
        let position = (selected + offset + commands.count) % commands.count
        let command = commands[position]
        selectedCommandID = command.id
        return "\(position + 1) de \(commands.count). /\(command.name). \(command.description)"
    }

    private var replySuggestions: [(id: UUID, text: String, completion: String?)] {
        guard showsComposer, gate == nil, session.status == .ready, session.attachment == nil,
              session.queue.isEmpty, session.permissions.isEmpty, voiceTurn.phase == .idle,
              let target = session.target?.project, !target.observer,
              let turn = session.completedTurn, turn.id != dismissedReply, !turn.cancelled, !turn.failed,
              !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let draft = session.draft
        return session.suggestions.compactMap { text in
            if draft.isEmpty { return (turn.id, text, nil) }
            guard draft.count >= 2, let prefix = text.range(of: draft, options: [.anchored, .caseInsensitive]),
                  prefix.upperBound != text.endIndex else { return nil }
            return (turn.id, text, draft + text[prefix.upperBound...])
        }
    }

    private func dismissSuggestion() -> Bool {
        if !matchingCommands.isEmpty {
            dismissedCommandDraft = session.draft
            return true
        }
        guard followsLatest, let replySuggestion = replySuggestions.first else { return false }
        dismissedReply = replySuggestion.id
        return true
    }

    private func suggestedReply(_ text: String) -> some View {
        Button {
            guard let replySuggestion = replySuggestions.first(where: { $0.text == text }) else { return }
            composerInput.accept(replySuggestion.completion ?? text, extending: session.draft)
        } label: {
            HStack(spacing: 8) {
                Label(text, systemImage: "arrow.turn.down.right")
                    .lineLimit(2)
                Spacer(minLength: 4)
                let completesWithTab = followsLatest && replySuggestions.first?.text == text &&
                    replySuggestions.first?.completion != nil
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

    private var commandSuggestions: some View {
        VStack(alignment: .leading, spacing: 6) {
            let selectedID = selectedCommand?.id
            ForEach(matchingCommands) { command in
                let selected = command.id == selectedID
                Button {
                    guard matchingCommands.contains(where: { $0.id == command.id }) else { return }
                    composerInput.accept("/\(command.name) ", extending: session.draft)
                } label: {
                    HStack {
                        Text("/\(command.name)").fontWeight(.medium).layoutPriority(1)
                        Text(command.description).foregroundStyle(AppTypography.secondaryText).lineLimit(2)
                        Spacer(minLength: 4)
                        Text("Tab").foregroundStyle(AppTypography.secondaryText)
                            .opacity(selected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(selected: selected))
                .accessibilityLabel("/\(command.name)")
                .accessibilityHint(command.description)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("chat-command-\(command.name)")
            }
        }
        .padding(9)
        .font(AppTypography.detail)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var modePicker: some View {
        if let mode = session.controls.first(where: { $0.category == "mode" }) {
            Menu {
                agentChoices(mode)
            } label: {
                Label(mode.currentName, systemImage: "shield")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 116)
            .font(AppTypography.detail)
            .disabled(session.status != .ready)
            .accessibilityLabel("Modo do agente")
            .help(mode.currentName)
        } else {
            Image(systemName: "shield")
                .help("Pedidos de permissão aparecem na conversa")
                .accessibilityLabel("Permissões")
                .font(AppTypography.detail)
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        let effort = session.controls.first { $0.category == "thought_level" }
        if session.models.count > 1 || effort != nil {
            Menu {
                ForEach(session.models) { model in
                    Button {
                        session.selectModel(model.value)
                    } label: {
                        if model.value == session.modelValue {
                            Label(model.name, systemImage: "checkmark")
                        } else {
                            Text(model.name)
                        }
                    }
                }
                if let effort {
                    Menu(effort.name.isEmpty ? "Esforço" : effort.name) {
                        agentChoices(effort)
                    }
                }
            } label: {
                Text(session.modelName ?? "Modelo padrão").lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .frame(maxWidth: 140)
            .disabled(session.status != .ready)
            .accessibilityLabel("Modelo da conversa")
            .help(session.modelName ?? "Modelo padrão")
            .font(AppTypography.detail)
        } else {
            Text(session.modelName ?? "Modelo padrão")
                .lineLimit(1)
                .font(AppTypography.detail)
        }
    }

    @ViewBuilder
    private func agentChoices(_ control: ConversationViewModel.Control) -> some View {
        ForEach(control.choices) { choice in
            Button {
                session.select(control, value: choice.value)
            } label: {
                if choice.value == control.currentValue {
                    Label(choice.name, systemImage: "checkmark")
                } else {
                    Text(choice.name)
                }
            }
        }
    }

    private var primaryButton: some View {
        let working = session.transcript.hasActiveTurn
        let label = working ? "Parar resposta" : "Enviar"
        return Button {
            if working { session.cancelTurn() } else { send() }
        } label: {
            Image(systemName: working ? "stop.fill" : "arrow.up")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(working || sendEnabled ? 0.19 : 0.09), in: Circle())
        }
        .foregroundStyle(working || sendEnabled ? Color.primary : .secondary)
        .disabled(working ? session.stopping : !sendEnabled)
        .accessibilityLabel(label)
        .accessibilityValue(session.status == .ready ? "Conversa pronta" : "")
        .help(label)
    }

    private func permissionCard(_ request: ConversationViewModel.PermissionRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Permitir esta ação?", systemImage: "shield")
                    .font(AppTypography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                if session.permissions.count > 1 {
                    Spacer()
                    Text("\(session.permissions.count) solicitações pendentes")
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
            Button(option.name) { session.answer(request, option: option) }
                .accessibilityIdentifier("chat-permission-\(option.kind)")
        }
        if !broader.isEmpty {
            Menu("Pedidos futuros…") {
                ForEach(broader) { option in
                    Button(option.name) { session.answer(request, option: option) }
                        .accessibilityIdentifier("chat-permission-\(option.kind)")
                }
            }
            .help("Responde a este pedido. O agente pode aplicar a mesma decisão a pedidos futuros.")
        }
        Button("Cancelar pedido") { session.answer(request, option: nil) }
    }

    private var transcript: some View {
        let replies = matchingCommands.isEmpty ? replySuggestions : []
        return GeometryReader { geometry in
            ScrollViewReader { scroll in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(session.transcript.messages) { message in
                            VStack(alignment: .leading, spacing: 9) {
                                ChatMessageRow(message: message, colors: colors, read: readAction,
                                               stop: { speech.stopSpeaking(at: .immediate) },
                                               onPreview: imageViewer.show, projectLinks: openArtifact != nil)
                                if let activity = session.transcript.activities[message.id] {
                                    ChatActivityRow(activity: activity, colors: colors,
                                                    compact: session.connection?.transport == .codexAppServer,
                                                    images: session.transcript.activeImages(for: message.id),
                                                    onPreview: imageViewer.show)
                                }
                            }
                        }
                        if !replies.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(replies, id: \.text) { suggestion in
                                    suggestedReply(suggestion.text)
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id(endID)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .frame(maxWidth: ChatColors.width)
                    .frame(maxWidth: .infinity)
                    .background(ChatScrollObserver(followsLatest: $followsLatest))
                }
                .accessibilityIdentifier("chat-transcript")
                .environment(\.openURL, OpenURLAction { url in
                    guard let link = ProjectDocumentLink(url) else { return .systemAction }
                    guard let root = session.target?.project?.project.path ?? decision?.project.path,
                          let destination = link.resolve(in: root) else {
                        linkError = "Referência não encontrada no projeto: \(link.path)"
                        return .handled
                    }
                    linkError = nil
                    if let openDocumentLink { openDocumentLink(destination) }
                    else { openArtifact?(destination.path) }
                    return .handled
                })
                .onAppear { scroll.scrollTo(endID, anchor: .bottom) }
                .onChange(of: geometry.size) { _ in
                    if followsLatest { scroll.scrollTo(endID, anchor: .bottom) }
                }
                .onChange(of: session.transcript.revision) { _ in
                    if followsLatest { scroll.scrollTo(endID, anchor: .bottom) }
                }
                .onChange(of: replies.map(\.text)) { _ in
                    if followsLatest { scroll.scrollTo(endID, anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !followsLatest && !session.transcript.messages.isEmpty {
                        Button {
                            followsLatest = true
                            scroll.scrollTo(endID, anchor: .bottom)
                        } label: {
                            Label("Ir para o fim", systemImage: "arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .padding(.bottom, 5)
                    }
                }
            }
        }
        .background(colors.pane)
    }

    private var sendEnabled: Bool {
        session.status == .ready && voiceTurn.phase == .idle &&
            (!session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.attachment != nil)
    }

    private func send() {
        let canQueue = session.transcript.hasActiveTurn && !session.stopping &&
            voiceTurn.phase == .idle
        guard (sendEnabled || canQueue), session.sendDraft() != nil else { return }
        followsLatest = true
    }

    private var readAction: ((String) -> Void)? {
        guard readReplies, session.status != .waiting, voiceTurn.phase == .idle else { return nil }
        return read
    }

    private func read(_ text: String) {
        speech.stopSpeaking(at: .immediate)
        speech.speak(AVSpeechUtterance(string: text))
    }
}

private struct ChatMessageRow: View {
    let message: ChatTranscript.Message
    let colors: ChatColors
    let read: ((String) -> Void)?
    let stop: () -> Void
    let onPreview: (NSImage) -> Void
    var projectLinks = false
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
                copyButton("Copiar mensagem")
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
                        if let read {
                            Button { read(message.text) } label: { Image(systemName: "speaker.wave.2") }
                                .help("Ouvir resposta")
                                .accessibilityLabel("Ouvir resposta")
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            Button(action: stop) { Image(systemName: "stop.fill") }
                                .help("Parar áudio")
                                .accessibilityLabel("Parar áudio")
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .opacity(hovering || focused ? 1 : 0)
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

    private func copyButton(_ label: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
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

private struct ChatImageCard: View {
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
            guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
            let cache = support.appendingPathComponent("AI DLC/artifacts").resolvingSymlinksInPath()
            let file = URL(fileURLWithPath: artifact.path).resolvingSymlinksInPath()
            guard file.deletingLastPathComponent().path == cache.path,
                  file.deletingPathExtension().lastPathComponent == artifact.id,
                  let preview = NSImage(contentsOf: file), preview.isValid else { return }
            image = preview
        }
    }
}

private struct ChatActivityRow: View {
    let activity: ChatActivity
    let colors: ChatColors
    let compact: Bool
    let images: [String: [ChatArtifact]]
    let onPreview: (NSImage) -> Void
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
        VStack(alignment: .leading, spacing: 6) {
            let entries = activity.entries
            if compact {
                let live = activity.state == .running
                if entries.isEmpty || (live && entries.count <= 3) {
                    statusLabel
                } else {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 6) {
                            statusLabel
                            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chat-activity-details")
                    .help(expanded ? "Recolher atividade" : "Ver atividade")
                }
                let visible = entries.enumerated().compactMap { index, entry -> ChatActivity.Entry? in
                    if expanded || (live && index >= entries.count - 3) { return entry }
                    if case .tool(let tool) = entry, tool.needsAttention || images[tool.id] != nil { return entry }
                    return nil
                }
                if !visible.isEmpty {
                    timeline(visible)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Capsule().fill(colors.line).frame(width: 2) }
                }
            } else {
                if entries.isEmpty || activity.state == .running {
                    statusLabel
                    if !entries.isEmpty { timeline(entries) }
                } else {
                    DisclosureGroup(isExpanded: $expanded) {
                        timeline(entries).padding(.top, 5)
                    } label: {
                        Text(title)
                    }
                }
                Rectangle().fill(colors.line).frame(height: 1)
            }
        }
        .font(AppTypography.detail)
        .foregroundStyle(.secondary)
    }

    private var statusLabel: some View {
        HStack(spacing: 6) {
            if activity.state == .running { ProgressView().controlSize(.small) }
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

struct ChatMarkdownView: View, Equatable {
    let source: String
    let dark: Bool
    var projectLinks = false
    var projectDirectory = ""
    var projectDocument: String? = nil
    var hideHTMLComments = false

    var body: some View {
        let blocks = ChatMarkdown.blocks(in: source, projectLinks: projectLinks, projectDirectory: projectDirectory,
                                         projectDocument: projectDocument, hideHTMLComments: hideHTMLComments)
        let anchors = projectDocument == nil ? [:] : ChatMarkdown.headingAnchors(in: blocks)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let text, let prefix, let heading, let quoted):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if let prefix {
                            Text(prefix)
                                .foregroundStyle(.secondary)
                        }
                        Text(text)
                            .font(heading.map(AppTypography.markdownHeading) ?? AppTypography.body)
                            .lineSpacing(AppTypography.readingLineSpacing)
                            .accessibilityAddTraits(heading == nil ? [] : .isHeader)
                            .textSelection(.enabled)
                    }
                    .font(AppTypography.body)
                    .padding(.leading, prefix == nil && !quoted ? 0 : 12)
                    .padding(.top, heading != nil && index > 0 ? 5 : 0)
                    .overlay(alignment: .leading) {
                        if quoted { Capsule().fill(.secondary.opacity(0.55)).frame(width: 2) }
                    }
                    .id(anchors[index] ?? "block:\(index)")
                case .code(let code, let language):
                    codeBlock(code, language: language)
                }
            }
        }
    }

    private func codeBlock(_ code: String, language: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Código")
                    .font(AppTypography.label)
                    .foregroundStyle(AppTypography.secondaryText)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: {
                    Label("Copiar código", systemImage: "doc.on.doc")
                        .font(AppTypography.detail)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            Divider()
            ScrollView(.horizontal) {
                Text(CodeHighlight.text(code, language: language, dark: dark))
                    .font(AppTypography.code)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(11)
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
    }
}

enum CodeHighlight {
    static func text(_ code: String, language: String?, dark: Bool) -> AttributedString {
        var result = AttributedString()
        for token in ChatMarkdown.tokens(in: code, language: language) {
            var part = AttributedString(token.text)
            switch token.tone {
            case .plain: break
            case .comment: part.foregroundColor = AppTypography.secondaryText
            case .literal:
                part.foregroundColor = dark ? Color(red: 0.45, green: 0.85, blue: 0.78)
                    : Color(red: 0.00, green: 0.34, blue: 0.35)
            case .keyword:
                part.foregroundColor = dark ? Color(red: 0.79, green: 0.69, blue: 0.98)
                    : Color(red: 0.38, green: 0.19, blue: 0.60)
            }
            result.append(part)
        }
        return result
    }
}
