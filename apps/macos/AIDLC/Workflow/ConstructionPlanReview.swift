import SwiftUI

@MainActor
final class ConstructionPlanReviewModel: ObservableObject {
    struct Scope: Codable, Hashable {
        let document: String
        let revision: String
        let unit: String
    }

    enum Operation: String, CaseIterable, Encodable {
        case ask, propose

        var title: String { self == .ask ? "Perguntar" : "Pedir ajustes" }
        var sendTitle: String { self == .ask ? "Enviar pergunta" : "Enviar pedido de ajuste" }
    }

    struct Turn: Identifiable, Encodable {
        let id = UUID()
        let question: String
        let answer: String

        private enum CodingKeys: String, CodingKey { case question, answer }
    }

    struct Proposal: Codable, Equatable {
        let scope: Scope
        let content: String
        let digest: String
    }

    struct Changes {
        let before: String
        let after: String

        init(original: String, proposed: String) {
            let old = original.components(separatedBy: "\n")
            let new = proposed.components(separatedBy: "\n")
            let prefix = zip(old, new).prefix { $0.0 == $0.1 }.count
            let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed())
                .prefix { $0.0 == $0.1 }.count
            before = old.dropFirst(prefix).dropLast(suffix).joined(separator: "\n")
            after = new.dropFirst(prefix).dropLast(suffix).joined(separator: "\n")
        }
    }

    private struct Request: Encodable {
        let scope: Scope
        let operation: Operation
        let message: String
        let history: [Turn]
        let previousProposal: String?
    }

    private struct Reply: Decodable {
        let answer: String
        let original: String?
        let proposal: Proposal?
    }

    private struct Receipt: Decodable {
        let revision: String
    }

    @Published var draft = ""
    @Published var operation: Operation = .ask
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var proposal: Proposal?
    @Published private(set) var changes: Changes?
    @Published private(set) var sending = false
    @Published private(set) var pendingMessage: String?
    @Published private(set) var applying = false
    @Published private(set) var error: String?
    @Published private(set) var appliedRevision: String?
    private var scope: Scope?
    private var request: Task<Void, Never>?
    private let project: ChatHistoryStore.Project

    init(project: ChatHistoryStore.Project) { self.project = project }

    var canSend: Bool {
        !sending && !applying && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func configure(_ next: Scope) {
        guard scope != next else { return }
        request?.cancel()
        sending = false
        if draft.isEmpty { draft = pendingMessage ?? "" }
        pendingMessage = nil
        if scope?.document != next.document || scope?.unit != next.unit {
            draft = ""
            operation = .ask
            turns = []
            appliedRevision = nil
        }
        discard()
        error = nil
        scope = next
    }

    func send(in scope: Scope) {
        guard self.scope == scope, canSend else { return }
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.utf8.count <= 12_000 else {
            error = "Escreva uma mensagem de até 12 KB."
            return
        }
        let history = turns.suffix(6).map {
            Turn(question: $0.question, answer: String(decoding: $0.answer.utf8.prefix(8_000), as: UTF8.self))
        }
        let input = Request(scope: scope, operation: operation, message: message,
                            history: history, previousProposal: proposal?.content)
        error = nil
        sending = true
        pendingMessage = message
        draft = ""
        request = Task {
            defer {
                if self.scope == scope, !Task.isCancelled {
                    sending = false
                    pendingMessage = nil
                }
            }
            do {
                let reply = try await AIDLCHelper.projectRequest(Reply.self, "review-construction-plan", workspace: project.path,
                                                               payload: JSONEncoder().encode(input))
                guard !Task.isCancelled, self.scope == scope else { return }
                turns.append(Turn(question: message, answer: reply.answer))
                if let proposal = reply.proposal, proposal.scope == scope, let original = reply.original {
                    self.proposal = proposal
                    changes = Changes(original: original, proposed: proposal.content)
                    appliedRevision = nil
                }
            } catch {
                guard !Task.isCancelled, self.scope == scope else { return }
                self.error = error.localizedDescription
                if draft.isEmpty { draft = message }
            }
        }
    }

    func stop() {
        request?.cancel()
        request = nil
        if draft.isEmpty { draft = pendingMessage ?? "" }
        pendingMessage = nil
        sending = false
    }

    func discard() {
        proposal = nil
        changes = nil
    }

    func apply(in scope: Scope, refresh: () async -> Void) async {
        guard !sending, !applying, let proposal, proposal.scope == scope else { return }
        applying = true
        error = nil
        defer { applying = false }
        do {
            let receipt = try await AIDLCHelper.projectRequest(Receipt.self, "apply-construction-plan", workspace: project.path,
                                                             payload: JSONEncoder().encode(proposal))
            if self.proposal == proposal {
                discard()
                appliedRevision = receipt.revision
            }
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ConstructionPlanStage<Lifecycle: View>: View {
    let scope: ConstructionPlanReviewModel.Scope
    let gate: WorkflowDecision.Gate
    @ObservedObject var decision: WorkflowDecision
    @ObservedObject var planReview: ConstructionPlanReviewModel
    @ObservedObject var session: ConversationViewModel
    let reviewerReady: Bool
    let readReplies: Bool
    let voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    let onConfigure: () -> Void
    let openArtifact: (String) -> Void
    let openDocumentLink: (ProjectDocumentLink.Destination) -> Void
    let continueInNewConversation: (() -> Void)?
    let onApplied: () async -> Void
    @ViewBuilder var lifecycle: () -> Lifecycle
    @State private var showingExecution = false

    private var working: Bool { session.target?.project?.construction == true && session.status == .waiting }
    private var approvalBlocked: Bool { planReview.applying || planReview.sending || planReview.proposal?.scope == scope }

    var body: some View {
        VStack(spacing: 0) {
            lifecycle()
            HStack(spacing: 8) {
                Spacer()
                if session.target?.project?.construction == true && !showingExecution {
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
                if session.target?.project?.construction == true && !working {
                    Button(showingExecution ? "Voltar ao chat de revisão" : "Ver conversa de execução") { showingExecution.toggle() }
                        .buttonStyle(.link)
                }
            }
            .font(AppTypography.detail)
            .padding(.horizontal, 10)
            if working || showingExecution {
                ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                      waitingForAgents: waitingForAgents, decision: decision, gate: gate,
                                      openArtifact: openArtifact, openDocumentLink: openDocumentLink, showsNewConversation: false,
                                      approvalBlocked: approvalBlocked, continueInNewConversation: continueInNewConversation,
                                      onConfigure: onConfigure)
            } else {
                WorkflowDecisionCard(gate: gate, decision: decision, session: session, openArtifact: openArtifact,
                                     approvalBlocked: approvalBlocked)
                    .padding(.horizontal, 10)
                ConstructionPlanReviewPane(model: planReview, scope: scope, reviewerReady: reviewerReady,
                                           approvalStarted: gate.approvalStarted, onConfigure: onConfigure, onApplied: onApplied)
            }
        }
        .task(id: scope) { planReview.configure(scope) }
    }
}

struct ConstructionPlanReviewPane: View {
    @ObservedObject var model: ConstructionPlanReviewModel
    let scope: ConstructionPlanReviewModel.Scope
    let reviewerReady: Bool
    let approvalStarted: Bool
    let onConfigure: () -> Void
    let onApplied: () async -> Void
    @State private var input = ChatComposerInput()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Revisão do plano com Codex", systemImage: "bubble.left")
                .font(AppTypography.label).accessibilityAddTraits(.isHeader)
            Text("\(scope.unit) · Revisão \(scope.revision.prefix(10))")
                .font(AppTypography.metadata).foregroundStyle(.secondary)
                .lineLimit(1)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.turns) { turn in
                            Text(turn.question).font(AppTypography.label).textSelection(.enabled)
                            ChatMarkdownView(source: turn.answer, dark: colorScheme == .dark)
                        }
                        if let pendingMessage = model.pendingMessage {
                            Text(pendingMessage).font(AppTypography.label).textSelection(.enabled)
                        }
                        if let changes = model.changes, model.proposal?.scope == scope {
                            proposalView(changes)
                        }
                        if model.appliedRevision == scope.revision {
                            Label("Plano atualizado. Abra a nova revisão antes de aprovar.", systemImage: "checkmark.circle")
                                .font(AppTypography.detail)
                                .accessibilityIdentifier("construction-plan-applied")
                        }
                        if let error = model.error {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(AppTypography.detail).textSelection(.enabled)
                        }
                        Color.clear.frame(height: 1).id("plan-review-end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.turns.count) { _ in reader.scrollTo("plan-review-end", anchor: .bottom) }
                .onChange(of: model.pendingMessage) { _ in reader.scrollTo("plan-review-end", anchor: .bottom) }
                .onChange(of: model.error) { _ in reader.scrollTo("plan-review-end", anchor: .bottom) }
            }
            if !reviewerReady {
                HStack {
                    Text("Conecte o Codex App Server para conversar sobre o plano.")
                        .font(AppTypography.detail)
                    Button("Configurar Codex", action: onConfigure).buttonStyle(.link)
                }
            }
            Picker("Intenção da mensagem", selection: $model.operation) {
                ForEach(ConstructionPlanReviewModel.Operation.allCases, id: \.self) { operation in
                    Text(operation.title).tag(operation)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            ChatComposer(placeholder: model.operation == .ask ? "O que você quer entender sobre o plano?" : "O que você quer ajustar na unidade?",
                         text: $model.draft, send: send, input: input, accessibilityID: "plan-review-composer")
                .padding(7)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                if model.sending {
                    ProgressView().controlSize(.small).accessibilityLabel("Aguardando resposta do Codex")
                    Button("Parar revisão", action: model.stop)
                } else {
                    Button(model.operation.sendTitle, action: send)
                        .buttonStyle(.borderedProminent)
                        .disabled(!reviewerReady || !model.canSend)
                }
            }
        }
        .padding(10)
    }

    private func send() {
        if reviewerReady { model.send(in: scope) }
    }

    private func proposalView(_ changes: ConstructionPlanReviewModel.Changes) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Proposta de ajuste").font(AppTypography.itemTitle)
            DisclosureGroup("Ver alterações no plano") {
                Text("Antes").font(AppTypography.label)
                Text(changes.before.isEmpty ? "Sem texto" : changes.before)
                    .font(AppTypography.code).textSelection(.enabled)
                Text("Proposta").font(AppTypography.label)
                Text(changes.after.isEmpty ? "Sem texto" : changes.after)
                    .font(AppTypography.code).textSelection(.enabled)
            }
            if approvalStarted {
                Text("Confira a aprovação iniciada na auditoria antes de aplicar outro ajuste.")
                    .font(AppTypography.detail).foregroundStyle(.secondary)
            }
            HStack {
                Button("Aplicar ao plano") { Task { await model.apply(in: scope, refresh: onApplied) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.sending || model.applying || approvalStarted)
                Button("Descartar proposta", action: model.discard)
                    .disabled(model.sending || model.applying)
            }
        }
        .padding(8)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}
