import SwiftUI

enum WorkspaceInspectorTab: String { case agent, artifacts }

/// The side panel of a project: a read-only consultation with the agent, or
/// the project artifacts. The consultation connects on the first message.
/// While the agent prepares the project in the center, the first tab shows
/// the preparation documents instead. During Construction it shows the
/// execution session, which changes the project code.
struct WorkspaceInspector<Artifacts: View, Preparation: View, Execution: View>: View {
    @Binding var tab: WorkspaceInspectorTab
    let consultation: ConversationViewModel?
    let requested: Bool
    let readReplies: Bool
    @ObservedObject var voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    let ask: (String) -> Void
    let onConfigure: () -> Void
    var preparing = false
    var executing = false
    /// Set while a stop is in Revisar: copies the last consultation answer
    /// into the request of adjustments, by an explicit action.
    var useInRequest: ((String) -> Void)?
    @ViewBuilder let artifacts: () -> Artifacts
    @ViewBuilder let preparation: () -> Preparation
    @ViewBuilder let execution: () -> Execution

    var body: some View {
        VStack(spacing: 0) {
            Picker("Lateral", selection: $tab) {
                Text(preparing ? "Preparação" : executing ? "Execução" : "Agente").tag(WorkspaceInspectorTab.agent)
                Text("Artefatos").tag(WorkspaceInspectorTab.artifacts)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            .accessibilityIdentifier("workspace-inspector-tab")
            Divider()
            switch tab {
            case .artifacts:
                artifacts()
            case .agent where preparing:
                preparation()
            case .agent where executing:
                execution()
            case .agent:
                if let consultation, requested {
                    ConversationWorkspace(readReplies: readReplies, session: consultation, voice: voice,
                                          waitingForAgents: waitingForAgents, showsNewConversation: false, onConfigure: onConfigure)
                    if let useInRequest { UseInRequest(consultation: consultation, use: useInRequest) }
                } else if consultation != nil {
                    ConsultationStart(ask: ask)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("Consulta indisponível").font(AppTypography.label)
                        Text("Escolha um agente para o AI-DLC para consultar o projeto.")
                            .font(AppTypography.detail)
                            .foregroundStyle(AppTypography.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace-inspector")
    }
}

/// Copies the last answer of the consultation into the request of adjustments.
private struct UseInRequest: View {
    @ObservedObject var consultation: ConversationViewModel
    let use: (String) -> Void
    @State private var used: String?

    var body: some View {
        if let answer = consultation.latestAnswer, !answer.isEmpty, consultation.status != .waiting {
            HStack {
                Button(used == answer ? "Usado no pedido de ajustes" : "Usar no pedido de ajustes", systemImage: "arrow.down.doc") {
                    use(String(answer.prefix(4_000)))
                    used = answer
                }
                .buttonStyle(.link)
                .disabled(used == answer)
                .help("Copia a última resposta da consulta para o rascunho do pedido de ajustes.")
                .accessibilityIdentifier("inspector-use-in-request")
                Spacer()
            }
            .font(AppTypography.detail)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

private struct ConsultationStart: View {
    let ask: (String) -> Void
    @State private var question = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Consultar o agente")
                .font(AppTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            Text("O agente lê o projeto e responde sem registrar decisões. A conversa começa quando você envia a primeira pergunta.")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Pergunte sobre o projeto", text: $question, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(send)
                .accessibilityIdentifier("inspector-consultation-question")
            HStack {
                Spacer()
                Button("Perguntar", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("inspector-consultation-ask")
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        question = ""
        ask(text)
    }
}
