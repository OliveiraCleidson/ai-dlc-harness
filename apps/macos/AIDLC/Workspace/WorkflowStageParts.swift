import SwiftUI

/// Reconnection of the workflow session and the switch to its transcript,
/// shared by the decision modes. Decisions stay in the decision bar, so the
/// transcript opens without a composer.
struct WorkflowSessionBar: View {
    @ObservedObject var session: ConversationViewModel
    @Binding var showingConversation: Bool
    let continueInNewConversation: (() -> Void)?
    var returnTitle = "Voltar à decisão"

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            if !showingConversation {
                if session.isRecovering || session.status == .opening {
                    ProgressView(session.activityLabel ?? "Retomando conversa…").controlSize(.small)
                } else if session.status == .closed {
                    if session.canReconnect {
                        Button(session.transcript.resumeID == nil ? "Reconectar" : "Retomar") { session.reconnect() }
                            .buttonStyle(.link)
                    }
                    if session.offersNewConversation, let continueInNewConversation {
                        Button("Continuar em nova conversa", action: continueInNewConversation).buttonStyle(.link)
                    }
                }
            }
            Button(showingConversation ? returnTitle
                   : session.target?.project?.construction == true ? "Ver conversa de execução" : "Ver conversa do AI-DLC") {
                showingConversation.toggle()
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("process-session-conversation")
        }
        .font(AppTypography.detail)
        .padding(.horizontal, 10)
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
