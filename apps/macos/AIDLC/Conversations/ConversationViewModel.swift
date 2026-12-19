import Combine
import Foundation
import OSLog

@MainActor
final class ConversationViewModel: ObservableObject {
    enum Status {
        case opening, ready, waiting, closed
    }

    private struct Event: Decodable {
        let kind: String
        let diagnostic: AgentDiagnostic?
        let provider: String?
        let transport: String?
        let text: String?
        let modelName: String?
        let modelValue: String?
        let models: [Model]?
        let controls: [Control]?
        let tool: ChatTool?
        let permission: PermissionRequest?
        let request: String?
        let resumeId: String?
        let profileRevision: String?
        let commands: [SlashCommand]?
        let itemId: String?
        let replace: Bool?
        let artifact: ChatArtifact?
        let detail: String?
        let workspace: String?
        let projectRole: ProjectRole?
        let sessionId: String?
        let contextRevision: String?
        let contextUsage: ConversationContextUsage?
        let canAttachImage: Bool?
        let canSteer: Bool?
        let turnId: String?
        let skills: [SlashCommand]?
        let deliveryRejected: Bool?
        let nativeQuestions: Bool?
        let question: ChatQuestionRequest?
    }

    struct PermissionRequest: Decodable, Identifiable {
        struct Option: Decodable, Identifiable {
            let optionId: String
            let name: String
            let kind: String
            var id: String { optionId }
        }

        let request: String
        let toolCall: ChatTool
        let options: [Option]
        let details: String?
        var id: String { request }
    }

    struct SlashCommand: Decodable, Identifiable {
        let name: String
        let description: String
        var id: String { name }
    }

    struct Control: Decodable, Identifiable {
        let id: String
        let category: String
        let name: String
        let currentValue: String
        let choices: [Model]
        var currentName: String { choices.first { $0.value == currentValue }?.name ?? currentValue }
    }

    private struct Command: Encodable {
        var text: String?
        var model: String?
        var control: String?
        var value: String?
        var cancel: Bool?
        var permission: String?
        var option: String?
        var optionRequest: String?
        var intent: StageIntent?
        var images: [String]?
        var steerTurn: String?
        var deliveryRequest: String?
        var references: [String]?
        var skills: [String]?
        var questionResponse: ChatQuestionResponse?
    }

    struct StageIntent: Encodable {
        let id: String
        let gate: String
        let revision: String
        let operation: String
    }

    struct Model: Decodable, Identifiable {
        let name: String
        let value: String
        let description: String?
        var id: String { value }
    }

    typealias CompletedTurn = ChatTranscript.CompletedTurn

    @Published private(set) var completedTurn: CompletedTurn?
    @Published private(set) var transcript = ChatTranscript()
    @Published private(set) var permissions: [PermissionRequest] = []
    @Published private(set) var question: ChatQuestionRequest?
    @Published private(set) var questionReceipts: [ChatQuestionReceipt] = []
    /// The last agent answer shown on screen, so a newer one can be pointed out.
    @Published private(set) var seenAnswer: UUID?
    private var unsavedQuestionReceipts: [UUID: [String: ChatQuestionReceipt]] = [:]
    @Published private(set) var questionError: String?
    private(set) var questionExpiresAt: Date?
    private var questionDeadline: ContinuousClock.Instant?
    private var pendingQuestionID: String?
    private var closedQuestionIDs: Set<String> = []
    private var acceptsNativeQuestions = false
    @Published private(set) var stopping = false
    @Published private(set) var draft = ""
    @Published private(set) var draftDetails = ComposerDraftDetails()
    var attachment: ComposerTextAttachment? { draftDetails.textFile }
    @Published private(set) var canAttachImage = false
    @Published private(set) var skills: [SlashCommand] = []
    @Published private(set) var composerFeedback: String?
    @Published private var acceptsSteering = false
    @Published private var remoteTurn: String?
    private var steering: (id: String, draft: String, details: ComposerDraftDetails, item: UUID?)?
    private var queueInFlight: UUID?
    private var sendAfterStop: UUID?
    private var submittedDraft: (text: String, details: ComposerDraftDetails)?
    @Published private(set) var history: [ChatHistoryStore.Entry] = []
    @Published private(set) var historyError: String?
    @Published private(set) var diagnostics = Diagnostics()
    private var diagnosticLines: [String] = []
    private var lastTurnActivity: Date?
    private var lastActivitySample: Date?
    private var invalidFrameRecorded = false
    private var recoveringInterruptedTurn = false
    var diagnosticReport: String { diagnosticLines.joined(separator: "\n") }
    @Published private(set) var titleOverride: String?
    @Published private(set) var suggestions: [String] = []
    var title: String { titleOverride ?? transcript.title }

    typealias MetadataGenerator = @MainActor (ConversationMetadata.Input) async -> ConversationMetadata.Output?
    private let metadataGenerator: MetadataGenerator?
    private var metadataTask: Task<Void, Never>?
    private var metadataToken = UUID()
    private var titleRequested = false
    private var suggestionsRequestedFor: UUID?
    private var workflow: ConversationMetadata.Workflow?
    private var needsWorkflowRefresh = false
    private var metadataPreference: AnyCancellable?

    enum ProjectRole: String, Decodable {
        case consultation, planning, construction

        var title: String {
            switch self {
            case .consultation: "Consulta · somente leitura"
            case .planning: "Planejamento · publicação de artefatos"
            case .construction: "Construction · execução autorizada"
            }
        }
    }

    struct Diagnostics {
        var attempt: UUID?
        var transport: String?
        var workspace: String?
        var projectRole: ProjectRole?
        var openedAt: Date?
        var openingDuration: TimeInterval?
        var turnStartedAt: Date?
        var firstActivityDuration: TimeInterval?
        var lastEvent: String?
        var lastEventAt: Date?
        var failure: String?
        var failureSummary: String?
        var projectAccessUnavailable = false
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.cleidsonoliveira.aidlc",
                                       category: "conversation")

    private let historyStore: ChatHistoryStore?
    private let historyKeyOverride: String?
    private(set) var conversationID = UUID()
    private var drafts: [UUID: String] = [:]
    @Published private(set) var showingSavedConversation = false
    @Published private(set) var projectConnectionAllowed = true
    @Published private var recovery: ConversationRecovery
    var isRecovering: Bool { recovery.pendingAttempt != nil }
    var resumeUnavailable: Bool { recovery.sessionRejected }
    private var pendingProjectOpen = false
    private var projectFocused = false
    private var checkpoint: Task<Void, Never>?
    private var expectedResumeID: String?
    private var persistedConversationID: UUID?
    private var persistedTranscriptRevision: Int?

    private var historyKey: String? { historyKeyOverride ?? target?.historyKey }
    var usesCurrentHistoryKey: Bool { historyKey == target?.historyKey }
    var canReconnect: Bool { recovery.canReconnect(recoveryAccess) }
    var offersNewConversation: Bool {
        status == .closed && !isRecovering &&
            (showingSavedConversation || resumeUnavailable || diagnostics.failure != nil)
    }
    private var recoveryAccess: ConversationRecovery.Access {
        .init(isProject: target?.project != nil, sessionID: transcript.resumeID,
              profileRevision: transcript.profileRevision, showingHistory: showingSavedConversation,
              connectionAllowed: projectConnectionAllowed)
    }

    private let transportClient: any ACPTransport
    private let recoveryClock: () -> Date
    private var recoveryTask: Task<Void, Never>?
    private var heldQueue = false

    init(history: ChatHistoryStore? = nil, historyKeyOverride: String? = nil,
         transport: any ACPTransport = ProcessACPTransport(),
         recoveryDelays: [Duration] = [.milliseconds(250), .seconds(1), .seconds(3)],
         stableConnectionInterval: TimeInterval = 30,
         recoveryClock: @escaping () -> Date = { .now },
         metadataGenerator: MetadataGenerator? = nil) {
        historyStore = history
        self.historyKeyOverride = historyKeyOverride
        transportClient = transport
        recovery = .init(delays: recoveryDelays, stableInterval: stableConnectionInterval)
        self.recoveryClock = recoveryClock
        self.metadataGenerator = metadataGenerator
        if metadataGenerator == nil, history != nil {
            metadataPreference = ConversationMetadataService.shared.$enabled.dropFirst().sink { [weak self] enabled in
                guard let self else { return }
                if enabled {
                    self.titleRequested = false
                    self.suggestionsRequestedFor = nil
                    Task { @MainActor [weak self] in self?.requestMetadata() }
                } else {
                    self.metadataTask?.cancel()
                    self.metadataTask = nil
                    self.metadataToken = UUID()
                    self.suggestions = []
                }
            }
        }
    }

    private struct Capabilities {
        var modelName: String?
        var modelValue: String?
        var models: [Model] = []
        var controls: [Control] = []
        var commands: [SlashCommand] = []
    }

    @Published private var capabilities = Capabilities()
    @Published private(set) var pendingOption: String?
    @Published private(set) var optionFeedback: String?
    @Published private(set) var optionsForNextTurn = false
    @Published private(set) var contextUsage: ConversationContextUsage?
    private var contextSessionID: String?
    @Published private(set) var detail = "Sessão encerrada."
    var modelName: String? { capabilities.modelName }
    var modelValue: String? { capabilities.modelValue }
    var models: [Model] { capabilities.models }
    var controls: [Control] { capabilities.controls }
    var commands: [SlashCommand] { capabilities.commands }
    @Published private(set) var queue: [ComposerQueueItem] = []

    @Published private(set) var target: ConversationTarget?
    @Published private(set) var connection: ConversationConnection?

    var status: Status { Self.status(of: connection) }
    var canSend: Bool { status == .ready && pendingOption == nil }
    var canSteer: Bool {
        acceptsSteering && remoteTurn != nil && status == .waiting && !stopping && permissions.isEmpty && question == nil && pendingQuestionID == nil &&
            steering == nil && workflow?.awaitingDecision != true && draftDetails.images.isEmpty
    }
    var canSteerQueueHead: Bool {
        guard canSteer, queueInFlight == nil, let first = queue.first, first.state == .waiting else { return false }
        return first.details.images.isEmpty && first.session == contextSessionID && first.model == modelValue && first.options == sendingOptions
    }
    var hasDraftContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachment != nil ||
            draftDetails.quote != nil || !draftDetails.images.isEmpty
    }
    var promptsForRecall: [String] {
        transcript.messages.reversed().filter { $0.role == .user && $0.workflowInstruction != true }
            .map { $0.promptDraft ?? $0.text }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .prefix(50).map { $0 }
    }
    var queueNotice: String? {
        guard !queue.isEmpty else { return nil }
        if queue.contains(where: { item in
            item.state == .uncertain ||
                (item.state == .submitting && item.id != queueInFlight && item.id != steering?.item)
        }) { return "Entrega sem confirmação. Confira a conversa antes de reenviar." }
        if workflow?.awaitingDecision == true { return "Fila retida pela revisão do AI-DLC." }
        if question != nil || pendingQuestionID != nil { return "Fila aguardando as respostas." }
        if !permissions.isEmpty { return "Fila aguardando uma permissão." }
        if status == .closed || status == .opening { return "Fila aguardando a conexão." }
        if heldQueue || requiresExplicitSend { return "Fila aguardando envio explícito." }
        return nil
    }

    var statusChanges: AnyPublisher<Status, Never> {
        $connection.map(Self.status(of:)).removeDuplicates().eraseToAnyPublisher()
    }

    nonisolated private static func status(of connection: ConversationConnection?) -> Status {
        switch connection?.phase {
        case .opening: .opening
        case .ready: .ready
        case .busy: .waiting
        case nil: .closed
        }
    }

    private func transition(_ action: ConversationConnection.Action) {
        guard var current = connection else { return }
        current.reduce(action)
        if current != connection { connection = current }
    }

    private func beginWork() {
        if let attempt = connection?.attempt { transition(.beginWork(attempt)) }
    }

    var activityLabel: String? {
        if isRecovering { return "Retomando conversa…" }
        if resumeUnavailable && status == .closed { return "A sessão anterior está indisponível." }
        if diagnostics.projectAccessUnavailable && status == .closed { return detail }
        if let summary = diagnostics.failureSummary, status == .closed { return summary }
        if stopping { return "Interrompendo resposta…" }
        if !permissions.isEmpty { return "Sua aprovação é necessária" }
        return switch status {
        case .opening: detail
        case .waiting: nil
        case .closed: diagnostics.failure == nil ? detail :
            detail.hasPrefix("Envio sem confirmação") || detail.hasPrefix("A resposta foi interrompida") ? detail :
            diagnostics.failure == "conexão encerrada" ? "O agente perdeu a conexão." : "Não foi possível continuar a conversa."
        case .ready: ["Conversa pronta", "Sessão encerrada."].contains(detail) ? nil : detail
        }
    }

    private func recordEvent(_ kind: String, at now: Date = .now) {
        if let last = diagnostics.lastEventAt, diagnostics.lastEvent == kind, now.timeIntervalSince(last) < 1 { return }
        diagnostics.lastEvent = kind
        diagnostics.lastEventAt = now
    }

    private func recordDiagnostic(_ kind: ConversationDiagnostic.Kind, evidence: ConversationDiagnostic.Evidence? = nil,
                                  turn: UUID? = nil, transport: ConversationTransport? = nil, at timestamp: Date? = nil) {
        guard let attempt = diagnostics.attempt else { return }
        let now = timestamp ?? recoveryClock()
        let turn = turn ?? transcript.activeMessageID
        let record = ConversationDiagnostic(
            kind: kind, timestamp: now, attempt: attempt, turn: turn, agent: target?.agent.rawValue,
            transport: (transport ?? connection?.transport)?.rawValue,
            elapsedMs: (turn == nil ? diagnostics.openedAt : diagnostics.turnStartedAt).map {
                max(0, Int(now.timeIntervalSince($0) * 1000))
            },
            idleMs: turn == nil ? nil : (lastTurnActivity ?? diagnostics.turnStartedAt).map {
                max(0, Int(now.timeIntervalSince($0) * 1000))
            },
            awaitingPermission: turn == nil ? nil : !permissions.isEmpty,
            awaitingQuestion: turn == nil ? nil : question != nil && pendingQuestionID == nil,
            awaitingQuestionReceipt: turn == nil ? nil : pendingQuestionID != nil,
            runningTools: turn.flatMap { transcript.activities[$0]?.tools.filter(\.isRunning).count }, evidence: evidence
        )
        guard let line = record.jsonLine else { return }
        if diagnosticLines.count == 120 { diagnosticLines.removeFirst() }
        diagnosticLines.append(line)
        Self.logger.notice("\(line, privacy: .public)")
    }

    private func recordTurnActivity() {
        guard transcript.hasActiveTurn else { return }
        let now = recoveryClock()
        if lastTurnActivity == nil {
            lastTurnActivity = now
            lastActivitySample = now
            recordDiagnostic(.firstActivity, at: now)
        } else {
            lastTurnActivity = now
            if lastActivitySample.map({ now.timeIntervalSince($0) >= 15 }) == true {
                lastActivitySample = now
                recordDiagnostic(.activity, at: now)
            }
        }
    }

    var agent: SetupAgent? { target?.agent }
    var latestAnswer: String? { transcript.latestAnswer }
    var latestAnswerID: UUID? { transcript.messages.last(where: { $0.role == .agent })?.id }
    var hasUnseenAnswer: Bool { latestAnswerID != nil && latestAnswerID != seenAnswer }

    func markAnswerSeen() {
        if seenAnswer != latestAnswerID { seenAnswer = latestAnswerID }
    }
    var requiresExplicitSend: Bool { target?.project?.profile == .execution }
    var readyAttempt: UUID? { status == .ready ? connection?.attempt : nil }

    func workflowIdentity(for projectID: UUID) -> String? {
        guard target?.project?.project.id == projectID, requiresExplicitSend, canSend else { return nil }
        if target?.project?.journey == true { return conversationID.uuidString }
        return transcript.resumeID ?? conversationID.uuidString
    }

    func activate(_ target: ConversationTarget?, restoreLatest: Bool = true, startConnection: Bool = true) {
        guard self.target != target else { return }
        saveHistoryIfNeeded()
        stopConnection()
        resetRecovery()
        diagnostics = Diagnostics()
        recoveringInterruptedTurn = false
        if let target, target.project?.journey == true, self.target?.historyKey == target.historyKey {
            resetMetadata(keepingTitle: true)
            self.target = target
            transcript.resumeID = nil
            transcript.profileRevision = nil
            transcript.remoteScope = nil
            _ = transcript.recordContext(nil)
            resetCapabilities()
            showingSavedConversation = false
            heldQueue = !queue.isEmpty
            projectConnectionAllowed = startConnection
            pendingProjectOpen = !startConnection
            saveHistoryIfNeeded(force: true)
            if startConnection { open() }
            return
        }
        resetMetadata()
        diagnosticLines.removeAll()
        conversationID = UUID()
        transcript.clear()
        questionReceipts = []
        draft = ""
        draftDetails = ComposerDraftDetails()
        composerFeedback = nil
        queue.removeAll()
        heldQueue = false
        history = []
        historyError = nil
        resetCapabilities()
        self.target = target
        showingSavedConversation = false
        projectConnectionAllowed = startConnection
        pendingProjectOpen = !startConnection

        guard let target else {
            detail = "Sessão encerrada."
            return
        }
        if target.project != nil && restoreLatest {
            refreshHistory()
            if let latest = history.first, restore(latest.id) {
                if target.project?.journey == true {
                    showingSavedConversation = false
                    if transcript.remoteScope != target.arguments.joined(separator: "\u{0}") {
                        transcript.resumeID = nil
                        transcript.profileRevision = nil
                    }
                }
                if startConnection { reconnect() }
                return
            }
        }
        if startConnection { open() }
        else { detail = "Verificando o andamento do projeto…" }
    }

    func configureProjectConnection(allowed: Bool, start: Bool, unavailableReason: String? = nil) {
        guard target?.project != nil else { return }
        if projectConnectionAllowed != allowed { projectConnectionAllowed = allowed }
        if !allowed {
            if isRecovering { pendingProjectOpen = true }
            cancelRecovery()
            if connection != nil && status != .waiting {
                stopConnection()
                pendingProjectOpen = true
            }
            if status == .closed, let unavailableReason, detail != unavailableReason { detail = unavailableReason }
            return
        }
        if start && pendingProjectOpen {
            pendingProjectOpen = false
            if target?.project?.journey == true, transcript.resumeID == nil {
                showingSavedConversation = false
                open()
            } else if recoveryAccess.canResume && canReconnect {
                reconnect()
            } else if !transcript.messages.isEmpty || transcript.resumeID != nil {
                applyRecovery(.sessionRejected)
                detail = "Histórico local. Continue em uma nova conversa."
            } else {
                showingSavedConversation = false
                open()
            }
        }
    }

    func deferProjectOpen() {
        if status == .closed { pendingProjectOpen = true }
    }

    func setProjectFocus(_ focused: Bool) {
        guard projectFocused != focused else { return }
        projectFocused = focused
        if focused { saveProjectFocus() }
    }

    func saveProjectFocus() {
        guard projectFocused, let project = target?.project?.project, let historyKey, let historyStore else { return }
        do {
            try ensureLocalConversation(in: historyStore, key: historyKey)
            try historyStore.setProjectFocus(project.id, conversation: conversationID)
        } catch {
            historyError = error.localizedDescription
        }
    }

    func introduceJourney() {
        guard target?.project?.journey == true else { return }
        let previous = transcript.revision
        transcript.introduceJourney()
        if previous != transcript.revision { saveHistoryIfNeeded(force: true) }
    }

    private func ensureLocalConversation(in store: ChatHistoryStore, key: String) throws {
        guard persistedConversationID != conversationID else { return }
        try store.save(transcript, id: conversationID, agent: key, ifMissing: true)
        persistedConversationID = conversationID
        persistedTranscriptRevision = transcript.revision
    }

    func reconnect() {
        guard status == .closed, canReconnect else { return }
        cancelRecovery()
        applyRecovery(.resetBudget)
        resumeConversation()
    }

    private func resumeConversation() {
        guard status == .closed, let target, canReconnect else { return }
        if let id = transcript.resumeID {
            if target.project != nil && transcript.profileRevision == nil {
                detail = "Este histórico é anterior à identificação do perfil. Abra uma nova sessão para continuar no projeto."
                return
            }
            open(resuming: id)
        } else {
            reconnectWithoutContext()
        }
    }

    func reconnectWithoutContext() {
        guard status == .closed, target != nil, projectConnectionAllowed else { return }
        if target?.project?.journey != true && (showingSavedConversation || resumeUnavailable) {
            newConversation()
            return
        }
        if !transcript.messages.isEmpty {
            transcript.notice(target?.project?.journey == true
                ? "O agente retomará pelo andamento e pelos documentos salvos no projeto."
                : "Nova sessão. O agente começa sem o contexto anterior.")
        }
        transcript.resumeID = nil
        transcript.profileRevision = nil
        open()
    }

    func reloadExecutionProfile(projectID: UUID) {
        guard target?.project?.project.id == projectID, requiresExplicitSend, projectConnectionAllowed,
              status != .closed else { return }
        transcript.notice("Skills do AI-DLC atualizadas. A nova sessão usa o andamento salvo no projeto.")
        stopConnection()
        transcript.resumeID = nil
        transcript.profileRevision = nil
        saveHistoryIfNeeded()
        open()
    }

    private func resetCapabilities() {
        capabilities = Capabilities()
        optionsForNextTurn = false
        canAttachImage = false
        skills = []
        acceptsSteering = false
    }

    private func open(resuming resumeID: String? = nil) {
        guard let target else { return }
        stopConnection()
        expectedResumeID = resumeID
        resetCapabilities()
        let attempt = UUID()
        diagnostics = Diagnostics(attempt: attempt, openedAt: .now)
        recordEvent(resumeID == nil ? "abertura" : "retomada")
        connection = ConversationConnection(target: target, attempt: attempt)
        invalidFrameRecorded = false
        recordDiagnostic(resumeID == nil ? .opening : .resuming)
        detail = resumeID == nil ? "Preparando conversa…" : "Retomando conversa…"

        var arguments = target.arguments
        if let resumeID {
            arguments.append(resumeID)
            if target.project != nil, let revision = transcript.profileRevision { arguments.append(revision) }
        }
        let decoder = JSONDecoder()
        do {
            try transportClient.start(arguments, receive: { [weak self] data in
                guard let self, self.connection?.accepts(attempt) == true else { return }
                guard let event = try? decoder.decode(Event.self, from: data) else {
                    if !self.invalidFrameRecorded {
                        self.invalidFrameRecorded = true
                        self.recordDiagnostic(.invalidFrame)
                    }
                    return
                }
                self.receive(event, attempt: attempt)
            }, ended: { [weak self] exit in
                guard let self, self.connection?.accepts(attempt) == true else { return }
                self.recordDiagnostic(.helperEnded, evidence: .init(helperExit: exit.code, helperSignal: exit.signal,
                                                                      unterminatedFrame: exit.unterminatedFrame))
                self.connectionLost("O agente perdeu a conexão.")
            })
        } catch {
            recordDiagnostic(.launchFailure)
            if recovery.hasRetried && resumeID != nil {
                connectionLost("Não foi possível iniciar o agente.")
            } else {
                fail("Não foi possível iniciar o agente.")
            }
        }
    }

    func updateDraft(_ value: String) {
        guard draft != value else { return }
        draft = value
        guard let historyStore, let historyKey else { return }
        do {
            if !draft.isEmpty {
                try ensureLocalConversation(in: historyStore, key: historyKey)
            }
            try historyStore.setConversationDraft(value, id: conversationID)
        } catch {
            historyError = error.localizedDescription
        }
    }
    func removeAttachment() { draftDetails.textFile = nil; persistDraftDetails() }

    func quote(_ message: ChatTranscript.Message) {
        let excerpt = String(message.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        guard !excerpt.isEmpty else { return }
        draftDetails.quote = ComposerQuote(messageID: message.id, text: excerpt, author: message.role == .agent ? agent?.name ?? "Agente" : "Você")
        persistDraftDetails()
    }

    func removeQuote() { draftDetails.quote = nil; persistDraftDetails() }

    func removeImage(_ id: String) { draftDetails.images.removeAll { $0.id == id }; persistDraftDetails() }

    func rememberComposerChoice(_ value: String, kind: ComposerToken.Kind) {
        switch kind {
        case .file:
            let active = draftDetails.activeReferences(in: draft).filter { $0 != value }
            draftDetails.references = Array((active + [value]).suffix(20))
        case .skill:
            let active = draftDetails.activeSkills(in: draft).filter { $0 != value }
            draftDetails.skillNames = Array((active + [value]).suffix(20))
        case .command: return
        }
        persistDraftDetails()
    }

    private func persistDraftDetails() {
        guard let historyStore, let historyKey else { return }
        do {
            if draftDetails != ComposerDraftDetails() { try ensureLocalConversation(in: historyStore, key: historyKey) }
            try historyStore.saveComposerDetails(draftDetails, id: conversationID)
        } catch { historyError = error.localizedDescription }
    }

    func attachImage(_ url: URL) async throws {
        guard canAttachImage, draftDetails.images.count < 3 else {
            throw AIDLCHelper.ProjectRequestFailure(message: "A sessão aceita até três imagens em modelos compatíveis.")
        }
        let current = conversationID
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let image = try await AIDLCHelper.request(ComposerImage.self, arguments: ["agents", "stage-image", url.path])
        guard current == conversationID, canAttachImage, draftDetails.images.count < 3 else { return }
        draftDetails.images.append(image)
        persistDraftDetails()
    }

    func send(_ text: String, intent: StageIntent? = nil, userInitiated: Bool = false,
              images: [ComposerImage] = [], editorText: String? = nil, payload: ComposerDraftDetails? = nil) -> UUID? {
        guard !text.isEmpty || !images.isEmpty, canSend, projectConnectionAllowed, permissions.isEmpty,
              images.isEmpty || canAttachImage else { return nil }
        guard text.utf8.count <= 12_000 else {
            detail = "A mensagem é longa demais para enviar de uma vez."
            return nil
        }

        let displayed = images.isEmpty ? text : ([text] + images.map { "Imagem anexada: \($0.name)" }).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard let id = transcript.begin(displayed, workflowInstruction: !userInitiated || intent != nil, promptDraft: editorText) else { return nil }
        if userInitiated, intent == nil { transcript.rememberTitleSource(id) }
        completedTurn = nil
        suggestions = []
        needsWorkflowRefresh = target?.project != nil
        diagnostics.turnStartedAt = recoveryClock()
        diagnostics.firstActivityDuration = nil
        lastTurnActivity = nil
        lastActivitySample = nil
        recordEvent("envio ao cliente local")
        saveHistoryIfNeeded()
        let references = editorText.flatMap { payload?.activeReferences(in: $0) }
        let skills = editorText.flatMap { payload?.activeSkills(in: $0) }
        guard write(Command(text: text, intent: intent, images: images.isEmpty ? nil : images.map(\.id),
                            references: references, skills: skills)) else { return nil }
        recordDiagnostic(.promptSent)
        beginWork()
        detail = "Aguardando resposta…"
        requestMetadata()
        return id
    }

    func attachTextFile(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...8_000).contains(size) else {
            throw AttachmentError()
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 8_001), data.count <= 8_000,
              let content = String(data: data, encoding: .utf8), !content.isEmpty else {
            throw AttachmentError()
        }
        draftDetails.textFile = ComposerTextAttachment(name: url.lastPathComponent, text: content)
        persistDraftDetails()
    }

    private struct AttachmentError: LocalizedError {
        var errorDescription: String? { "Escolha um arquivo de texto UTF-8 de até 8 KB." }
    }

    func sendDraft() -> UUID? {
        guard hasDraftContent, workflow?.awaitingDecision != true else { return nil }
        let text = draftDetails.prompt(draft)
        let images = draftDetails.images
        if transcript.hasActiveTurn, status == .waiting, !stopping {
            return enqueueDraft()
        }
        guard let id = send(text, userInitiated: true, images: images, editorText: draft, payload: draftDetails) else { return nil }
        submittedDraft = (draft, draftDetails)
        clearComposerDraft()
        return id
    }

    private var sendingOptions: [String: String] {
        Dictionary(controls.map { ($0.id, $0.currentValue) }, uniquingKeysWith: { first, _ in first })
    }

    private func enqueueDraft() -> UUID? {
        let pending = ComposerQueueItem(id: UUID(), draft: draft, details: draftDetails,
                                        session: contextSessionID, model: modelValue, options: sendingOptions)
        guard pending.text.utf8.count <= 12_000, queue.count < 5 else {
            composerFeedback = "A fila comporta até cinco mensagens de até 12 KB."
            return nil
        }
        do {
            if let historyStore {
                if let historyKey { try ensureLocalConversation(in: historyStore, key: historyKey) }
                guard try historyStore.enqueueComposerItem(pending, conversation: conversationID) else {
                    composerFeedback = "A fila já tem cinco mensagens."
                    return nil
                }
            }
            queue.append(pending)
            clearComposerDraft()
            return pending.id
        } catch {
            composerFeedback = "Não foi possível salvar a mensagem na fila."
            return nil
        }
    }

    private func clearComposerDraft() {
        updateDraft("")
        draftDetails = ComposerDraftDetails()
        persistDraftDetails()
        composerFeedback = nil
    }

    func removeQueued(_ id: UUID) {
        guard let item = queue.first(where: { $0.id == id }), item.id != queueInFlight,
              replaceQueued(item, previous: item.state, removal: true) else { return }
        if queue.isEmpty { heldQueue = false }
    }

    func sendNextQueued() {
        guard let id = queue.first?.id else { return }
        sendQueued(id)
    }

    func editQueued(_ id: UUID, text: String) {
        guard var item = queue.first(where: { $0.id == id }), item.state == .waiting else { return }
        item.draft = text
        guard !item.text.isEmpty || !item.details.images.isEmpty, item.text.utf8.count <= 12_000 else {
            composerFeedback = "Mantenha um texto ou anexo na mensagem e respeite o limite de 12 KB."
            return
        }
        _ = replaceQueued(item, previous: .waiting)
    }

    func recoverQueuedDraft(_ id: UUID) {
        guard let item = queue.first(where: { $0.id == id }), item.id != queueInFlight, !hasDraftContent else { return }
        updateDraft(item.draft)
        draftDetails = item.details
        persistDraftDetails()
        removeQueued(id)
        composerFeedback = item.state == .waiting ? nil : "Confira a entrega anterior antes de enviar este rascunho."
    }

    private func replaceQueued(_ item: ComposerQueueItem, previous: ComposerQueueItem.State, removal: Bool = false) -> Bool {
        do {
            guard let index = queue.firstIndex(where: { $0.id == item.id }) else { return false }
            if let historyStore, try !historyStore.changeComposerItem(item, conversation: conversationID, replacing: previous, removal: removal) {
                queue = try historyStore.composerQueue(conversationID)
                composerFeedback = "A fila mudou em outra janela. Confira o item atual."
                return false
            }
            if removal { queue.remove(at: index) } else { queue[index] = item }
            return true
        } catch {
            composerFeedback = "Não foi possível atualizar a fila local."
            return false
        }
    }

    private func sendQueued(_ id: UUID) {
        guard canSend, permissions.isEmpty, workflow?.awaitingDecision != true, queueInFlight == nil,
              var item = queue.first(where: { $0.id == id }), item.state == .waiting else { return }
        guard item.session == contextSessionID, item.model == modelValue, item.options == sendingOptions,
              item.details.images.isEmpty || canAttachImage else {
            composerFeedback = "A sessão ou as opções mudaram. Recupere a mensagem como rascunho para conferir o destino."
            heldQueue = true
            return
        }
        item.state = .submitting
        guard replaceQueued(item, previous: .waiting) else { return }
        queueInFlight = id
        if send(item.text, userInitiated: true, images: item.details.images, editorText: item.draft, payload: item.details) == nil {
            finishQueuedDelivery(success: false)
        }
    }

    private func finishQueuedDelivery(success: Bool, rejectedBeforeDelivery: Bool = false) {
        guard let id = queueInFlight else { return }
        queueInFlight = nil
        guard var item = queue.first(where: { $0.id == id }) else { return }
        item.state = rejectedBeforeDelivery ? .waiting : .uncertain
        _ = replaceQueued(item, previous: .submitting, removal: success)
        if !success { heldQueue = true }
        if queue.isEmpty { heldQueue = false }
    }

    func steerDraft() {
        guard canSteer, hasDraftContent, let remoteTurn else { return }
        let prompt = draftDetails.prompt(draft)
        guard !prompt.isEmpty, prompt.utf8.count <= 12_000 else { return }
        let id = UUID().uuidString
        steering = (id, draft, draftDetails, nil)
        composerFeedback = "Aguardando confirmação da orientação…"
        if !write(Command(text: prompt, steerTurn: remoteTurn, deliveryRequest: id,
                          references: draftDetails.activeReferences(in: draft), skills: draftDetails.activeSkills(in: draft))) { steering = nil }
    }

    func steerQueueHead() {
        guard canSteerQueueHead, var item = queue.first, let remoteTurn else { return }
        item.state = .submitting
        guard replaceQueued(item, previous: .waiting) else { return }
        let id = UUID().uuidString
        steering = (id, item.draft, item.details, item.id)
        composerFeedback = "Aguardando confirmação da orientação…"
        _ = write(Command(text: item.text, steerTurn: remoteTurn, deliveryRequest: id,
                          references: item.details.activeReferences(in: item.draft), skills: item.details.activeSkills(in: item.draft)))
    }

    func stopAndSendDraft() {
        guard status == .waiting, !stopping, permissions.isEmpty, workflow?.awaitingDecision != true,
              hasDraftContent, let id = enqueueDraft() else { return }
        sendAfterStop = id
        cancelTurn()
    }

    func appendVoiceDraft(_ text: String) {
        updateDraft(draft.isEmpty ? text : draft + "\n" + text)
    }

    func selectModel(_ value: String) {
        guard value != modelValue, models.contains(where: { $0.value == value }) else { return }
        requestOption(Command(model: value))
    }

    func select(_ control: Control, value: String) {
        guard let current = controls.first(where: { $0.id == control.id }), value != current.currentValue,
              current.choices.contains(where: { $0.value == value }) else { return }
        requestOption(Command(control: current.id, value: value))
    }

    private func requestOption(_ command: Command) {
        guard canSend else { return }
        var request = command
        let id = UUID().uuidString
        request.optionRequest = id
        pendingOption = id
        optionFeedback = nil
        if !write(request) { pendingOption = nil }
    }

    func cancelTurn() {
        guard transcript.hasActiveTurn, !stopping, write(Command(cancel: true)) else { return }
        stopping = true
        recordDiagnostic(.stopRequested)
        transcript.stopRequested()
        detail = "Interrompendo resposta…"
    }

    func answer(_ request: PermissionRequest, option: PermissionRequest.Option?) {
        guard permissions.contains(where: { $0.id == request.id }),
              write(Command(permission: request.id, option: option?.id)) else { return }
        permissions.removeAll { $0.id == request.id }
        recordDiagnostic(.permissionResponded)
    }

    func answerQuestion(_ id: String, values: [String: String], action: String? = nil) {
        guard acceptsNativeQuestions, let question, question.id == id, pendingQuestionID == nil,
              !stopping, permissions.isEmpty, let deadline = questionDeadline, .now < deadline,
              let response = question.response(values, turn: remoteTurn, action: action),
              let historyStore, let historyKey, let message = transcript.activeMessageID else { return }
        do {
            try ensureLocalConversation(in: historyStore, key: historyKey)
            guard try historyStore.reserveQuestion(id, conversation: conversationID, agent: historyKey, message: message) else {
                questionError = "Esta pergunta já tem um envio registrado."
                return
            }
        } catch {
            questionError = "Não foi possível registrar o envio no histórico local."
            return
        }
        pendingQuestionID = id
        closedQuestionIDs.insert(id)
        self.question = nil
        questionDeadline = nil
        questionExpiresAt = nil
        questionError = nil
        questionReceipts.append(.init(id: id, state: .reserved, messageID: message))
        if !write(Command(questionResponse: response)) { closeQuestions() }
    }

    private func closeQuestions() {
        if let id = question?.id { closedQuestionIDs.insert(id) }
        question = nil
        questionDeadline = nil
        questionExpiresAt = nil
        questionError = nil
        if let id = pendingQuestionID { finishQuestion(id, state: .uncertain) }
    }

    private func finishQuestion(_ id: String, state: ChatQuestionReceipt.State) {
        guard pendingQuestionID == id else { return }
        pendingQuestionID = nil
        guard let reserved = questionReceipts.first(where: { $0.id == id }), let historyStore else { return }
        let conversation = conversationID
        var receipt = ChatQuestionReceipt(id: id, state: state, messageID: reserved.messageID)
        do {
            try historyStore.completeQuestion(id, conversation: conversation, state: state)
            receipt.persistence = .saved
            updateQuestionReceipt(receipt, for: conversation)
        } catch {
            saveQuestionReceipt(receipt, for: conversation, delays: [100, 500, 2_000])
        }
    }

    func retryQuestionReceipt(_ id: String) {
        guard let receipt = unsavedQuestionReceipts[conversationID]?[id], receipt.persistence == .failed else { return }
        saveQuestionReceipt(receipt, for: conversationID, delays: [0])
    }

    private func saveQuestionReceipt(_ receipt: ChatQuestionReceipt, for conversation: UUID, delays: [Int]) {
        guard let historyStore else { return }
        var saving = receipt
        saving.persistence = .saving
        updateQuestionReceipt(saving, for: conversation)
        let write = Task.detached(priority: .utility) {
            for delay in delays {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                if (try? historyStore.completeQuestion(receipt.id, conversation: conversation, state: receipt.state)) != nil {
                    return true
                }
            }
            return false
        }
        Task { [weak self] in
            var result = receipt
            result.persistence = await write.value ? .saved : .failed
            self?.updateQuestionReceipt(result, for: conversation)
        }
    }

    private func updateQuestionReceipt(_ receipt: ChatQuestionReceipt, for conversation: UUID) {
        if receipt.persistence == .saved {
            unsavedQuestionReceipts[conversation]?.removeValue(forKey: receipt.id)
            if unsavedQuestionReceipts[conversation]?.isEmpty == true { unsavedQuestionReceipts[conversation] = nil }
        } else {
            unsavedQuestionReceipts[conversation, default: [:]][receipt.id] = receipt
        }
        if conversationID == conversation, let index = questionReceipts.firstIndex(where: { $0.id == receipt.id }) {
            questionReceipts[index] = receipt
        }
    }

    func newConversation() {
        guard status != .waiting, target != nil, projectConnectionAllowed else { return }
        saveHistoryIfNeeded()
        resetRecovery()
        diagnosticLines.removeAll()
        recoveringInterruptedTurn = false
        conversationID = UUID()
        resetMetadata()
        transcript.clear()
        questionReceipts = []
        showingSavedConversation = false
        draft = ""
        draftDetails = ComposerDraftDetails()
        composerFeedback = nil
        queue.removeAll()
        heldQueue = false
        saveProjectFocus()
        open()
    }

    func refreshHistory() {
        guard let historyStore, let historyKey else { return }
        do {
            history = try historyStore.list(agent: historyKey)
            historyError = nil
        } catch {
            history = []
            historyError = error.localizedDescription
        }
    }

    func restore(_ id: UUID, targeting requested: ConversationTarget? = nil) -> Bool {
        guard status != .waiting, let historyStore,
              let key = historyKeyOverride ?? requested?.historyKey ?? historyKey else { return false }
        if id == conversationID && (requested == nil || requested == target) { return true }
        do {
            let saved = try historyStore.load(id, agent: key)
            let savedTitle = try historyStore.savedTitle(for: id)
            let savedDraft = try historyStore.conversationDraft(id) ?? drafts[id]
            let savedDetails = try historyStore.composerDetails(id)
            let savedQueue = try historyStore.composerQueue(id)
            if let requested { activate(requested, restoreLatest: false, startConnection: false) }
            saveHistoryIfNeeded()
            stopConnection()
            resetRecovery()
            diagnostics = Diagnostics()
            diagnosticLines.removeAll()
            recoveringInterruptedTurn = false
            resetMetadata()
            conversationID = id
            transcript.restore(saved)
            let savedReceipts = (try? historyStore.questionReceipts(conversation: id, agent: key)) ?? []
            let unsaved = unsavedQuestionReceipts[id] ?? [:]
            let savedIDs = Set(savedReceipts.map(\.id))
            questionReceipts = savedReceipts.map { unsaved[$0.id] ?? $0 } +
                unsaved.values.filter { !savedIDs.contains($0.id) }.sorted { $0.id < $1.id }
            persistedConversationID = id
            persistedTranscriptRevision = transcript.revision
            titleOverride = savedTitle
            titleRequested = true
            draft = savedDraft ?? ""
            showingSavedConversation = target?.project != nil
            draftDetails = savedDetails
            queue = savedQueue
            heldQueue = !savedQueue.isEmpty
            composerFeedback = nil
            resetCapabilities()
            detail = saved.resumeID == nil ? "Histórico local. Reconecte para abrir uma nova sessão." :
                "Histórico local. Retome para carregar o contexto do agente."
            historyError = nil
            saveProjectFocus()
            return true
        } catch {
            historyError = error.localizedDescription
            return false
        }
    }

    func close() { activate(nil) }

    func rename(_ proposed: String) -> Bool {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, name.rangeOfCharacter(from: .newlines) == nil,
              let historyStore else { return false }
        do {
            guard try historyStore.setTitle(name, for: conversationID, manual: true) else { return false }
            titleOverride = name
            refreshHistory()
            return true
        } catch {
            historyError = error.localizedDescription
            return false
        }
    }

    func updateWorkflow(_ value: ConversationMetadata.Workflow, refreshed: Bool) {
        if workflow != value { suggestions = [] }
        workflow = value
        if refreshed, status != .waiting { needsWorkflowRefresh = false }
        requestMetadata()
    }

    func requestMetadata() {
        guard metadataTask == nil, historyStore != nil,
              metadataGenerator != nil || ConversationMetadataService.shared.enabled else { return }
        let eligibleTurn = suggestionTurn
        let wantsSuggestions = eligibleTurn != nil && suggestionsRequestedFor != eligibleTurn
        let wantsTitle = !titleRequested && titleOverride == nil && transcript.titleAnchor != nil
        guard wantsTitle || wantsSuggestions else { return }
        let input = ConversationMetadata.Input(transcript: transcript, workflow: workflow,
                                               title: wantsTitle, suggestions: wantsSuggestions)
        guard !input.messages.isEmpty else { return }
        if wantsTitle { titleRequested = true }
        if wantsSuggestions { suggestionsRequestedFor = eligibleTurn }
        let conversation = conversationID
        let revision = workflow
        let token = metadataToken
        let generate = metadataGenerator
        metadataTask = Task { [weak self] in
            let result: ConversationMetadata.Output?
            if let generate { result = await generate(input) }
            else {
                result = await ConversationMetadataService.shared.generate(input) { [weak self] in
                    guard let self, self.metadataToken == token, self.conversationID == conversation else { return false }
                    return wantsTitle || self.suggestionTurn == eligibleTurn
                }
            }
            guard let self, !Task.isCancelled, metadataToken == token, conversationID == conversation else { return }
            metadataTask = nil
            if wantsTitle, let name = result?.validTitle {
                if (try? historyStore?.setTitle(name, for: conversation, manual: false)) == true {
                    titleOverride = name
                    refreshHistory()
                } else if let stored = try? historyStore?.savedTitle(for: conversation) {
                    titleOverride = stored
                }
            }
            if wantsSuggestions, workflow == revision, suggestionTurn == eligibleTurn {
                suggestions = result?.validSuggestions ?? []
            }
            requestMetadata()
        }
    }

    private var suggestionTurn: UUID? {
        guard status == .ready, queue.isEmpty, permissions.isEmpty, !needsWorkflowRefresh,
              workflow?.awaitingDecision != true, target?.project?.observer != true,
              let turn = completedTurn, !turn.cancelled, !turn.failed,
              !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return turn.id
    }

    private func resetMetadata(keepingTitle: Bool = false) {
        metadataTask?.cancel()
        metadataTask = nil
        metadataToken = UUID()
        if !keepingTitle {
            titleRequested = false
            titleOverride = nil
        }
        suggestionsRequestedFor = nil
        suggestions = []
        optionFeedback = nil
        workflow = nil
        needsWorkflowRefresh = false
    }

    private func saveHistoryIfNeeded(force: Bool = false) {
        guard let historyStore, let historyKey else { return }
        if target?.project == nil { drafts[conversationID] = draft.isEmpty ? nil : draft }
        guard force || (!transcript.messages.isEmpty &&
                        (persistedConversationID != conversationID || persistedTranscriptRevision != transcript.revision)) else { return }
        do {
            try historyStore.save(transcript, id: conversationID, agent: historyKey, allowEmpty: force,
                                  countsAsActivity: !force)
            persistedConversationID = conversationID
            persistedTranscriptRevision = transcript.revision
        } catch {
            historyError = error.localizedDescription
        }
    }

    private func stopConnection(recordingClose: Bool = true) {
        if recordingClose && connection != nil { recordDiagnostic(.connectionClosed) }
        closeQuestions()
        closedQuestionIDs.removeAll()
        acceptsNativeQuestions = false
        finishQueuedDelivery(success: false)
        if let steering {
            composerFeedback = "Orientação sem confirmação. Confira a conversa antes de reenviar."
            if let id = steering.item, var item = queue.first(where: { $0.id == id }) {
                item.state = .uncertain
                _ = replaceQueued(item, previous: .submitting)
                heldQueue = true
            }
        }
        steering = nil
        remoteTurn = nil
        sendAfterStop = nil
        submittedDraft = nil
        cancelRecovery()
        checkpoint?.cancel()
        checkpoint = nil
        connection = nil
        if pendingOption != nil { optionFeedback = "A conexão foi interrompida durante a alteração. Confira a opção ao reconectar." }
        pendingOption = nil
        contextSessionID = nil
        contextUsage = nil
        transportClient.close()
        transcript.interrupt()
        permissions.removeAll()
        stopping = false
        completedTurn = nil
        suggestions = []
    }

    private func write(_ command: Command) -> Bool {
        guard connection?.transport != nil else { return false }
        do {
            var frame = try JSONEncoder().encode(command)
            frame.append(0x0A)
            try transportClient.send(frame)
            return true
        } catch {
            recordDiagnostic(.writeFailure)
            connectionLost("Não foi possível enviar a solicitação ao agente.")
            return false
        }
    }

    private func receive(_ event: Event, attempt: UUID) {
        guard let current = connection, current.accepts(attempt) else { return }
        var confirmed: ConversationConnection?
        if event.kind == "ready" {
            var connected = current
            guard let provider = event.provider.flatMap(SetupAgent.init(rawValue:)),
                  let transport = event.transport.flatMap(ConversationTransport.init(rawValue:)) else {
                fail("Não foi possível confirmar a identidade do agente.")
                return
            }
            connected.reduce(.connected(attempt, provider, transport))
            guard connected.phase != current.phase else {
                if current.phase == .opening { fail("O agente retornado diverge do agente solicitado.") }
                return
            }
            if let expectedResumeID, event.resumeId != expectedResumeID {
                recoverRejectedSession("O agente não confirmou a sessão anterior.")
                return
            }
            confirmed = connected
        } else if current.transport == nil, event.kind != "error", event.kind != "disconnected", event.kind != "notice" {
            return
        }
        switch event.kind {
        case "ready", "accepted", "text", "progress", "tool", "toolOutput", "artifact", "permission", "permissionResolved", "done",
             "error", "disconnected":
            recordEvent(event.kind)
        default: break
        }
        if diagnostics.firstActivityDuration == nil, transcript.hasActiveTurn,
           ["accepted", "text", "progress", "tool", "toolOutput", "artifact", "permission"].contains(event.kind),
           let start = diagnostics.turnStartedAt {
            let duration = recoveryClock().timeIntervalSince(start)
            diagnostics.firstActivityDuration = duration
            Self.logger.notice("Primeira atividade \(attempt, privacy: .public) após \(duration, privacy: .public) s")
        }
        if ["text", "progress", "artifact", "tool", "toolOutput", "permission", "permissionResolved", "question",
            "questionResult"].contains(event.kind) {
            recordTurnActivity()
        }
        switch event.kind {
        case "ready", "models", "modelResult":
            if event.kind == "modelResult" {
                guard let pendingOption, event.request == pendingOption else { return }
                self.pendingOption = nil
                optionFeedback = event.text.flatMap { $0.isEmpty ? nil : $0 }
                if optionFeedback == nil { optionsForNextTurn = current.transport == .codexAppServer }
            }
            let previousModel = modelValue
            capabilities = Capabilities(modelName: event.modelName, modelValue: event.modelValue,
                                         models: event.models ?? [], controls: event.controls ?? [],
                                         commands: commands)
            if let capability = event.canAttachImage { canAttachImage = capability }
            if event.kind == "ready" {
                acceptsSteering = event.canSteer == true
                acceptsNativeQuestions = confirmed?.transport != nil && event.nativeQuestions == true && historyStore != nil
                skills = event.skills ?? []
                applyRecovery(.ready(at: recoveryClock()))
                if expectedResumeID != nil && recoveringInterruptedTurn {
                    transcript.notice("A conversa foi retomada. Confira a resposta interrompida antes de reenviar.")
                }
                recoveringInterruptedTurn = false
                transcript.resumeID = event.resumeId
                transcript.profileRevision = event.profileRevision
                transcript.remoteScope = target?.project?.journey == true ? target?.arguments.joined(separator: "\u{0}") : nil
                contextSessionID = event.sessionId ?? event.resumeId
                if let saved = transcript.contextUsage,
                   saved.isRestorable(session: contextSessionID, model: modelValue, revision: event.contextRevision) {
                    contextUsage = saved
                } else if transcript.recordContext(nil) {
                    saveHistoryIfNeeded(force: true)
                }
                if target?.project != nil { saveHistoryIfNeeded(force: true) }
                diagnostics.transport = event.transport
                diagnostics.workspace = event.workspace
                diagnostics.projectRole = event.projectRole
                diagnostics.openingDuration = diagnostics.openedAt.map { Date.now.timeIntervalSince($0) }
                recordDiagnostic(expectedResumeID == nil ? .ready : .resumed, transport: confirmed?.transport)
                detail = "Conversa pronta"
                if let confirmed { connection = confirmed }
            } else if previousModel != modelValue {
                receiveContext(nil)
            }
        case "contextUsage":
            guard let usage = event.contextUsage, usage.session == contextSessionID,
                  usage.model == nil || usage.model == modelValue else { return }
            receiveContext(usage.isValid ? usage : nil)
            return
        case "accepted":
            optionsForNextTurn = false
            remoteTurn = event.turnId
            if current.transport == .codexAppServer { recordDiagnostic(.accepted) }
        case "diagnostic":
            if event.detail == "agent_request_written", transcript.hasActiveTurn {
                recordDiagnostic(.agentRequestWritten, evidence: event.diagnostic?.evidence)
            }
        case "steerUnavailable":
            acceptsSteering = false
        case "steerResult":
            guard let delivered = steering, delivered.id == event.request else { return }
            steering = nil
            if let id = delivered.item, var item = queue.first(where: { $0.id == id }) {
                item.state = .uncertain
                let confirmed = event.text?.isEmpty ?? true
                _ = replaceQueued(item, previous: .submitting, removal: confirmed)
                if !confirmed { heldQueue = true }
            }
            if let feedback = event.text, !feedback.isEmpty {
                composerFeedback = feedback
            } else {
                transcript.recordSteering(delivered.details.prompt(delivered.draft), draft: delivered.draft)
                if delivered.item == nil, delivered.draft == draft, delivered.details == draftDetails { clearComposerDraft() }
                composerFeedback = "Orientação entregue ao turno atual."
                saveHistoryIfNeeded()
            }
        case "text":
            transcript.receiveText(event.text ?? "", itemID: event.itemId, replacing: event.replace == true)
        case "progress":
            transcript.receiveProgress(event.text ?? "", itemID: event.itemId, replacing: event.replace == true)
        case "artifact":
            if let artifact = event.artifact { transcript.receiveArtifact(artifact, itemID: event.itemId) }
        case "notice":
            if let text = event.text { transcript.notice(text) }
        case "commands":
            capabilities.commands = event.commands ?? []
        case "tool":
            if let tool = event.tool, let turn = transcript.activeMessageID {
                let tools = transcript.activities[turn]?.tools ?? []
                let index = tools.firstIndex { $0.id == tool.id }
                transcript.receiveTool(tool)
                if let status = tool.status.flatMap(ChatTool.Status.init(rawValue:)),
                   index.map({ tools[$0].status != status.rawValue }) ?? true {
                    recordDiagnostic(.toolStatus, evidence: .init(toolStatus: status.rawValue, tool: (index ?? tools.count) + 1))
                }
            }
        case "toolOutput":
            if let itemID = event.itemId, let text = event.text { transcript.receiveToolOutput(text, itemID: itemID) }
        case "permission":
            if let permission = event.permission, !permissions.contains(where: { $0.id == permission.id }) {
                transcript.receiveTool(permission.toolCall)
                permissions.append(permission)
                recordDiagnostic(.permissionRequested)
            }
        case "permissionResolved":
            permissions.removeAll { $0.id == event.request }
            if transcript.hasActiveTurn, event.request != nil { recordDiagnostic(.permissionResolved) }
        case "question":
            guard acceptsNativeQuestions, status == .waiting, !stopping, permissions.isEmpty,
                  let request = event.question, request.isValid, request.turn == remoteTurn,
                  question == nil, pendingQuestionID == nil, !closedQuestionIDs.contains(request.id) else { return }
            guard request.form == true ? current.transport == .acp : current.transport == .codexAppServer else { return }
            questionDeadline = .now + .seconds(request.timeout)
            questionExpiresAt = Date.now.addingTimeInterval(Double(request.timeout))
            question = request
            recordDiagnostic(.questionRequested)
        case "questionResult":
            guard acceptsNativeQuestions, let id = event.request,
                  let state = event.text.flatMap(ChatQuestionReceipt.State.init(rawValue:)),
                  [.written, .withdrawn, .expired, .decline, .cancel].contains(state) else { return }
            if pendingQuestionID == id {
                finishQuestion(id, state: state)
                recordDiagnostic(.questionResolved)
            } else if question?.id == id, state != .written, let message = transcript.activeMessageID {
                closedQuestionIDs.insert(id)
                question = nil
                questionDeadline = nil
                questionExpiresAt = nil
                questionError = nil
                questionReceipts.append(.init(id: id, state: state, messageID: message))
                recordDiagnostic(.questionResolved)
            }
        case "done":
            guard let turn = transcript.finish(cancelled: event.text == "cancelled", failed: event.text == "failed") else { return }
            recordDiagnostic(turn.failed ? .turnFailed : (turn.cancelled ? .turnCancelled : .turnCompleted),
                             evidence: event.diagnostic?.evidence, turn: turn.id)
            let wasStopping = stopping
            let nextAfterStop = sendAfterStop
            let pendingPermission = !permissions.isEmpty || question != nil || pendingQuestionID != nil
            closeQuestions()
            remoteTurn = nil
            sendAfterStop = nil
            stopping = false
            permissions.removeAll()
            if turn.cancelled {
                detail = "Resposta interrompida."
            } else if turn.failed {
                detail = event.detail ?? "O agente terminou o turno com erro."
                transcript.notice(detail)
            } else if turn.text.isEmpty && !turn.hasImage {
                detail = "O agente encerrou o turno sem enviar texto."
            } else {
                detail = "Conversa pronta"
            }
            applyRecovery(.resetBudget)
            Self.logger.notice("Fim do turno \(attempt, privacy: .public)")
            transition(.finishWork(attempt))
            completedTurn = turn
            let rejected = event.deliveryRejected == true
            finishQueuedDelivery(success: !turn.cancelled && !turn.failed, rejectedBeforeDelivery: rejected)
            if rejected, let submittedDraft, !hasDraftContent {
                updateDraft(submittedDraft.text)
                draftDetails = submittedDraft.details
                persistDraftDetails()
            }
            submittedDraft = nil
            if turn.cancelled || turn.failed || wasStopping { heldQueue = !queue.isEmpty }
            transcript.recordContext(contextUsage)
            saveHistoryIfNeeded()
            requestMetadata()
            if !turn.failed, wasStopping, !pendingPermission, let nextAfterStop {
                sendQueued(nextAfterStop)
            } else if !turn.cancelled && !turn.failed && !heldQueue &&
                        ComposerDelivery.canAdvance(explicit: requiresExplicitSend, stopped: wasStopping,
                                                    permission: pendingPermission, review: workflow?.awaitingDecision == true) {
                sendNextQueued()
            }
        case "error":
            var evidence = event.diagnostic?.evidence ?? .init()
            if evidence.cause == nil {
                switch event.detail {
                case "turn_timeout", "stop_unconfirmed", "resume_unavailable", "project_access_unavailable":
                    evidence.cause = event.detail
                default: evidence.cause = "agent_error"
                }
            }
            recordDiagnostic(.agentFailure, evidence: evidence)
            let reason = switch event.detail {
            case "turn_timeout": "tempo limite da resposta atingido"
            case "stop_unconfirmed": "interrupção sem confirmação"
            default: "falha do agente"
            }
            let message = event.text ?? "O agente retornou um erro."
            if event.detail == "resume_unavailable" {
                recoverRejectedSession(message)
            } else if event.detail == "project_access_unavailable" {
                diagnostics.projectAccessUnavailable = true
                fail(message, reason: "proteção de escrita indisponível")
            } else if event.detail == "turn_timeout" || event.detail == "stop_unconfirmed" ||
                        (recovery.hasRetried && status == .opening) {
                let interruption = switch event.detail {
                case "turn_timeout": evidence.deadlineMs == 300_000
                    ? "A resposta atingiu o limite de 5 minutos."
                    : "A resposta atingiu o limite de tempo."
                case "stop_unconfirmed": "O agente não confirmou a interrupção."
                default: nil as String?
                }
                connectionLost(message, reason: reason, interruption: interruption)
            } else {
                fail(message, reason: reason, interruption: "O agente encontrou um erro durante a resposta.")
            }
        case "disconnected":
            recordDiagnostic(.agentFailure, evidence: event.diagnostic?.evidence ?? .init(cause: "agent_disconnected"))
            connectionLost(event.text ?? "O agente perdeu a conexão.")
        default:
            break
        }
        if transcript.hasActiveTurn, target?.project != nil, checkpoint == nil {
            checkpoint = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.connection?.accepts(attempt) == true else { return }
                self.checkpoint = nil
                self.saveHistoryIfNeeded()
            }
        }
    }

    private func receiveContext(_ usage: ConversationContextUsage?) {
        if contextUsage != usage { contextUsage = usage }
        if (status == .ready || usage == nil), transcript.recordContext(usage) {
            saveHistoryIfNeeded(force: true)
        }
    }

    private func recoverRejectedSession(_ message: String) {
        let shouldResumeJourney = target?.project?.journey == true && status == .opening && expectedResumeID != nil
        applyRecovery(.sessionRejected)
        fail(message, reason: "sessão anterior indisponível")
        if shouldResumeJourney {
            resetRecovery()
            reconnectWithoutContext()
        }
    }

    private func fail(_ message: String, reason: String = "falha do agente", interruption: String? = nil) {
        let interrupted = transcript.hasActiveTurn
        let receivedActivity = diagnostics.firstActivityDuration != nil
        if interrupted {
            heldQueue = !queue.isEmpty
            transcript.notice(interruption ?? (receivedActivity
                ? "A resposta foi interrompida. Confira o que foi entregue antes de reenviar."
                : "Não foi possível confirmar o resultado da mensagem. Confira a conversa antes de reenviar."))
        }
        diagnostics.failure = reason
        diagnostics.failureSummary = interruption
        recordEvent(reason)
        Self.logger.notice("Conversa interrompida \(self.diagnostics.attempt?.uuidString ?? "", privacy: .public): \(reason, privacy: .public)")
        stopConnection(recordingClose: false)
        saveHistoryIfNeeded()
        detail = if interrupted {
            interruption ?? (receivedActivity ? "A resposta foi interrompida. Confira o que foi entregue antes de reenviar." :
                "Envio sem confirmação. Confira a conversa antes de reenviar.")
        } else {
            message
        }
    }

    private func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        applyRecovery(.cancel)
    }

    private func resetRecovery() {
        cancelRecovery()
        applyRecovery(.reset)
    }

    private func connectionLost(_ message: String, reason: String = "conexão encerrada", interruption: String? = nil) {
        guard let attempt = connection?.attempt else { return }
        let wasOpening = status == .opening
        let now = recoveryClock()
        recoveringInterruptedTurn = recoveringInterruptedTurn || transcript.hasActiveTurn
        fail(message, reason: reason, interruption: interruption)
        applyRecovery(.disconnected(attempt: attempt, at: now, wasOpening: wasOpening, access: recoveryAccess))
        recordDiagnostic(recovery.pendingAttempt == nil ? .recoveryUnavailable : .recoveryScheduled)
    }

    private func applyRecovery(_ action: ConversationRecovery.Action) {
        var next = recovery
        let effect = next.reduce(action)
        if next != recovery { recovery = next }
        switch effect {
        case .wait(let attempt, let delay):
            recoveryTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.recovery.pendingAttempt == attempt else { return }
                self.recoveryTask = nil
                self.applyRecovery(.delayElapsed(attempt))
            }
        case .resume:
            resumeConversation()
        case nil:
            break
        }
    }
}
