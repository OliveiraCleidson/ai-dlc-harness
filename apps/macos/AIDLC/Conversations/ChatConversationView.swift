import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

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
    var openConsultation: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var voiceTurn = VoiceTurn()
    @State private var followsLatest = true
    @State private var speech = AVSpeechSynthesizer()
    @State private var choosingFile = false
    @State private var pickingImage = false
    @State private var linkError: String?
    @State private var attachmentError: String?
    @State private var dismissedCommandDraft: String?
    @State private var selectedCommandID: String?
    @State private var dismissedReply: UUID?
    @State private var composerInput = ChatComposerInput()
    @State private var editorSelection = NSRange(location: 0, length: 0)
    @State private var mentionResults: [ProjectDocuments.Entry] = []
    @State private var completedSearch: MentionSearch?
    @State private var recallIndex: Int?
    @State private var recalledText: String?
    @State private var editingQueue = false
    @State private var editingItem: UUID?
    @State private var editedText = ""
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
        .onChange(of: session.draft) { value in
            dismissedCommandDraft = nil
            selectedCommandID = nil
            if recalledText != value { recallIndex = nil; recalledText = nil }
        }
        .onChange(of: session.conversationID) { _ in
            linkError = nil
            dismissedCommandDraft = nil
            selectedCommandID = nil
            dismissedReply = nil
            editorSelection = NSRange(location: session.draft.utf16.count, length: 0)
            completedSearch = nil
            recallIndex = nil
            recalledText = nil
        }
        .onChange(of: matchingCommands.first?.id) { _ in
            guard let first = matchingCommands.first else { return }
            composerInput.announce("Sugestão: \(first.name). \(first.description) Use Tab ou Enter para inserir.")
        }
        .onChange(of: session.permissions.first?.id) { _ in
            guard let request = session.permissions.first else { return }
            let title = request.toolCall.title ?? "ação do agente"
            composerInput.announce("Permissão solicitada: \(title)", priority: .high)
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: pickingImage ? [.png, .jpeg] : [.text]) { result in
            let image = pickingImage
            Task {
                do {
                    if image { try await session.attachImage(result.get()) }
                    else { try session.attachTextFile(result.get()) }
                    attachmentError = nil
                } catch { attachmentError = error.localizedDescription }
            }
        }
        .task(id: mentionSearch) { await searchMentions() }
        .alert("Editar mensagem", isPresented: $editingQueue) {
            TextField("Mensagem", text: $editedText)
            Button("Salvar") { if let editingItem { session.editQueued(editingItem, text: editedText) } }
            Button("Cancelar", role: .cancel) {}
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
                HStack {
                    Text("O envio do fluxo aguarda a revisão atual.").font(AppTypography.detail).foregroundStyle(.secondary)
                    Spacer()
                    if let openConsultation { Button("Abrir consulta", action: openConsultation).buttonStyle(.link) }
                }
            }
            normalComposer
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
            if let feedback = session.composerFeedback {
                Text(feedback).font(AppTypography.detail).accessibilityIdentifier("chat-composer-feedback")
            }
            if !session.queue.isEmpty { queuedMessages }
            if !matchingCommands.isEmpty {
                commandSuggestions
            } else if mentionLoading {
                ProgressView("Buscando caminhos…").controlSize(.small)
            } else if activeToken?.kind == .file, mentionSearch != nil, completedSearch == mentionSearch {
                Text("Nenhum caminho encontrado.").font(AppTypography.detail).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                if let quote = session.draftDetails.quote {
                    HStack {
                        Label(quote.text, systemImage: "quote.opening").lineLimit(2)
                        Spacer()
                        Button { session.removeQuote() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("Remover citação")
                    }
                    .font(AppTypography.detail)
                    .accessibilityIdentifier("chat-composer-quote")
                }
                if !session.draftDetails.images.isEmpty {
                    HStack {
                        ForEach(session.draftDetails.images) { item in
                            HStack(spacing: 4) {
                                if let preview = NSImage(contentsOfFile: item.path) {
                                    Image(nsImage: preview).resizable().scaledToFit().frame(width: 27, height: 27)
                                        .accessibilityHidden(true)
                                }
                                Text(item.name).lineLimit(1)
                                Button { session.removeImage(item.id) } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain).accessibilityLabel("Remover imagem \(item.name)")
                            }
                            .font(AppTypography.detail)
                            .help("\(item.name) · \(item.bytes.formatted(.byteCount(style: .file)))")
                            .accessibilityIdentifier("chat-composer-image")
                        }
                    }
                }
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
                             dismissSuggestion: dismissSuggestion, moveSuggestion: moveCommand,
                             selectionChanged: { editorSelection = $0 }, recall: recallPrompt,
                             alternativeSend: alternateSend, suggestionLoading: { mentionLoading })
                    .padding(.horizontal, 3)
                    .padding(.top, 2)

                HStack(spacing: 7) {
                    if session.canAttachImage {
                        Menu {
                            Button("Anexar arquivo de texto") { pickingImage = false; choosingFile = true }
                            Button("Anexar imagem") { pickingImage = true; choosingFile = true }
                                .disabled(session.draftDetails.images.count >= 3)
                        } label: {
                            Image(systemName: "plus").frame(width: 23, height: 23)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .accessibilityLabel("Anexar arquivo ou imagem")
                        .accessibilityIdentifier("chat-attachment-menu")
                    } else {
                        Button { pickingImage = false; choosingFile = true } label: {
                            Image(systemName: "plus").frame(width: 23, height: 23)
                        }
                        .accessibilityLabel("Anexar arquivo de texto")
                        .help("Anexar arquivo de texto")
                    }

                    modePicker

                    Spacer(minLength: 4)
                    ConversationOptionsControls(
                        agent: agent, model: session.modelName, selected: session.modelValue, models: session.models,
                        effort: session.controls.first { $0.category == "thought_level" },
                        advanced: session.controls.filter { $0.category == "speed" || $0.category == "reasoning_mode" },
                        canEdit: session.canSend, pending: session.pendingOption != nil,
                        feedback: session.optionFeedback, nextTurn: session.optionsForNextTurn, usage: session.contextUsage,
                        pickModel: session.selectModel, pickOption: session.select
                    )
                    .id(session.conversationID)

                    if let voice, voice.hasKey, voiceTurn.phase == .idle {
                        Button {
                            speech.stopSpeaking(at: .immediate)
                            voiceTurn.start(using: voice, session: session)
                        } label: {
                            Image(systemName: "mic").frame(width: 20, height: 25)
                        }
                        .disabled(!session.canSend || gate != nil)
                        .accessibilityLabel("Falar")
                        .help("Falar")
                    }

                    if gate == nil, session.status == .waiting, !session.stopping,
                       session.hasDraftContent || session.canSteerQueueHead {
                        Menu {
                            if session.hasDraftContent { Button("Enfileirar", action: send) }
                            if session.hasDraftContent ? session.canSteer : session.canSteerQueueHead {
                                Button("Orientar turno", action: alternateSend)
                            }
                            if session.hasDraftContent && session.permissions.isEmpty {
                                Button("Interromper e enviar") { session.stopAndSendDraft() }
                            }
                        } label: { Image(systemName: "ellipsis").frame(width: 23, height: 23) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .accessibilityLabel("Ações de entrega")
                    }
                    primaryButton.layoutPriority(1)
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
                } else if session.isRecovering || session.status == .opening || decision?.busy == true {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: session.stopping ? "stop.circle" : session.status == .ready ? "checkmark.circle" : "bolt.slash")
                        .accessibilityHidden(true)
                }
                Text(status).textSelection(.enabled).accessibilityIdentifier("chat-session-status")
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
                    let files = [pending.details.textFile?.name].compactMap { $0 } + pending.details.images.map(\.name)
                    let preview = pending.draft.isEmpty ? (pending.details.quote?.text ?? "Mensagem com anexos") : pending.draft
                    VStack(alignment: .leading, spacing: 2) {
                        Label(String(preview.prefix(110)), systemImage: pending.state == .waiting ? "clock" : "exclamationmark.circle")
                            .lineLimit(1)
                        if !files.isEmpty {
                            Label(files.joined(separator: ", "), systemImage: "paperclip").lineLimit(1)
                        }
                    }
                    Spacer()
                    Menu {
                        if pending.state == .waiting {
                            Button("Editar") {
                                editingItem = pending.id
                                editedText = pending.draft
                                editingQueue = true
                            }
                        }
                        Button("Recuperar como rascunho") { session.recoverQueuedDraft(pending.id) }
                            .disabled(session.hasDraftContent)
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .accessibilityLabel("Opções da mensagem na fila")
                    Button { session.removeQueued(pending.id) } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Remover da fila")
                    .buttonStyle(.plain)
                }
            }
            if let notice = session.queueNotice { Text(notice).accessibilityIdentifier("chat-queue-state") }
            if gate == nil, session.canSend, session.queue.first?.state == .waiting {
                Button("Enviar a próxima mensagem") { session.sendNextQueued() }
                    .buttonStyle(.link)
            }
        }
        .padding(8)
        .font(AppTypography.detail)
        .foregroundStyle(.secondary)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private struct MentionSearch: Equatable {
        let project: UUID
        let path: String
        let token: ComposerToken
    }

    private var activeToken: ComposerToken? {
        guard session.draft != dismissedCommandDraft else { return nil }
        return ComposerToken.find(in: session.draft, selection: editorSelection)
    }

    private var mentionSearch: MentionSearch? {
        guard let token = activeToken, token.kind == .file, let project = session.target?.project?.project else { return nil }
        return MentionSearch(project: project.id, path: project.path, token: token)
    }

    private var mentionLoading: Bool { mentionSearch != nil && completedSearch != mentionSearch }

    private func searchMentions() async {
        guard let request = mentionSearch else { return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let result = try await AIDLCHelper.projectRequest([ProjectDocuments.Entry].self, "search-files", workspace: request.path, [request.token.query])
            guard !Task.isCancelled, request == mentionSearch else { return }
            mentionResults = result
        } catch {
            guard !Task.isCancelled, request == mentionSearch else { return }
            mentionResults = []
        }
        completedSearch = request
    }

    private var matchingCommands: [ConversationViewModel.SlashCommand] {
        guard let token = activeToken else { return [] }
        if token.kind == .file {
            guard mentionSearch != nil, completedSearch == mentionSearch else { return [] }
            return mentionResults.map { .init(name: $0.path, description: $0.directory ? "Pasta" : "Arquivo") }
        }
        let candidates = token.kind == .skill ? session.skills : session.commands
        return Array(candidates.filter { token.query.isEmpty || $0.name.localizedStandardContains(token.query) }.prefix(6))
    }

    private var selectedCommand: ConversationViewModel.SlashCommand? {
        let commands = matchingCommands
        return commands.first { $0.id == selectedCommandID } ?? commands.first
    }

    private func composerSuggestion() -> ChatComposer.Suggestion? {
        if let selectedCommand, let token = activeToken {
            return .init(text: completionText(selectedCommand.name, token: token), acceptsReturn: true, range: token.range,
                         accepted: { session.rememberComposerChoice(selectedCommand.name, kind: token.kind) })
        }
        guard followsLatest else { return nil }
        return replySuggestions.first?.completion.map { .init(text: $0, acceptsReturn: false) }
    }

    private func completionText(_ choice: String, token: ComposerToken) -> String {
        (token.kind == .file ? ComposerToken.reference(choice) : token.kind.rawValue + choice) + " "
    }

    private func recallPrompt(_ direction: Int) -> String? {
        guard activeToken == nil, recallIndex != nil || session.draft.isEmpty else { return nil }
        let prompts = session.promptsForRecall
        let next = (recallIndex ?? -1) - direction
        guard !prompts.isEmpty else { return nil }
        recallIndex = next < 0 ? nil : min(next, prompts.count - 1)
        let text = recallIndex.map { prompts[$0] } ?? ""
        recalledText = text
        return text
    }

    private func moveCommand(_ offset: Int) -> String? {
        let commands = matchingCommands
        guard commands.count > 1, let selectedCommand,
              let selected = commands.firstIndex(where: { $0.id == selectedCommand.id }) else { return nil }
        let position = (selected + offset + commands.count) % commands.count
        let command = commands[position]
        selectedCommandID = command.id
        return "\(position + 1) de \(commands.count). \(command.name). \(command.description)"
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
        if activeToken != nil, !matchingCommands.isEmpty || mentionLoading {
            dismissedCommandDraft = session.draft
            return true
        }
        if recallIndex != nil {
            recallIndex = nil
            recalledText = nil
            session.updateDraft("")
            return true
        }
        if session.draftDetails.quote != nil {
            session.removeQuote()
            return true
        }
        guard followsLatest, let replySuggestion = replySuggestions.first else { return false }
        dismissedReply = replySuggestion.id
        return true
    }

    private func suggestedReply(_ text: String) -> some View {
        ChatSuggestionRow(text: text, colors: colors, completesWithTab: followsLatest &&
                          replySuggestions.first?.text == text && replySuggestions.first?.completion != nil) {
            guard let replySuggestion = replySuggestions.first(where: { $0.text == text }) else { return }
            composerInput.accept(replySuggestion.completion ?? text, extending: session.draft)
        }
    }

    private var commandSuggestions: some View {
        VStack(alignment: .leading, spacing: 6) {
            let selectedID = selectedCommand?.id
            ForEach(matchingCommands) { command in
                let selected = command.id == selectedID
                Button {
                    guard let token = activeToken, matchingCommands.contains(where: { $0.id == command.id }) else { return }
                    composerInput.replace(token.range, with: completionText(command.name, token: token), in: session.draft)
                    session.rememberComposerChoice(command.name, kind: token.kind)
                } label: {
                    HStack {
                        Text((activeToken?.kind.rawValue ?? "/") + command.name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                        Text(command.description).foregroundStyle(AppTypography.secondaryText).lineLimit(2)
                        Spacer(minLength: 4)
                        Text("Tab").foregroundStyle(AppTypography.secondaryText)
                            .opacity(selected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(selected: selected))
                .accessibilityLabel((activeToken?.kind.rawValue ?? "/") + command.name)
                .accessibilityHint(command.description)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier((activeToken?.kind == .file ? "chat-mention-" : "chat-command-") + command.name)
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
            .disabled(!session.canSend)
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
        ChatPermissionCard(request: request, pendingCount: session.permissions.count, colors: colors) {
            session.answer(request, option: $0)
        }
    }

    @ViewBuilder
    private func artifactPreview(_ message: ChatTranscript.Message) -> some View {
        if message.role == .agent, !session.transcript.isStreaming(message.id),
           let root = session.target?.project?.project.path ?? decision?.project.path,
           let artifact = ChatProjectArtifact.first(in: message.text),
           openDocumentLink != nil || openArtifact != nil {
            ProjectArtifactPreview(artifact: artifact, root: root) { destination in
                if let openDocumentLink { openDocumentLink(destination) }
                else { openArtifact?(destination.path) }
            }.id(root + "/" + artifact.path)
        }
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
                                               onPreview: imageViewer.show, projectLinks: openArtifact != nil,
                                               reply: showsComposer ? { session.quote(message); composerInput.focus() } : nil)
                                if let activity = session.transcript.activities[message.id] {
                                    ChatActivityRow(activity: activity, colors: colors,
                                                    images: session.transcript.activeImages(for: message.id),
                                                    onPreview: imageViewer.show)
                                }
                                ForEach(session.questionReceipts.filter { $0.messageID == message.id }) { receipt in
                                    Text(receipt.state.title)
                                        .font(AppTypography.metadata)
                                        .foregroundStyle(.secondary)
                                    if receipt.persistence == .saving {
                                        Text("Salvando recibo…")
                                            .font(AppTypography.metadata).foregroundStyle(.secondary)
                                    } else if receipt.persistence == .failed {
                                        Label("Não foi possível salvar o recibo.", systemImage: "exclamationmark.circle")
                                            .font(AppTypography.metadata).foregroundStyle(.secondary)
                                        Button("Tentar salvar recibo") { session.retryQuestionReceipt(receipt.id) }
                                            .buttonStyle(.link)
                                            .accessibilityIdentifier("chat-question-receipt-retry-\(receipt.id)")
                                    }
                                }
                                artifactPreview(message)
                            }
                        }
                        if let question = session.question {
                            ChatQuestionCard(question: question, submissionError: session.questionError,
                                             agentName: agentName, expiresAt: session.questionExpiresAt) { values, action in
                                session.answerQuestion(question.id, values: values, action: action)
                            }
                            .id(question.id)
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
                .onChange(of: session.question?.id) { _ in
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
        gate == nil && session.canSend && voiceTurn.phase == .idle && session.hasDraftContent
    }

    private func send() {
        let canQueue = gate == nil && session.transcript.hasActiveTurn && !session.stopping &&
            voiceTurn.phase == .idle
        guard (sendEnabled || canQueue), session.sendDraft() != nil else { return }
        followsLatest = true
    }

    private func alternateSend() {
        guard gate == nil, session.canSteer, voiceTurn.phase == .idle else { return }
        if session.hasDraftContent { session.steerDraft() }
        else { session.steerQueueHead() }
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
