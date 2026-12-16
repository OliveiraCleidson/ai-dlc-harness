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
    let onConfigure: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingHistory = false

    var body: some View {
        let colors = ChatColors(dark: colorScheme == .dark)
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                if let agent {
                    Image("agent-\(agent.rawValue)")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 12, height: 12)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    let scope: String = switch session.target {
                    case .project: "AI-DLC"
                    default: "Chat livre"
                    }
                    Text("\(scope) · \(agent.name)").font(AppTypography.label).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(session.transcript.title)
                    .font(AppTypography.label)
                    .lineLimit(1)
                    .help(session.transcript.title)
                    .accessibilityLabel("Conversa com \(agentName): \(session.transcript.title)")
                Rectangle().fill(colors.line).frame(width: 1, height: 15)
                if showsNewConversation {
                    Button { session.newConversation() } label: {
                        Image(systemName: "plus").frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Nova conversa")
                    .help("Nova conversa")
                    .disabled(gate != nil)
                }
                Spacer()
                Button {
                    session.refreshHistory()
                    showingHistory = true
                } label: {
                    Image(systemName: "clock").frame(width: 24, height: 24)
                }
                .accessibilityLabel("Histórico de conversas")
                .help("Histórico de conversas")
                .disabled(gate != nil)
                .popover(isPresented: $showingHistory, arrowEdge: .bottom) { history }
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
                .disabled(waitingForAgents)
                .accessibilityLabel(waitingForAgents ? "Identificando agentes…" : "Configurar agente")
                .help("Configurar agente")
            }
            .buttonStyle(.plain)
            .disabled(session.status == .waiting)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(colors.pane)

            Rectangle().fill(colors.line).frame(height: 1)

            ChatConversationView(session: session, readReplies: readReplies, voice: voice,
                                 decision: decision, gate: gate, openArtifact: openArtifact,
                                 openDocumentLink: openDocumentLink, showsComposer: showsComposer,
                                 approvalBlocked: approvalBlocked)
        }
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
