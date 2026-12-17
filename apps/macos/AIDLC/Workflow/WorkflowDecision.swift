import AppKit
import SwiftUI

@MainActor
final class WorkflowDecision: ObservableObject {
    struct Gate: Equatable, Hashable {
        struct VisualReview: Decodable, Hashable, Sendable {
            let revision: String
            let diagrams: [String]?
            let prototype: String?
            let approved: Bool?
            let files: [String: String]
            let documents: [String]?

            var paths: [String] {
                let artifacts = (documents ?? []) + (diagrams ?? []) + (prototype.map { [$0] } ?? [])
                return artifacts.isEmpty ? ["aidlc-docs/inception/application-design/application-design.md"] : artifacts
            }
        }

        let kind: String
        let revision: String?
        let offersStories: Bool
        let visual: VisualReview?
        let issue: String?
        let document: String?
        let approvalStarted: Bool
        let questionRecoveryRevision: String?
        var unit: String? = nil
        /// Set when the stop has no reviewable document and the agent may prepare it.
        var reviewRecoveryRevision: String? = nil
        /// A visual design package has its own approval flow. Without one, the
        /// design documents follow the same review as any other stop.
        var isDesign: Bool { kind == "design" && visual != nil }
        var isConstructionPlan: Bool { kind == WorkflowGateCatalog.constructionPlan }
        var entry: WorkflowGateCatalog.Entry? { WorkflowGateCatalog.entry(kind) }
        /// Approval is offered only for kinds this app knows.
        var isKnown: Bool { entry != nil }
        var isConstruction: Bool { entry?.phase == .construction }
        var reviewPaths: [String] {
            if isDesign { return visual?.paths ?? [] }
            guard entry?.requiresViewing == true, let documentPath else { return [] }
            return [documentPath]
        }
        var subject: String { entry?.subject ?? "a etapa atual" }
        var documentPath: String? { document ?? entry?.document }
        var title: String { WorkflowGateCatalog.title(kind, preparingQuestions: questionRecoveryRevision != nil) }
    }

    struct Batch: Codable {
        let document: String
        let revision: String
        let context: String?
        let questions: [Question]
    }

    struct Question: Codable, Identifiable {
        let id: String
        let text: String
        let options: [Option]
        let answer: String?
        var definition: QuestionDefinition { .init(text: text, options: options) }
    }

    struct QuestionDefinition: Codable, Equatable {
        let text: String
        let options: [Option]
    }

    struct Option: Codable, Identifiable, Equatable {
        let id: String
        let label: String
        let other: Bool?
    }

    struct Answer: Codable {
        let id: String
        var option: String
        var detail: String
    }

    private struct Submission: Encodable {
        let document: String
        let revision: String
        let answers: [Answer]
    }

    private struct ProjectStatus: Decodable {
        let gate: String?
        let gateRevision: String?
        let gateDocument: String?
        let visualReview: Gate.VisualReview?
        let gateApprovalStarted: Bool?
        let journey: ProjectProgress.Journey?
    }

    private struct ReviewDelivery: Codable {
        let identity: String
        let text: String
    }

    private struct DraftConflict: LocalizedError {
        var errorDescription: String? { "O rascunho mudou em outra janela. Confira as respostas atualizadas." }
    }

    enum Delivery: String, Codable { case editing, writing, written, submitted, uncertain }

    struct Draft: Codable {
        var revision: String
        var answers: [Answer] = []
        var delivery: Delivery = .editing
        var savedRevision: String?
        var identity: String?
        var turn: UUID?
        var notice: String?
        var definitions: [String: QuestionDefinition]?
    }

    struct QuestionNavigation {
        var index = 0
        var reviewing = false
        var editingReview = false
    }

    static let questionsPath = "aidlc-docs/inception/requirements/requirement-verification-questions.md"
    nonisolated static let requirementsPath = WorkflowGateCatalog.requirementsPath
    private static var answerWrites: Set<String> = []

    let project: ChatHistoryStore.Project
    let planReview: ConstructionPlanReviewModel
    private let store: ChatHistoryStore
    private var questionDocument = WorkflowDecision.questionsPath
    private var key: String {
        let prefix = "questions:\(project.id.uuidString):\(ProjectProfile.execution.rawValue)"
        return questionDocument == Self.questionsPath ? prefix : "\(prefix):\(questionDocument)"
    }

    @Published private(set) var batch: Batch?
    @Published private(set) var draft: Draft?
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var loading = true
    @Published private(set) var sentReview = false
    @Published private(set) var questionNavigation = QuestionNavigation()
    @Published private(set) var openedReviewDocuments: [String: String] = [:]
    private var loaded = false
    private var questionLoad: UUID?
    private var savedDraftPayload: String?

    init(project: ChatHistoryStore.Project, store: ChatHistoryStore) {
        self.project = project
        self.store = store
        planReview = ConstructionPlanReviewModel(project: project)
    }

    var pending: [Question] { batch?.questions.filter { ($0.answer ?? "").isEmpty } ?? [] }
    var answeredCount: Int { pending.count(where: isAnswered) }
    var allAnswered: Bool { !pending.isEmpty && answeredCount == pending.count }

    func isAnswered(_ question: Question) -> Bool {
        guard let answer = choice(for: question.id),
              let option = question.options.first(where: { $0.id == answer.option }) else { return false }
        return option.other != true || !answer.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func choice(for id: String) -> Answer? { draft?.answers.first { $0.id == id } }

    func showQuestion(_ index: Int) {
        guard !busy, pending.indices.contains(index) else { return }
        questionNavigation = QuestionNavigation(index: index)
    }

    func reviewAnswers() {
        guard !busy, allAnswered else { return }
        questionNavigation.reviewing = true
        questionNavigation.editingReview = false
        error = nil
    }

    func editReviewedAnswer(_ index: Int) {
        guard !busy, questionNavigation.reviewing, pending.indices.contains(index) else { return }
        questionNavigation = QuestionNavigation(index: index, editingReview: true)
    }

    func refreshDraftIfChanged(document: String) async {
        guard !busy, !loading, loaded, questionDocument == document else { return }
        do {
            guard try store.workflowDraft(key) != savedDraftPayload else { return }
            await load(document: document, force: true)
        } catch {
            errorMessage(error)
        }
    }

    func load(document: String, force: Bool = false) async {
        guard !busy, !loaded || force || questionDocument != document else { return }
        if questionDocument != document {
            questionDocument = document
            batch = nil
            draft = nil
            savedDraftPayload = nil
            loaded = false
        }
        let request = UUID()
        questionLoad = request
        loading = true
        defer {
            if questionLoad == request {
                questionLoad = nil
                loading = false
            }
        }
        do {
            let current = try await AIDLCHelper.projectRequest(Batch.self, "questions", workspace: project.path)
            guard !Task.isCancelled, !busy, questionLoad == request else { return }
            guard current.document == document else {
                throw ProjectDocuments.Failure(message: "A etapa de perguntas mudou. Atualize o andamento para ler o documento atual.")
            }
            let previousBatch = batch
            let previousPayload = savedDraftPayload
            savedDraftPayload = try store.workflowDraft(key)
            let changedElsewhere = loaded && previousBatch?.revision == current.revision && previousPayload != savedDraftPayload
            let previous = try decodeDraft(savedDraftPayload)
            batch = current
            if previousBatch?.revision != current.revision { questionNavigation = QuestionNavigation() }
            else if changedElsewhere { questionNavigation = QuestionNavigation(index: questionNavigation.index) }
            if let previous, previous.delivery == .writing, Self.answerWrites.contains(key) {
                draft = previous
            } else if let previous, previous.delivery == .writing, matches(current, previous.answers) {
                try persist(written(previous, revision: current.revision))
            } else if let previous, previous.savedRevision == current.revision {
                draft = previous
            } else if var previous, previous.revision == current.revision {
                if previous.delivery == .writing { previous.delivery = .editing }
                draft = previous
            } else if pending.isEmpty {
                let status = try? await verifyGate("questions", revision: current.revision, document: document)
                guard questionLoad == request, !Task.isCancelled else { return }
                if let delivery = status?.journey?.answerDelivery {
                    let recorded = current.questions.compactMap { item -> Answer? in
                        guard let value = item.answer, !value.isEmpty else { return nil }
                        let parts = value.components(separatedBy: " - ")
                        return Answer(id: item.id, option: parts[0], detail: parts.dropFirst().joined(separator: " - "))
                    }
                    var recovered = written(Draft(revision: current.revision, answers: recorded), revision: current.revision)
                    recovered.delivery = delivery
                    try persist(recovered)
                } else {
                    draft = Draft(revision: current.revision)
                }
            } else {
                var updated = Draft(revision: current.revision)
                if let previous, previous.delivery == .editing {
                    updated.answers = previous.answers.filter { answer in
                        let previousDefinition = previous.definitions?[answer.id]
                            ?? (previousBatch?.revision == previous.revision
                                ? previousBatch?.questions.first(where: { $0.id == answer.id })?.definition : nil)
                        guard let previousDefinition,
                              let new = pending.first(where: { $0.id == answer.id }) else { return false }
                        return previousDefinition == new.definition
                    }
                }
                draft = updated
                if !updated.answers.isEmpty {
                    updated.definitions = definitions(for: updated.answers)
                    do {
                        try persist(updated)
                    } catch {
                        errorMessage(error)
                        return
                    }
                }
            }
            if previousBatch == nil, let previous, previous.revision == current.revision,
               previous.delivery == .editing, !previous.answers.isEmpty,
               let next = pending.firstIndex(where: { !isAnswered($0) }) {
                questionNavigation = QuestionNavigation(index: next)
            }
            loaded = true
            error = changedElsewhere ? DraftConflict().localizedDescription : nil
        } catch {
            if !Task.isCancelled, questionLoad == request {
                errorMessage(error)
                batch = nil
            }
        }
    }

    func choose(_ option: Option, for question: Question) {
        let detail = option.other == true ? (choice(for: question.id)?.detail ?? "") : ""
        storeAnswer(Answer(id: question.id, option: option.id, detail: detail))
    }

    func detail(_ value: String, for question: Question) {
        guard var answer = choice(for: question.id) else { return }
        answer.detail = value
        storeAnswer(answer)
    }

    private func storeAnswer(_ answer: Answer) {
        guard !busy, !loading, var draft, draft.delivery == .editing else { return }
        do {
            let latest = try store.workflowDraft(key)
            let merged = latest != savedDraftPayload
            if merged {
                guard let current = try decodeDraft(latest), current.revision == draft.revision,
                      current.delivery == .editing else { throw DraftConflict() }
                draft = current
                savedDraftPayload = latest
            }
            draft.answers.removeAll { $0.id == answer.id }
            draft.answers.append(answer)
            draft.definitions = definitions(for: draft.answers)
            try persist(draft)
            if merged {
                questionNavigation = QuestionNavigation(index: questionNavigation.index)
                errorMessage(DraftConflict())
            }
        } catch is DraftConflict {
            loading = true
            Task { await refreshConflictingDraft() }
        } catch { errorMessage(error) }
    }

    private func definitions(for answers: [Answer]) -> [String: QuestionDefinition] {
        let ids = Set(answers.map(\.id))
        return Dictionary(uniqueKeysWithValues: pending.filter { ids.contains($0.id) }.map { ($0.id, $0.definition) })
    }

    private func decodeDraft(_ payload: String?) throws -> Draft? {
        guard let payload else { return nil }
        return try JSONDecoder().decode(Draft.self, from: Data(payload.utf8))
    }

    private func persist(_ value: Draft) throws {
        let data = try JSONEncoder().encode(value)
        let payload = String(decoding: data, as: UTF8.self)
        guard try store.replaceWorkflowDraft(payload, key: key, replacing: savedDraftPayload) else { throw DraftConflict() }
        savedDraftPayload = payload
        draft = value
    }

    private func written(_ value: Draft, revision: String) -> Draft {
        var updated = value
        updated.delivery = .written
        updated.savedRevision = revision
        updated.notice = "Preenchi os campos [Answer] em \(questionDocument), revisão \(revision). Leia as respostas e siga a etapa atual até a próxima decisão humana."
        return updated
    }

    private func notice(for value: Draft) -> String {
        value.notice ?? "Preenchi os campos [Answer] em \(Self.questionsPath). Leia as respostas e continue até a revisão formal dos requisitos."
    }

    func submit(_ session: ConversationViewModel) async {
        guard !busy, allAnswered, var draft, draft.delivery == .editing,
              let identity = session.workflowIdentity(for: project.id), let attempt = session.readyAttempt else { return }
        let reviewedPayload = savedDraftPayload
        busy = true
        var ownsWrite = false
        defer {
            if ownsWrite { Self.answerWrites.remove(key) }
            busy = false
        }
        do {
            error = nil
            try await verifyGate("questions", revision: draft.revision, document: questionDocument)
            guard session.workflowIdentity(for: project.id) == identity, session.readyAttempt == attempt else { return }
            guard savedDraftPayload == reviewedPayload, try store.workflowDraft(key) == reviewedPayload else {
                await refreshConflictingDraft()
                return
            }
            draft.identity = identity
            draft.delivery = .writing
            try persist(draft)
            Self.answerWrites.insert(key)
            ownsWrite = true
            let payload = try JSONEncoder().encode(Submission(document: questionDocument, revision: draft.revision, answers: draft.answers))
            let saved = try await AIDLCHelper.projectRequest(Batch.self, "answers", workspace: project.path, payload: payload)
            draft = written(draft, revision: saved.revision)
            try persist(draft)
            batch = saved
            try notify(session, using: draft, attempt: attempt)
        } catch {
            let message = error.localizedDescription
            // A crash or a lost helper response may have happened after the file write.
            if ownsWrite, self.draft?.delivery == .writing,
               let current = try? await AIDLCHelper.projectRequest(Batch.self, "questions", workspace: project.path),
               current.document == questionDocument {
                batch = current
                if matches(current, draft.answers) {
                    draft = written(draft, revision: current.revision)
                } else if current.revision == draft.revision {
                    draft.delivery = .editing
                } else {
                    draft = Draft(revision: current.revision)
                }
                try? persist(draft)
            } else if error is DraftConflict {
                await refreshConflictingDraft()
                return
            }
            self.error = message
        }
    }

    private func refreshConflictingDraft() async {
        busy = false
        await load(document: questionDocument, force: true)
        questionNavigation = QuestionNavigation(index: questionNavigation.index)
        if error == nil { errorMessage(DraftConflict()) }
    }

    func retryNotice(_ session: ConversationViewModel) async {
        guard !busy, var draft, [.written, .uncertain].contains(draft.delivery),
              let attempt = session.readyAttempt else { return }
        busy = true
        defer { busy = false }
        do {
            let current = try await AIDLCHelper.projectRequest(Batch.self, "questions", workspace: project.path)
            guard current.document == questionDocument, current.revision == draft.savedRevision,
                  matches(current, draft.answers) else {
                throw ProjectDocuments.Failure(message: "O arquivo de respostas mudou. Confira o documento antes de avisar o agente.")
            }
            try await verifyGate("questions", revision: current.revision, document: current.document)
            if let audit = try? await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "read", workspace: project.path, ["aidlc-docs/audit.md"]),
               String(decoding: audit.data, as: UTF8.self).contains(notice(for: draft)) {
                draft.delivery = .submitted
                try persist(draft)
                return
            }
            if session.target?.project?.journey == true && draft.delivery == .uncertain {
                let continuation = "Retome a etapa atual usando as respostas já gravadas em \(current.document), revisão \(current.revision). " +
                    "Confira o andamento e produza somente a revisão humana pendente."
                guard let turn = session.send(continuation, intent: intent("questions", revision: current.revision, operation: "resume-answers", repeatable: false)) else {
                    throw ProjectDocuments.Failure(message: "As respostas continuam gravadas. Tente retomar após a conexão.")
                }
                draft.turn = turn
                try persist(draft)
            } else {
                try notify(session, using: draft, attempt: attempt)
            }
        } catch { errorMessage(error) }
    }

    private func notify(_ session: ConversationViewModel, using value: Draft, attempt: UUID) throws {
        guard let identity = session.workflowIdentity(for: project.id),
              identity == value.identity || session.target?.project?.journey == true,
              session.readyAttempt == attempt else {
            throw ProjectDocuments.Failure(message: "Retome a sessão original para avisar sobre as respostas gravadas.")
        }
        var draft = value
        draft.delivery = .uncertain
        try persist(draft)
        guard let revision = draft.savedRevision,
              let turn = session.send(notice(for: draft), intent: intent("questions", revision: revision, operation: "answer")) else {
            throw ProjectDocuments.Failure(message: "As respostas estão gravadas. O aviso ainda não foi confirmado.")
        }
        draft.turn = turn
        try persist(draft)
    }

    func confirmNotice(_ turn: ConversationViewModel.CompletedTurn?) {
        guard let turn, !turn.cancelled, !turn.failed, var draft,
              draft.delivery == .uncertain, draft.turn == turn.id else { return }
        draft.delivery = .submitted
        do { try persist(draft) } catch { errorMessage(error) }
    }

    private func reviewKey(_ revision: String, gate: Gate) -> String {
        let scope = gate.isConstructionPlan ? "construction-review" : "review"
        return "\(scope):\(project.id.uuidString):\(revision)"
    }
    private func designKey(_ revision: String) -> String { "design-review:\(project.id.uuidString):\(revision)" }

    private func intent(_ gate: String, revision: String, operation: String, repeatable: Bool = true) -> ConversationViewModel.StageIntent {
        let key = repeatable ? "\(gate):\(revision):\(operation)" : UUID().uuidString
        return ConversationViewModel.StageIntent(id: key, gate: gate, revision: revision, operation: operation)
    }

    private func reviewIdentity(_ session: ConversationViewModel) -> String? {
        guard let context = session.target?.historyKey, let identity = session.workflowIdentity(for: project.id) else { return nil }
        return "\(context):\(identity)"
    }

    func markReviewDocumentViewed(_ path: String, revision: String) {
        if openedReviewDocuments[path] != revision { openedReviewDocuments[path] = revision }
    }

    func hasViewedReview(_ gate: Gate) -> Bool {
        guard let revision = gate.revision, !gate.reviewPaths.isEmpty else { return false }
        return gate.reviewPaths.allSatisfy { openedReviewDocuments[$0] == revision }
    }

    func loadReview(_ gate: Gate) {
        error = nil
        sentReview = false
        guard let revision = gate.revision else { return }
        if gate.visual?.approved == true || gate.approvalStarted { sentReview = true; return }
        do { sentReview = try store.workflowDraft(gate.isDesign ? designKey(revision) : reviewKey(revision, gate: gate)) != nil }
        catch { errorMessage(error) }
    }

    @discardableResult
    func review(_ session: ConversationViewModel, gate: Gate, changes: String? = nil, includeStories: Bool = false) async -> Bool {
        guard !sentReview, !busy, let revision = gate.revision,
              let identity = reviewIdentity(session), let attempt = session.readyAttempt else { return false }
        guard !gate.isConstructionPlan || changes == nil else { return false }
        guard !gate.isConstruction || session.target?.project?.construction == true else { return false }
        if !gate.reviewPaths.isEmpty && changes == nil && !hasViewedReview(gate) { return false }
        busy = true
        defer { busy = false }
        do {
            let state = try await verifyGate(gate.kind, revision: revision)
            guard reviewIdentity(session) == identity, session.readyAttempt == attempt else { return false }
            if gate.isDesign {
                if state.visualReview?.approved == true { sentReview = true; return false }
                if let changes {
                    return session.send("Solicito ajustes no design da aplicação (revisão \(revision)): \(changes). Mantenha Application Design em revisão.",
                                        intent: intent(gate.kind, revision: revision, operation: "adjust", repeatable: false)) != nil
                }
                let claimed = try store.claimWorkflowDecision(identity, key: designKey(revision))
                sentReview = true
                return claimed && sendDesignApproval(session, revision: revision)
            }
            if changes == nil && !gate.isKnown { return false }
            let text = changes.map { WorkflowGateCatalog.adjustmentText(document: gate.documentPath, revision: revision, changes: $0) }
                ?? WorkflowGateCatalog.approvalText(kind: gate.kind, document: gate.documentPath, revision: revision,
                                                    unit: gate.unit, includeStories: includeStories)
            guard let text else { return false }
            if changes == nil {
                let delivery = try JSONEncoder().encode(ReviewDelivery(identity: identity, text: text))
                let claimed = try store.claimWorkflowDecision(String(decoding: delivery, as: UTF8.self), key: reviewKey(revision, gate: gate))
                sentReview = true
                guard claimed else { return false }
            }
            return session.send(text, intent: intent(gate.kind, revision: revision,
                                                      operation: changes == nil ? "approve" : "adjust", repeatable: changes == nil)) != nil
        } catch { errorMessage(error) }
        return false
    }

    func retryReview(_ session: ConversationViewModel, gate: Gate) async {
        guard gate.visual?.approved != true, !busy, let revision = gate.revision,
              let identity = reviewIdentity(session), let attempt = session.readyAttempt else { return }
        guard !gate.isConstruction || session.target?.project?.construction == true else { return }
        busy = true
        defer { busy = false }
        do {
            error = nil
            let state = try await verifyGate(gate.kind, revision: revision)
            guard state.visualReview?.approved != true,
                  reviewIdentity(session) == identity, session.readyAttempt == attempt else { return }
            if state.gateApprovalStarted == true {
                throw ProjectDocuments.Failure(message: "Confira a auditoria e atualize o andamento para reconciliar esta aprovação.")
            }
            let stored = try store.workflowDraft(gate.isDesign ? designKey(revision) : reviewKey(revision, gate: gate))
            if gate.isDesign, stored == identity {
                _ = sendDesignApproval(session, revision: revision)
            } else if !gate.isDesign, let stored,
                      let delivery = try? JSONDecoder().decode(ReviewDelivery.self, from: Data(stored.utf8)),
                      delivery.identity == identity {
                _ = session.send(delivery.text, intent: intent(gate.kind, revision: revision, operation: "approve"))
            } else {
                throw ProjectDocuments.Failure(message: "Retome a sessão original para confirmar o envio da aprovação.")
            }
        } catch { errorMessage(error) }
    }

    private func sendDesignApproval(_ session: ConversationViewModel, revision: String) -> Bool {
        guard let text = WorkflowGateCatalog.approvalText(kind: "design", document: "", revision: revision),
              session.send(text, intent: intent("design", revision: revision, operation: "approve")) != nil else {
            error = "A aprovação foi guardada localmente. O envio à sessão ainda precisa de confirmação."
            return false
        }
        return true
    }

    func sendManualAnswer(_ answer: String, document: String, revision: String?, in session: ConversationViewModel) -> Bool {
        guard session.workflowIdentity(for: project.id) != nil, !busy, let revision else { return false }
        let text = "Registre esta resposta às perguntas em \(document) e aguarde a decisão humana da próxima revisão.\n\n"
            + answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return session.send(text, intent: intent("questions", revision: revision, operation: "answer", repeatable: false)) != nil
    }

    func notifyAboutExistingAnswers(document: String, revision: String?, in session: ConversationViewModel) {
        guard session.workflowIdentity(for: project.id) != nil, !busy, let revision else { return }
        let notice = "Consulte as respostas já preenchidas em \(document). Indique as pendências, se houver, e aguarde a revisão humana."
        _ = session.send(notice, intent: intent("questions", revision: revision, operation: "answer", repeatable: false))
    }

    /// Asks the agent to prepare the missing document of the current stop. It records no decision.
    func requestReviewDocument(_ gate: Gate, in session: ConversationViewModel) {
        guard gate.kind != WorkflowGateCatalog.questions, let revision = gate.reviewRecoveryRevision,
              !busy, session.permissions.isEmpty, session.workflowIdentity(for: project.id) != nil else { return }
        let document = gate.documentPath.map { " em \($0)" } ?? ""
        let message = "Prepare o documento da revisão atual\(document), seguindo as regras do AI-DLC para esta etapa. " +
            "Mantenha a etapa e as decisões registradas, atualize o andamento para aguardar a revisão e aguarde minha decisão."
        _ = session.send(message, intent: intent(gate.kind, revision: revision, operation: "prepare-review", repeatable: false))
    }

    func requestQuestionDocument(_ gate: Gate, in session: ConversationViewModel) {
        guard gate.kind == "questions", let document = gate.document, let revision = gate.questionRecoveryRevision,
              !busy, session.permissions.isEmpty, session.workflowIdentity(for: project.id) != nil else { return }
        let message = "Prepare o documento de perguntas da etapa atual em \(document). Use as regras do AI-DLC, cabeçalhos '## Question N', " +
            "alternativas com letra e campos '[Answer]:' em branco. Mantenha a etapa e as decisões registradas. " +
            "Grave apenas esse documento e aguarde minhas respostas."
        _ = session.send(message, intent: intent(gate.kind, revision: revision, operation: "prepare-questions", repeatable: false))
    }

    @discardableResult private func verifyGate(_ gate: String, revision: String, document: String? = nil) async throws -> ProjectStatus {
        let state = try await AIDLCHelper.projectRequest(ProjectStatus.self, "status", workspace: project.path)
        guard state.gate == gate, state.gateRevision == revision, document == nil || state.gateDocument == document else {
            throw ProjectDocuments.Failure(message: "O workflow ou o documento mudou. Atualize o andamento e confira a versão atual.")
        }
        return state
    }

    private func matches(_ batch: Batch, _ answers: [Answer]) -> Bool {
        !answers.isEmpty && answers.allSatisfy { button in
            let detail = button.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let answer = detail.isEmpty ? button.option : "\(button.option) - \(detail)"
            return batch.questions.first(where: { $0.id == button.id })?.answer == answer
        }
    }

    private func errorMessage(_ error: Error) { self.error = error.localizedDescription }
}

struct WorkflowDecisionCard: View {
    private struct LoadTrigger: Equatable {
        let gate: WorkflowDecision.Gate
        let waitingForPreviousWrite: Bool
    }

    let gate: WorkflowDecision.Gate
    @ObservedObject var decision: WorkflowDecision
    @ObservedObject var session: ConversationViewModel
    let openArtifact: (String) -> Void
    var approvalBlocked = false

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @State private var collapsed = false
    @State private var requestingChanges = false
    @State private var changes = ""
    @State private var manualAnswer = ""

    private var canSend: Bool {
        session.workflowIdentity(for: decision.project.id) != nil && session.permissions.isEmpty && !decision.busy
    }
    private var questionIndex: Int { min(decision.questionNavigation.index, max(decision.pending.count - 1, 0)) }

    var body: some View {
        let trigger = LoadTrigger(gate: gate, waitingForPreviousWrite: gate.kind == "questions" && decision.busy
                                  && gate.document != decision.batch?.document)
        ChatDecisionFrame(title: gate.title, collapsed: $collapsed) {
            if gate.kind == "questions" { questions } else { review }
            if let error = decision.error, gate.questionRecoveryRevision == nil {
                Label(error, systemImage: "exclamationmark.circle")
            }
        }
        .task(id: trigger) {
            if gate.kind == "questions" {
                if gate.questionRecoveryRevision == nil, !trigger.waitingForPreviousWrite, let document = gate.document {
                    await decision.load(document: document, force: true)
                }
            } else {
                decision.loadReview(gate)
            }
        }
        .onChange(of: appearsActive) { active in
            guard active, gate.kind == "questions", gate.questionRecoveryRevision == nil, let document = gate.document else { return }
            Task { await decision.refreshDraftIfChanged(document: document) }
        }
    }

    @ViewBuilder private var questions: some View {
        if let issue = gate.issue { Label(issue, systemImage: "exclamationmark.circle") }
        if gate.questionRecoveryRevision != nil {
            Button(session.target?.project?.journey == true ? "Pedir ao agente para preparar as perguntas" : "Pedir perguntas ao agente") { decision.requestQuestionDocument(gate, in: session) }
                .buttonStyle(.borderedProminent)
                .disabled(!canSend)
            Button("Abrir estado do AI-DLC") { openArtifact(WorkspaceDocument.workflowStatePath) }
                .buttonStyle(.link)
        } else if let document = gate.document {
            questionForm(document)
            if session.target?.project?.journey == true {
                Button("Ver documento") { openArtifact(document) }.buttonStyle(.link)
            }
        } else {
            Button("Abrir estado do AI-DLC") { openArtifact(WorkspaceDocument.workflowStatePath) }
        }
    }

    @ViewBuilder private func questionForm(_ document: String) -> some View {
        if decision.loading || (decision.batch != nil && decision.batch?.document != document) {
            ProgressView("Lendo perguntas…")
        } else if decision.draft?.delivery == .writing {
            if !decision.busy {
                Text("Confira o estado da gravação das respostas.")
                Button("Atualizar respostas") { Task { await decision.load(document: document, force: true) } }
            }
        } else if let delivery = decision.draft?.delivery, delivery != .editing {
            let managed = session.target?.project?.journey == true
            Text(delivery == .submitted ? "Respostas gravadas. Aguarde a revisão da etapa." :
                 delivery == .uncertain && managed ? "As respostas estão gravadas. A entrega anterior ficou sem confirmação." :
                 "As respostas estão prontas para o agente.")

            HStack {
                if !managed { Button("Abrir perguntas") { openArtifact(document) } }
                if delivery == .written || delivery == .uncertain {
                    Button(managed && delivery == .uncertain ? "Retomar com respostas salvas" : "Confirmar envio") { Task { await decision.retryNotice(session) } }
                        .disabled(!canSend)
                }
            }
        } else if let question = decision.pending.dropFirst(questionIndex).first {
            questionProgress
            if let context = decision.batch?.context, !context.isEmpty {
                DisclosureGroup("Contexto do documento") {
                    ScrollView { questionMarkdown(context) }
                        .frame(maxHeight: 150)
                }
                .id(document)
            }
            if decision.questionNavigation.reviewing {
                Text("Revise suas respostas").font(AppTypography.label)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(decision.pending.enumerated()), id: \.element.id) { position, item in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 3) {
                                    questionMarkdown(item.text)
                                    if let answer = decision.choice(for: item.id) {
                                        if answer.detail.isEmpty {
                                            let label = item.options.first { $0.id == answer.option }?.label ?? answer.option
                                            Text(ChatMarkdown.inlineLabel(label)).font(AppTypography.label)
                                        } else {
                                            Text(verbatim: answer.detail).font(AppTypography.label)
                                        }
                                    }
                                }
                                Spacer()
                                Button("Editar") {
                                    decision.editReviewedAnswer(position)
                                }
                                .buttonStyle(.link)
                                .disabled(decision.busy)
                                .accessibilityLabel("Editar resposta da pergunta \(item.id)")
                                .accessibilityIdentifier("workflow-review-edit-\(item.id)")
                            }
                            .accessibilityElement(children: .contain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                HStack {
                    Button("Voltar") { decision.showQuestion(questionIndex) }
                    Spacer()
                    Button("Enviar respostas") { Task { await decision.submit(session) } }
                        .buttonStyle(.borderedProminent).disabled(!canSend || !decision.allAnswered)
                }
            } else {
                Text("Pergunta \(questionIndex + 1) de \(decision.pending.count)").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        questionMarkdown(question.text)
                        ForEach(question.options) { option in
                            let selected = decision.choice(for: question.id)?.option == option.id
                            Button { decision.choose(option, for: question) } label: {
                                Label {
                                    Text(ChatMarkdown.inlineLabel(option.label))
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(WorkspaceButtonStyle(selected: selected))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("workflow-option-\(option.id)")
                        }
                        if let answer = decision.choice(for: question.id),
                           question.options.first(where: { $0.id == answer.option })?.other == true {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Detalhe da resposta").font(AppTypography.label)
                                TextField("Descreva a resposta", text: Binding(get: { answer.detail },
                                          set: { decision.detail($0, for: question) }))
                                    .accessibilityLabel("Detalhe da resposta")
                                    .accessibilityIdentifier("workflow-other")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
                .id(question.id)
                .disabled(decision.busy)
                HStack {
                    if decision.questionNavigation.editingReview {
                        Spacer()
                        if let missing = decision.pending.firstIndex(where: { !decision.isAnswered($0) }), missing != questionIndex {
                            Button("Responder pendências") { decision.showQuestion(missing) }
                                .accessibilityIdentifier("workflow-remaining")
                        }
                        Button("Voltar à revisão", action: decision.reviewAnswers)
                            .disabled(!decision.allAnswered)
                    } else {
                        if questionIndex > 0 { Button("Voltar") { decision.showQuestion(questionIndex - 1) } }
                        Spacer()
                        if questionIndex + 1 < decision.pending.count {
                            Button("Próxima") { decision.showQuestion(questionIndex + 1) }
                        } else if let missing = decision.pending.firstIndex(where: { !decision.isAnswered($0) }), missing != questionIndex {
                            Button("Responder pendências") { decision.showQuestion(missing) }
                                .accessibilityIdentifier("workflow-remaining")
                        }
                        if decision.allAnswered || questionIndex + 1 == decision.pending.count {
                            Button("Revisar respostas", action: decision.reviewAnswers)
                                .buttonStyle(.borderedProminent)
                                .disabled(!decision.allAnswered)
                        }
                    }
                }
                .disabled(decision.busy)
            }
        } else if session.target?.project?.journey == true {
            if decision.batch == nil {
                Button("Reler perguntas") { Task { await decision.load(document: document, force: true) } }
            } else {
                Text("Já há respostas neste documento. Confira o andamento antes de continuar.")
            }
        } else {
            Button("Abrir perguntas") { openArtifact(document) }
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
            Button("Reler perguntas") { Task { await decision.load(document: document, force: true) } }
        }
    }

    private func questionMarkdown(_ source: String) -> some View {
        ChatMarkdownView(source: source, dark: colorScheme == .dark, hideHTMLComments: true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var questionProgress: some View {
        let total = decision.pending.count
        let answered = decision.answeredCount
        return HStack(spacing: 8) {
            Label("\(answered) de \(total) respondidas", systemImage: "list.bullet.clipboard")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("workflow-answer-progress")
            ProgressView(value: Double(answered), total: Double(total))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var review: some View {
        if gate.approvalStarted {
            Text("O envio da aprovação foi iniciado. Confira a auditoria e atualize o andamento antes de decidir novamente.")
                .accessibilityIdentifier("construction-approval-started")
            Text("Confira a tentativa anterior antes de substituir o plano ou iniciar outra revisão.")
                .foregroundStyle(AppTypography.secondaryText)
            HStack {
                Button("Abrir auditoria") { openArtifact("aidlc-docs/audit.md") }
                if let path = gate.document { revealPlan(path) }
            }
        } else if decision.sentReview {
            if gate.visual?.approved != true {
                Text("Aprovação registrada no app. Aguardando confirmação na auditoria do AI-DLC.")
                Button("Confirmar envio da aprovação") { Task { await decision.retryReview(session, gate: gate) } }
                    .disabled(!canSend)
            } else {
                Text("Decisão enviada. Aguardando o próximo estado do AI-DLC.")
            }
        } else {
            if gate.isDesign {
                if let issue = gate.issue { Label(issue, systemImage: "exclamationmark.circle") }
                ForEach(gate.visual?.paths ?? [], id: \.self) { path in
                    let name = (path as NSString).lastPathComponent
                    Button(path == WorkspaceDocument.prototypePath ? "Abrir protótipo" :
                           WorkspaceDocument.isDiagram(path) ? "Abrir diagrama · \(name)" :
                           gate.visual?.documents != nil ? "Abrir \(name)" : "Abrir design") {
                        openArtifact(path)
                    }
                }
                if gate.visual != nil && !decision.hasViewedReview(gate) {
                    Text("Abra os artefatos desta revisão para liberar a aprovação. Você também pode revisar a fonte do diagrama.").foregroundStyle(.secondary)
                }
            } else if gate.isConstructionPlan {
                if let issue = gate.issue { Label(issue, systemImage: "exclamationmark.circle") }
                if let path = gate.document {
                    Button("Abrir plano da unidade") { openArtifact(path) }
                    revealPlan(path)
                    if !decision.hasViewedReview(gate) {
                        Text("Abra o plano desta revisão para liberar a aprovação.").foregroundStyle(.secondary)
                    }
                } else {
                    Button("Abrir estado do AI-DLC") { openArtifact(WorkspaceDocument.workflowStatePath) }
                }
            } else {
                if let issue = gate.issue { Label(issue, systemImage: "exclamationmark.circle") }
                if gate.revision == nil, gate.reviewRecoveryRevision != nil {
                    Button("Pedir ao agente para preparar o documento") { decision.requestReviewDocument(gate, in: session) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSend || (gate.isConstruction && session.target?.project?.construction != true))
                        .accessibilityIdentifier("workflow-prepare-review")
                }
                if let path = gate.documentPath {
                    Button(gate.kind == "review" ? "Abrir requisitos" : "Abrir documento") { openArtifact(path) }
                    if !gate.reviewPaths.isEmpty && !decision.hasViewedReview(gate) {
                        Text("Abra o documento desta revisão para liberar a aprovação.").foregroundStyle(.secondary)
                    }
                } else {
                    Button("Abrir estado do AI-DLC") { openArtifact(WorkspaceDocument.workflowStatePath) }
                }
                if !gate.isKnown {
                    Text("Esta versão do app não conhece a etapa \(gate.kind). Confira o documento e use a conversa para orientar o agente.")
                        .foregroundStyle(.secondary)
                }
            }
            if requestingChanges {
                TextField("Quais ajustes são necessários?", text: $changes)
                    .accessibilityIdentifier("workflow-review-changes")
                Button("Enviar pedido de ajustes") {
                    Task {
                        if await decision.review(session, gate: gate, changes: changes) {
                            requestingChanges = false
                            changes = ""
                        }
                    }
                }
                    .disabled(!canSend || gate.revision == nil || changes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { reviewActions }
                    VStack(alignment: .leading) { reviewActions }
                }
            }
        }
    }

    private func revealPlan(_ path: String) -> some View {
        Button("Mostrar plano no Finder") {
            let root = URL(fileURLWithPath: decision.project.path, isDirectory: true)
            NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(path)])
        }
        .buttonStyle(.link)
        .help("Abra o arquivo de plano para editar. Em seguida, atualize o andamento para revisar a nova versão.")
    }

    @ViewBuilder private var reviewActions: some View {
        if !gate.isConstructionPlan {
            Button("Pedir ajustes") { requestingChanges = true }.disabled(gate.isDesign && gate.revision == nil)
        }
        if gate.kind == "review" && (gate.offersStories || session.latestAnswer?.localizedCaseInsensitiveContains("Add User Stories") == true
            || session.latestAnswer?.localizedCaseInsensitiveContains("Incluir histórias") == true) {
            Button("Incluir histórias") { Task { await decision.review(session, gate: gate, includeStories: true) } }
                .disabled(!canSend || gate.revision == nil)
        }
        if gate.isKnown {
            Button(gate.isDesign ? "Aprovar design" : gate.isConstructionPlan ? "Aprovar plano e continuar" : "Aprovar e continuar") {
                Task { await decision.review(session, gate: gate) }
            }
                .buttonStyle(.borderedProminent)
                .disabled(approvalBlocked || !canSend || gate.revision == nil || (!gate.reviewPaths.isEmpty && !decision.hasViewedReview(gate))
                          || (gate.isConstruction && session.target?.project?.construction != true))
        }
    }
}
