import Combine
import SwiftUI

/// Composes the Responder mode for the workflow session. The batch, draft,
/// conflicts between windows, and delivery stay in `WorkflowDecision`.
struct ProjectAnswerStage: View {
    private struct LoadTrigger: Equatable {
        let gate: WorkflowDecision.Gate
        let waitingForPreviousWrite: Bool
    }

    let project: ChatHistoryStore.Project
    let item: ProjectProgress
    let gate: WorkflowDecision.Gate
    @ObservedObject var decision: WorkflowDecision
    @ObservedObject var session: ConversationViewModel
    let consultation: ConversationViewModel?
    let tabs: WorkspaceTabs
    let readReplies: Bool
    let voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    let onConfigure: () -> Void
    let continueInNewConversation: (() -> Void)?

    @Environment(\.appearsActive) private var appearsActive
    @State private var consultationRunning = false
    @State private var showingConversation = false
    @State private var manualAnswer = ""

    private var scope: WorkspaceTabs.Scope { .project(project.id) }
    private var managed: Bool { session.target?.project?.journey == true }
    private var canSend: Bool {
        session.workflowIdentity(for: project.id) != nil && session.permissions.isEmpty && !decision.busy
    }
    /// The batch on screen is the document of this stop.
    private var current: Bool {
        guard let document = gate.document, gate.questionRecoveryRevision == nil else { return false }
        return !decision.loading && decision.batch?.document == document
    }
    private var editing: Bool { current && decision.draft?.delivery == .editing && !decision.pending.isEmpty }

    var body: some View {
        let trigger = LoadTrigger(gate: gate, waitingForPreviousWrite: decision.busy && gate.document != decision.batch?.document)
        VStack(spacing: 0) {
            WorkflowSessionBar(session: session, showingConversation: $showingConversation,
                               continueInNewConversation: continueInNewConversation)
            if showingConversation {
                ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                      waitingForAgents: waitingForAgents,
                                      openArtifact: { tabs.openFile($0, in: scope) },
                                      openDocumentLink: { tabs.openLinkedFile($0, in: scope) }, showsNewConversation: false,
                                      showsComposer: false, continueInNewConversation: continueInNewConversation,
                                      onConfigure: onConfigure)
            } else {
                AnswerSurface(title: gate.title, detail: detail, editing: editing,
                              reading: gate.questionRecoveryRevision == nil && gate.document != nil && decision.loading,
                              decision: decision,
                              actions: ProcessModePolicy.decide(situation).actions, perform: perform) {
                    notes
                }
            }
        }
        .task(id: trigger) {
            guard gate.questionRecoveryRevision == nil, !trigger.waitingForPreviousWrite, let document = gate.document else { return }
            await decision.load(document: document, force: true)
        }
        .onChange(of: appearsActive) { active in
            guard active, gate.questionRecoveryRevision == nil, let document = gate.document else { return }
            Task { await decision.refreshDraftIfChanged(document: document) }
        }
        .onReceive(consultation?.statusChanges ?? Empty().eraseToAnyPublisher()) { status in
            consultationRunning = status == .waiting
        }
    }

    // MARK: Policy

    private var situation: ProcessSituation {
        let navigation = decision.questionNavigation
        let index = min(navigation.index, max(decision.pending.count - 1, 0))
        var situation = ProcessSituation(phase: ProcessSituation.Phase(rawValue: item.phase) ?? .unknown)
        situation.stop = .questions(answered: decision.answeredCount, total: decision.pending.count,
                                    reviewing: navigation.reviewing, last: index + 1 >= decision.pending.count,
                                    returning: navigation.editingReview)
        situation.documentReady = editing
        situation.documentRecoverable = gate.questionRecoveryRevision != nil
        situation.consultationRunning = consultationRunning
        situation.sessionReady = session.workflowIdentity(for: project.id) != nil && session.permissions.isEmpty
            && session.readyAttempt != nil
        situation.sending = decision.busy
        if current {
            switch decision.draft?.delivery {
            case .writing: situation.answerDelivery = .writing
            case .written: situation.answerDelivery = .written
            case .uncertain: situation.answerDelivery = .uncertain(resume: managed)
            case .submitted: situation.answerDelivery = .submitted
            case .editing, nil: break
            }
        }
        return situation
    }

    private func perform(_ action: ProcessAction.ID) {
        let index = min(decision.questionNavigation.index, max(decision.pending.count - 1, 0))
        switch action {
        case .nextQuestion: decision.showQuestion(index + 1)
        case .reviewAnswers: decision.reviewAnswers()
        case .submitAnswers: Task { await decision.submit(session) }
        case .confirmDelivery: Task { await decision.retryNotice(session) }
        case .prepareDocument: decision.requestQuestionDocument(gate, in: session)
        case .reloadDocument:
            if let document = gate.document { Task { await decision.load(document: document, force: true) } }
        default: break
        }
    }

    // MARK: Notes

    private var detail: String {
        [gate.document, gate.revision.map { "Revisão \($0.prefix(10))" }].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var notes: some View {
        if let issue = gate.issue {
            Label(issue, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
        }
        if gate.questionRecoveryRevision != nil || gate.document == nil {
            Button("Abrir estado do AI-DLC") { tabs.openFile(WorkspaceDocument.workflowStatePath, in: scope) }
                .buttonStyle(.link)
        } else if let document = gate.document {
            if decision.loading || (decision.batch != nil && decision.batch?.document != document) {
                ProgressView("Lendo perguntas…").controlSize(.small)
            } else if let delivery = decision.draft?.delivery, delivery != .editing {
                Text(delivery == .writing ? "Confira o estado da gravação das respostas." :
                     delivery == .submitted ? "Respostas gravadas. Aguarde a revisão da etapa." :
                     delivery == .uncertain && managed ? "As respostas estão gravadas. A entrega anterior ficou sem confirmação." :
                     "As respostas estão prontas para o agente.")
            } else if decision.pending.isEmpty {
                fallback(document)
            }
            if managed {
                Button("Ver documento") { tabs.openFile(document, in: scope) }.buttonStyle(.link)
            }
        }
        if let error = decision.error, gate.questionRecoveryRevision == nil {
            Label(error, systemImage: "exclamationmark.circle").textSelection(.enabled)
        }
        LatestAgentAnswer(answer: session.latestAnswer, expanded: false)
    }

    /// A batch the app could not read as a form: a managed journey reads it
    /// again; otherwise the person answers in text or points the agent to the file.
    @ViewBuilder private func fallback(_ document: String) -> some View {
        if managed {
            if decision.batch != nil {
                Text("Já há respostas neste documento. Confira o andamento antes de continuar.")
            }
        } else {
            Button("Abrir perguntas") { tabs.openFile(document, in: scope) }
            if decision.batch == nil {
                TextField("Escreva a resposta", text: $manualAnswer)
                Button("Enviar resposta ao agente") {
                    if decision.sendManualAnswer(manualAnswer, document: document, revision: gate.revision, in: session) { manualAnswer = "" }
                }
                .disabled(!canSend || gate.revision == nil || manualAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button("Avisar o agente sobre as respostas") {
                decision.notifyAboutExistingAnswers(document: document, revision: gate.revision, in: session)
            }
            .disabled(!canSend || gate.revision == nil)
        }
    }
}
