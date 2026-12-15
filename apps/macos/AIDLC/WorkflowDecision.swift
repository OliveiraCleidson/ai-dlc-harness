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
        var isDesign: Bool { kind == "design" }
        var subject: String {
            switch kind {
            case "plan": "o plano do workflow"
            case "units": "a divisão em unidades"
            case "design": "o design da aplicação"
            default: "os requisitos"
            }
        }
        var documentPath: String {
            if let document { return document }
            return switch kind {
            case "plan": "aidlc-docs/inception/plans/execution-plan.md"
            case "units": "aidlc-docs/inception/application-design/unit-of-work.md"
            case "design": "aidlc-docs/inception/application-design/application-design.md"
            default: WorkflowDecision.requirementsPath
            }
        }
        var title: String {
            switch kind {
            case "questions": "Responder perguntas"
            case "plan": "Revisar plano"
            case "units": "Revisar unidades"
            case "design": "Revisar design"
            default: "Revisar requisitos"
            }
        }
    }

    struct Batch: Codable {
        let revision: String
        let questions: [Question]
    }

    struct Question: Codable, Identifiable {
        let id: String
        let text: String
        let options: [Option]
        let answer: String?
    }

    struct Option: Codable, Identifiable {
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
        let revision: String
        let answers: [Answer]
    }

    private struct ProjectStatus: Decodable {
        let gate: String?
        let gateRevision: String?
        let visualReview: Gate.VisualReview?
    }

    private struct ReviewDelivery: Codable {
        let identity: String
        let text: String
    }

    enum Delivery: String, Codable { case editing, writing, written, submitted, uncertain }

    struct Draft: Codable {
        var revision: String
        var answers: [Answer] = []
        var delivery: Delivery = .editing
        var savedRevision: String?
        var identity: String?
        var turn: UUID?
    }

    static let questionsPath = "aidlc-docs/inception/requirements/requirement-verification-questions.md"
    nonisolated static let requirementsPath = "aidlc-docs/inception/requirements/requirements.md"

    let project: ChatHistoryStore.Project
    private let store: ChatHistoryStore
    private var key: String { "questions:\(project.id.uuidString):\(ProjectProfile.execution.rawValue)" }
    private var notice: String {
        "Preenchi os campos [Answer] em \(Self.questionsPath). Leia as respostas e continue até a revisão formal dos requisitos."
    }

    @Published private(set) var batch: Batch?
    @Published private(set) var draft: Draft?
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var loading = true
    @Published private(set) var sentReview = false
    @Published private var openedDesign: [String: String] = [:]
    private var loaded = false

    init(project: ChatHistoryStore.Project, store: ChatHistoryStore) {
        self.project = project
        self.store = store
    }

    var pending: [Question] { batch?.questions.filter { ($0.answer ?? "").isEmpty } ?? [] }
    var allAnswered: Bool {
        !pending.isEmpty && pending.allSatisfy { question in
            guard let answer = choice(for: question.id),
                  let option = question.options.first(where: { $0.id == answer.option }) else { return false }
            return option.other != true || !answer.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func choice(for id: String) -> Answer? { draft?.answers.first { $0.id == id } }

    func load(force: Bool = false) async {
        guard !busy, !loaded || force else { return }
        loading = true
        defer { loading = false }
        do {
            let current = try await ProjectDocuments.request(Batch.self, "questions", project: project)
            guard !Task.isCancelled, !busy else { return }
            var previous: Draft?
            if let saved = try store.workflowDraft(key) {
                previous = try JSONDecoder().decode(Draft.self, from: Data(saved.utf8))
            }
            batch = current
            if var previous, previous.delivery == .writing, matches(current, previous.answers) {
                previous.delivery = .written
                previous.savedRevision = current.revision
                try persist(previous)
            } else if let previous, previous.savedRevision == current.revision {
                draft = previous
            } else if let previous, previous.revision == current.revision {
                var editing = previous
                editing.delivery = .editing
                draft = editing
            } else {
                draft = Draft(revision: current.revision)
            }
            loaded = true
            error = nil
        } catch {
            if !Task.isCancelled {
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
        guard var draft, draft.delivery == .editing else { return }
        draft.answers.removeAll { $0.id == answer.id }
        draft.answers.append(answer)
        do { try persist(draft) } catch { errorMessage(error) }
    }

    private func persist(_ value: Draft) throws {
        let data = try JSONEncoder().encode(value)
        try store.saveWorkflowDraft(String(decoding: data, as: UTF8.self), key: key)
        draft = value
    }

    func submit(_ session: ConversationViewModel) async {
        guard !busy, allAnswered, var draft, draft.delivery == .editing,
              let identity = session.workflowIdentity(for: project.id), let attempt = session.readyAttempt else { return }
        busy = true
        defer { busy = false }
        do {
            error = nil
            try await verifyGate("questions", revision: draft.revision)
            guard session.workflowIdentity(for: project.id) == identity, session.readyAttempt == attempt else { return }
            draft.identity = identity
            draft.delivery = .writing
            try persist(draft)
            let payload = try JSONEncoder().encode(Submission(revision: draft.revision, answers: draft.answers))
            let saved = try await ProjectDocuments.request(Batch.self, "answers", project: project, payload: payload)
            draft.savedRevision = saved.revision
            draft.delivery = .written
            try persist(draft)
            batch = saved
            try notify(session, using: draft, attempt: attempt)
        } catch {
            let message = error.localizedDescription
            // A crash or a lost helper response may have happened after the file write.
            if self.draft?.delivery == .writing,
               let current = try? await ProjectDocuments.request(Batch.self, "questions", project: project) {
                batch = current
                if matches(current, draft.answers) {
                    draft.savedRevision = current.revision
                    draft.delivery = .written
                } else if current.revision == draft.revision {
                    draft.delivery = .editing
                } else {
                    draft = Draft(revision: current.revision)
                }
                try? persist(draft)
            }
            self.error = message
        }
    }

    func retryNotice(_ session: ConversationViewModel) async {
        guard !busy, var draft, [.written, .uncertain].contains(draft.delivery),
              let attempt = session.readyAttempt else { return }
        busy = true
        defer { busy = false }
        do {
            let current = try await ProjectDocuments.request(Batch.self, "questions", project: project)
            guard current.revision == draft.savedRevision, matches(current, draft.answers) else {
                throw ProjectDocuments.Failure(message: "O arquivo de respostas mudou. Confira o documento antes de avisar o agente.")
            }
            try await verifyGate("questions", revision: current.revision)
            if let audit = try? await ProjectDocuments.request(ProjectDocuments.File.self, "read", project: project, ["aidlc-docs/audit.md"]),
               String(decoding: audit.data, as: UTF8.self).contains(notice) {
                draft.delivery = .submitted
                try persist(draft)
                return
            }
            try notify(session, using: draft, attempt: attempt)
        } catch { errorMessage(error) }
    }

    private func notify(_ session: ConversationViewModel, using value: Draft, attempt: UUID) throws {
        guard let identity = session.workflowIdentity(for: project.id), identity == value.identity,
              session.readyAttempt == attempt else {
            throw ProjectDocuments.Failure(message: "Retome a sessão original para avisar sobre as respostas gravadas.")
        }
        var draft = value
        draft.delivery = .uncertain
        try persist(draft)
        guard let revision = draft.savedRevision,
              let turn = session.send(notice, intent: intent("questions", revision: revision, operation: "answer")) else {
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

    private func reviewKey(_ revision: String) -> String { "review:\(project.id.uuidString):\(revision)" }
    private func designKey(_ revision: String) -> String { "design-review:\(project.id.uuidString):\(revision)" }

    private func intent(_ gate: String, revision: String, operation: String, repeatable: Bool = true) -> ConversationViewModel.StageIntent {
        let key = repeatable ? "\(gate):\(revision):\(operation)" : UUID().uuidString
        return ConversationViewModel.StageIntent(id: key, gate: gate, revision: revision, operation: operation)
    }

    private func reviewIdentity(_ session: ConversationViewModel) -> String? {
        guard let context = session.target?.historyKey, let identity = session.workflowIdentity(for: project.id) else { return nil }
        return "\(context):\(identity)"
    }

    func markDesignViewed(_ path: String, revision: String) {
        if openedDesign[path] != revision { openedDesign[path] = revision }
    }

    func hasViewedDesign(_ gate: Gate) -> Bool {
        guard let visual = gate.visual, let revision = gate.revision else { return false }
        return visual.paths.allSatisfy { openedDesign[$0] == revision }
    }

    func loadReview(_ gate: Gate) {
        error = nil
        sentReview = false
        guard let revision = gate.revision else { return }
        if gate.visual?.approved == true { sentReview = true; return }
        do { sentReview = try store.workflowDraft(gate.isDesign ? designKey(revision) : reviewKey(revision)) != nil }
        catch { errorMessage(error) }
    }

    @discardableResult
    func review(_ session: ConversationViewModel, gate: Gate, changes: String? = nil, includeStories: Bool = false) async -> Bool {
        guard !sentReview, !busy, let revision = gate.revision,
              let identity = reviewIdentity(session), let attempt = session.readyAttempt else { return false }
        if gate.isDesign && changes == nil && !hasViewedDesign(gate) { return false }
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
            let approval = gate.kind == "review" && includeStories
                ? "Aprovo explicitamente os requisitos de \(Self.requirementsPath) e escolho incluir a etapa User Stories."
                : "Aprovo explicitamente \(gate.subject) de \(gate.documentPath). Registre a aprovação em aidlc-docs/audit.md e prossiga apenas nas etapas aplicáveis de Inception."
            let text = changes.map { "Solicito ajustes em \(gate.documentPath): \($0)" } ?? approval
            if changes == nil {
                let delivery = try JSONEncoder().encode(ReviewDelivery(identity: identity, text: text))
                let claimed = try store.claimWorkflowDecision(String(decoding: delivery, as: UTF8.self), key: reviewKey(revision))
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
        busy = true
        defer { busy = false }
        do {
            error = nil
            let state = try await verifyGate(gate.kind, revision: revision)
            guard state.visualReview?.approved != true,
                  reviewIdentity(session) == identity, session.readyAttempt == attempt else { return }
            let stored = try store.workflowDraft(gate.isDesign ? designKey(revision) : reviewKey(revision))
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
        let text = "Aprovo explicitamente o design da aplicação na revisão \(revision). " +
            "Registre a decisão em aidlc-docs/audit.md, incluindo em linha própria <!-- aidlc-design-approved:\(revision) -->. " +
            "Reaproveite a decisão se já estiver registrada. Prossiga apenas nas etapas aplicáveis de Inception e pare antes de Construction."
        guard session.send(text, intent: intent("design", revision: revision, operation: "approve")) != nil else {
            error = "A aprovação foi guardada localmente. O envio à sessão ainda precisa de confirmação."
            return false
        }
        return true
    }

    func sendManualAnswer(_ answer: String, revision: String?, in session: ConversationViewModel) -> Bool {
        guard session.workflowIdentity(for: project.id) != nil, !busy else { return false }
        let decision = revision.map { intent("questions", revision: $0, operation: "answer", repeatable: false) }
        return session.send(answer.trimmingCharacters(in: .whitespacesAndNewlines), intent: decision) != nil
    }

    func notifyAboutExistingAnswers(revision: String?, in session: ConversationViewModel) {
        _ = sendManualAnswer("Consulte as respostas já preenchidas em \(Self.questionsPath). Indique as pendências, se houver, e aguarde a revisão humana.",
                             revision: revision, in: session)
    }

    @discardableResult private func verifyGate(_ gate: String, revision: String) async throws -> ProjectStatus {
        let state = try await ProjectDocuments.request(ProjectStatus.self, "status", project: project)
        guard state.gate == gate, state.gateRevision == revision else {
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
    let gate: WorkflowDecision.Gate
    @ObservedObject var decision: WorkflowDecision
    @ObservedObject var session: ConversationViewModel
    let openArtifact: (String) -> Void

    @State private var index = 0
    @State private var reviewing = false
    @State private var collapsed = false
    @State private var requestingChanges = false
    @State private var changes = ""
    @State private var manualAnswer = ""

    private var canSend: Bool { session.workflowIdentity(for: decision.project.id) != nil && !decision.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(gate.title)
                    .font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(collapsed ? "Expandir" : "Recolher") { collapsed.toggle() }
                    .buttonStyle(.link)
            }
            if !collapsed {
                if gate.kind == "questions" { questions } else { review }
                if let error = decision.error {
                    Label(error, systemImage: "exclamationmark.circle")
                }
            }
        }
        .font(AppTypography.detail)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
        .task(id: gate) {
            if gate.kind == "questions" {
                if decision.draft?.delivery == .editing { index = 0; reviewing = false }
                await decision.load(force: true)
            } else {
                decision.loadReview(gate)
            }
        }
        .onChange(of: session.completedTurn) { decision.confirmNotice($0) }
    }

    @ViewBuilder private var questions: some View {
        if decision.loading {
            ProgressView("Lendo perguntas…")
        } else if let delivery = decision.draft?.delivery, delivery != .editing {
            Text(delivery == .submitted ? "Respostas gravadas e aviso enviado ao agente do projeto." : "Confirme o envio das respostas gravadas.")
            HStack {
                Button("Abrir perguntas") { openArtifact(WorkflowDecision.questionsPath) }
                if delivery == .written || delivery == .uncertain {
                    Button("Confirmar envio") { Task { await decision.retryNotice(session) } }
                        .disabled(!canSend)
                }
            }
        } else if let question = decision.pending.dropFirst(index).first {
            if reviewing {
                Text("Revise suas respostas").font(AppTypography.label)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(decision.pending) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.text).font(AppTypography.label)
                                if let answer = decision.choice(for: item.id) {
                                    Text(answer.detail.isEmpty ? item.options.first { $0.id == answer.option }?.label ?? answer.option : answer.detail)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                HStack {
                    Button("Voltar") { reviewing = false }
                    Spacer()
                    Button("Enviar respostas") { Task { await decision.submit(session) } }
                        .buttonStyle(.borderedProminent).disabled(!canSend || !decision.allAnswered)
                }
            } else {
                Text("Pergunta \(index + 1) de \(decision.pending.count)").foregroundStyle(.secondary)
                Text(question.text).font(AppTypography.label)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(question.options) { option in
                            Button { decision.choose(option, for: question) } label: {
                                Label(option.label, systemImage: decision.choice(for: question.id)?.option == option.id
                                      ? "largecircle.fill.circle" : "circle")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("workflow-option-\(option.id)")
                        }
                        if let answer = decision.choice(for: question.id),
                           question.options.first(where: { $0.id == answer.option })?.other == true {
                            TextField("Descreva a resposta", text: Binding(get: { answer.detail },
                                      set: { decision.detail($0, for: question) }))
                                .accessibilityIdentifier("workflow-other")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                HStack {
                    if index > 0 { Button("Voltar") { index -= 1 } }
                    Spacer()
                    if index + 1 < decision.pending.count {
                        Button("Próxima") { index += 1 }
                    } else {
                        Button("Revisar respostas") { reviewing = true }
                            .disabled(!decision.allAnswered)
                    }
                }
            }
        } else {
            Button("Abrir perguntas") { openArtifact(WorkflowDecision.questionsPath) }
            if decision.batch == nil {
                TextField("Escreva a resposta", text: $manualAnswer)
                Button("Enviar resposta ao agente") {
                    if decision.sendManualAnswer(manualAnswer, revision: gate.revision, in: session) { manualAnswer = "" }
                }
                .disabled(!canSend || manualAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button("Avisar o agente sobre as respostas") {
                decision.notifyAboutExistingAnswers(revision: gate.revision, in: session)
            }
            .disabled(!canSend)
            Button("Reler perguntas") { index = 0; reviewing = false; Task { await decision.load(force: true) } }
        }
    }

    @ViewBuilder private var review: some View {
        if decision.sentReview {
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
                if gate.visual != nil && !decision.hasViewedDesign(gate) {
                    Text("Abra os artefatos desta revisão para liberar a aprovação. Você também pode revisar a fonte do diagrama.").foregroundStyle(.secondary)
                }
            } else {
                if let issue = gate.issue { Label(issue, systemImage: "exclamationmark.circle") }
                Button(gate.kind == "review" ? "Abrir requisitos" : "Abrir documento") { openArtifact(gate.documentPath) }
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

    @ViewBuilder private var reviewActions: some View {
        Button("Pedir ajustes") { requestingChanges = true }.disabled(gate.isDesign && gate.revision == nil)
        if gate.kind == "review" && (gate.offersStories || session.latestAnswer?.localizedCaseInsensitiveContains("Add User Stories") == true
            || session.latestAnswer?.localizedCaseInsensitiveContains("Incluir histórias") == true) {
            Button("Incluir histórias") { Task { await decision.review(session, gate: gate, includeStories: true) } }
                .disabled(!canSend || gate.revision == nil)
        }
        Button(gate.isDesign ? "Aprovar design" : "Aprovar e continuar") { Task { await decision.review(session, gate: gate) } }
            .buttonStyle(.borderedProminent)
            .disabled(!canSend || gate.revision == nil || (gate.isDesign && !decision.hasViewedDesign(gate)))
    }
}
