import SwiftUI

/// Reconnection of the workflow session and the switch to its transcript,
/// shared by the decision modes. Decisions stay in the decision bar, so the
/// transcript opens without a composer.
struct WorkflowSessionBar: View {
    @ObservedObject var session: ConversationViewModel
    @Binding var showingConversation: Bool
    let continueInNewConversation: (() -> Void)?
    /// The name of the surface the conversation replaces.
    var surfaceTitle = "Decisão"

    private var conversationTitle: String {
        session.target?.project?.construction == true ? "Conversa de execução" : "Conversa do AI-DLC"
    }
    private var interrupted: Bool {
        session.status == .closed && !session.isRecovering
            && (session.canReconnect || (session.offersNewConversation && continueInNewConversation != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("Mostrar", selection: $showingConversation) {
                    Text(surfaceTitle).tag(false)
                    Text(conversationTitle).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("process-session-conversation")
                if !showingConversation { status }
                Spacer(minLength: 0)
            }
            if !showingConversation && interrupted { reconnection }
        }
        .font(AppTypography.detail)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // The first look at a session starts from its history; later answers count as new.
        .onAppear { if session.seenAnswer == nil { session.markAnswerSeen() } }
        .focusedSceneValue(\.sessionView, SessionViewToggle(
            title: showingConversation ? "Mostrar \(surfaceTitle.lowercased())" : "Mostrar conversa",
            toggle: { showingConversation.toggle() }))
    }

    /// What is happening in the conversation while the person looks at the decision.
    @ViewBuilder private var status: some View {
        if session.isRecovering || session.status == .opening {
            ProgressView(session.activityLabel ?? "Retomando conversa…").controlSize(.small)
        } else if session.status == .waiting {
            Button { showingConversation = true } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Agente trabalhando")
                }
            }
            .buttonStyle(.borderless)
            .help("Acompanhar a resposta na conversa")
            .accessibilityIdentifier("process-session-working")
        } else if session.hasUnseenAnswer {
            Button { showingConversation = true } label: {
                Label {
                    Text("Resposta nova na conversa")
                } icon: {
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Color.accentColor)
                }
            }
            .buttonStyle(.borderless)
            .help("Abrir a conversa")
            .accessibilityIdentifier("process-session-unread")
        }
    }

    /// The session ended; resuming it is a choice of the person, not a side note.
    private var reconnection: some View {
        HStack(spacing: 8) {
            Label(session.activityLabel ?? "A conversa com o agente foi encerrada.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if session.canReconnect {
                Button(session.transcript.resumeID == nil ? "Reconectar" : "Retomar") { session.reconnect() }
            }
            if session.offersNewConversation, let continueInNewConversation {
                Button("Continuar em nova conversa", action: continueInNewConversation)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-session-closed")
    }
}

/// Lets the menu switch between the decision and its conversation.
struct SessionViewToggle {
    let title: String
    let toggle: @MainActor () -> Void
}

extension FocusedValues {
    private struct SessionViewKey: FocusedValueKey {
        typealias Value = SessionViewToggle
    }

    var sessionView: SessionViewToggle? {
        get { self[SessionViewKey.self] }
        set { self[SessionViewKey.self] = newValue }
    }
}

/// The last answer of the agent, which usually presents the current stop.
struct LatestAgentAnswer: View {
    let answer: String?
    @State var expanded: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let answer, !answer.isEmpty {
            DisclosureGroup("Última resposta do agente", isExpanded: $expanded) {
                ScrollView {
                    ChatMarkdownView(source: answer, dark: colorScheme == .dark, hideHTMLComments: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
        }
    }
}
