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
