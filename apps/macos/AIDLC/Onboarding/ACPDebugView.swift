import SwiftUI

#if DEBUG
extension SetupAgent: Identifiable {
    var id: Self { self }
}

struct ACPDebugView: View {
    let agent: SetupAgent

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ConversationViewModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Testar conexão").font(AppTypography.sectionTitle).accessibilityAddTraits(.isHeader)
                    Text(agent.name).font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
                }
                Spacer()
                Button("Fechar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)

            Divider()

            ChatConversationView(session: session, readReplies: false)
        }
        .frame(width: 700, height: 540)
        .task(id: agent) { session.activate(.free(agent)) }
        .onDisappear { session.close() }
    }
}
#endif

struct VoiceTestView: View {
    let agent: SetupAgent
    @ObservedObject var session: ConversationViewModel
    @ObservedObject var voice: ElevenVoiceSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Teste de voz").font(AppTypography.sectionTitle).accessibilityAddTraits(.isHeader)
                    Text("Converse com \(agent.name). A ElevenLabs transcreve sua gravação e lê a resposta.")
                        .font(AppTypography.detail)
                        .lineSpacing(3)
                        .foregroundStyle(AppTypography.secondaryText)
                }
                Spacer()
                Button("Fechar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)

            Divider()

            ChatConversationView(session: session, readReplies: false, voice: voice)
        }
        .frame(minWidth: 400, idealWidth: 740, minHeight: 380, idealHeight: 540)
        .task(id: agent) { session.activate(.free(agent)) }
    }
}

struct ConversationWorkspace: View {
    private var agent: SetupAgent? { session.agent }
    private var agentName: String { agent?.name ?? "Agente" }
    let readReplies: Bool
    @ObservedObject var session: ConversationViewModel
    @ObservedObject var voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    var decision: WorkflowDecision?
    var gate: WorkflowDecision.Gate?
    var openArtifact: ((String) -> Void)?
    var openDocumentLink: ((ProjectDocumentLink.Destination) -> Void)?
    var showsNewConversation = true
    var showsComposer = true
    var approvalBlocked = false
    var continueInNewConversation: (() -> Void)?
    var openConsultation: (() -> Void)?
    let onConfigure: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.copyChatText) private var copyChatText
    @State private var showingHistory = false
    @State private var showingDiagnostics = false
    @State private var showingMetadata = false
    @State private var renaming = false
    @State private var proposedTitle = ""

    var body: some View {
        let colors = ChatColors(dark: colorScheme == .dark)
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                if let agent {
                    AgentBrandMark(agent: agent, size: 12)
                    let scope: String = switch session.target {
                    case .project: "AI-DLC"
                    default: "Chat livre"
                    }
                    Text("\(scope) · \(agent.name)").font(AppTypography.label).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(session.title)
                    .font(AppTypography.label)
                    .lineLimit(1)
                    .help(session.title)
                    .accessibilityLabel("Conversa com \(agentName): \(session.title)")
                    .accessibilityValue(session.status == .ready ? "Conversa pronta" : "")
                Rectangle().fill(colors.line).frame(width: 1, height: 15)
                if showsNewConversation {
                    Button { session.newConversation() } label: {
                        Image(systemName: "plus").frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Nova conversa")
                    .help("Nova conversa")
                    .disabled(gate != nil || session.status == .waiting)
                }
                Spacer()
                if session.target?.project == nil || showsNewConversation {
                    Button {
                        session.refreshHistory()
                        showingHistory = true
                    } label: {
                        Image(systemName: "clock").frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Histórico de conversas")
                    .help("Histórico de conversas")
                    .disabled(gate != nil || session.status == .waiting)
                    .popover(isPresented: $showingHistory, arrowEdge: .bottom) { history }
                }
                Menu {
                    Button("Renomear conversa") { proposedTitle = session.title; renaming = true }
                        .disabled(session.transcript.messages.isEmpty)
                    Button("Sugestões e títulos") { showingMetadata = true }
                    Button("Diagnóstico") { showingDiagnostics = true }
                    Button("Copiar diagnóstico") { copyChatText(session.diagnosticReport) }
                        .disabled(session.diagnosticReport.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Opções da conversa")
                .popover(isPresented: $showingDiagnostics, arrowEdge: .bottom) { diagnostics }
                Button(action: onConfigure) {
                    Group {
                        if waitingForAgents {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "gearshape")
                        }
                    }
                    .frame(width: 24, height: 24)
                }
                .disabled(waitingForAgents || session.status == .waiting)
                .accessibilityLabel(waitingForAgents ? "Identificando agentes…" : "Configurar agente")
                .help("Configurar agente")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(colors.pane)

            Rectangle().fill(colors.line).frame(height: 1)

            ChatConversationView(session: session, readReplies: readReplies, voice: voice,
                                 decision: decision, gate: gate, openArtifact: openArtifact,
                                 openDocumentLink: openDocumentLink, showsComposer: showsComposer,
                                 approvalBlocked: approvalBlocked, continueInNewConversation: continueInNewConversation,
                                 openConsultation: openConsultation)
        }
        .alert("Renomear conversa", isPresented: $renaming) {
            TextField("Título da conversa", text: $proposedTitle)
            Button("Salvar") { _ = session.rename(proposedTitle) }
                .disabled(proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || proposedTitle.count > 60)
            Button("Cancelar", role: .cancel) {}
        }
        .sheet(isPresented: $showingMetadata) { ConversationMetadataSettingsView() }
    }

    private var diagnostics: some View {
        let info = session.diagnostics
        return VStack(alignment: .leading, spacing: 8) {
            Text("Diagnóstico da conversa").font(AppTypography.sectionTitle)
            if let workspace = info.workspace {
                Text("Pasta de trabalho · \(workspace)")
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(workspace)
                    .accessibilityIdentifier("conversation-workspace-path")
            }
            if let role = info.projectRole { Text(role.title) }
            if let transport = info.transport { Text("Transporte · \(transport)") }
            if let attempt = info.attempt { Text("Tentativa · \(attempt.uuidString)") }
            if let duration = info.openingDuration { Text("Abertura · \(duration, specifier: "%.1f") s") }
            if let duration = info.firstActivityDuration { Text("Primeira atividade · \(duration, specifier: "%.1f") s") }
            if let last = info.lastEvent, let date = info.lastEventAt {
                Text("Último evento · \(last) · \(date.formatted(date: .omitted, time: .standard))")
            }
            if let failure = info.failure { Text("Motivo · \(failure)") }
            Button("Copiar diagnóstico") { copyChatText(session.diagnosticReport) }
                .disabled(session.diagnosticReport.isEmpty)
            Text("Eventos operacionais disponíveis no Console do macOS.").foregroundStyle(.secondary)
        }
        .font(AppTypography.detail)
        .textSelection(.enabled)
        .frame(minWidth: 290, alignment: .leading)
        .padding()
    }
    private var history: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Conversas de \(agentName)").font(AppTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            if let error = session.historyError {
                Text(error).font(AppTypography.detail)
            } else if session.history.isEmpty {
                Text("Nenhuma conversa salva.").foregroundStyle(.secondary)
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.history) { entry in
                        Button {
                            if session.restore(entry.id) { showingHistory = false }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).font(AppTypography.label).lineLimit(2)
                                Text(entry.modified.formatted(date: .abbreviated, time: .shortened))
                                    .font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(entry.title)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 285)
    }
}

private struct ConversationMetadataSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = ConversationMetadataService.shared
    @State private var key = ""
    @State private var error = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sugestões e títulos").font(AppTypography.sectionTitle)
            Text("Gere títulos e sugestões a partir de trechos recentes do chat e da etapa do AI-DLC. A fonte escolhida recebe esse contexto, inclusive em conversas com outros agentes.")
                .font(AppTypography.detail)
                .fixedSize(horizontal: false, vertical: true)
            if service.enabled {
                Text("Fonte · \(service.source.title)").font(AppTypography.label)
                if let failure = service.failure { Text(failure).font(AppTypography.detail) }
                Button("Desativar geração automática", role: .destructive) {
                    service.disable()
                    dismiss()
                }
            } else {
                Button("Usar Codex CLI") {
                    service.enableCodex()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                Text("Use a sessão já autenticada no Codex.").font(AppTypography.detail)
                Divider()
                SecureField("Chave da API da OpenAI", text: $key)
                if error { Text("Não foi possível guardar a chave nas Chaves do macOS.") }
                Button("Usar API da OpenAI") {
                    if service.enable(key: key) { dismiss() }
                    else { error = true }
                }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(22)
        .frame(width: 400)
    }
}
