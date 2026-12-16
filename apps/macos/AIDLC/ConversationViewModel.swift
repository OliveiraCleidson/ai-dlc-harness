import Combine
import Foundation

@MainActor
final class ConversationViewModel: ObservableObject {
    enum Status {
        case opening, ready, waiting, closed
    }

    private struct Event: Decodable {
        let kind: String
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

    struct QueuedMessage: Identifiable {
        let id = UUID()
        let text: String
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
        var intent: StageIntent?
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
        var id: String { value }
    }

    typealias CompletedTurn = ChatTranscript.CompletedTurn

    @Published private(set) var completedTurn: CompletedTurn?
    @Published private(set) var transcript = ChatTranscript()
    @Published private(set) var permissions: [PermissionRequest] = []
    @Published private(set) var stopping = false
    @Published private(set) var draft = ""
    @Published private(set) var attachment: TextAttachment?
    @Published private(set) var history: [ChatHistoryStore.Entry] = []
    @Published private(set) var historyError: String?

    private let historyStore: ChatHistoryStore?
    private let historyKeyOverride: String?
    private(set) var conversationID = UUID()
    private var drafts: [UUID: String] = [:]

    private let transportClient: any ACPTransport

    init(history: ChatHistoryStore? = nil, historyKeyOverride: String? = nil,
         transport: any ACPTransport = ProcessACPTransport()) {
        historyStore = history
        self.historyKeyOverride = historyKeyOverride
        transportClient = transport
    }

    struct TextAttachment {
        let name: String
        let text: String
    }
    private struct Capabilities {
        var modelName: String?
        var modelValue: String?
        var models: [Model] = []
        var controls: [Control] = []
        var commands: [SlashCommand] = []
    }

    @Published private var capabilities = Capabilities()
    @Published private(set) var detail = "Sessão encerrada."
    var modelName: String? { capabilities.modelName }
    var modelValue: String? { capabilities.modelValue }
    var models: [Model] { capabilities.models }
    var controls: [Control] { capabilities.controls }
    var commands: [SlashCommand] { capabilities.commands }
    @Published private(set) var queue: [QueuedMessage] = []

    @Published private(set) var target: ConversationTarget?
    @Published private(set) var connection: ConversationConnection?

    var status: Status { Self.status(of: connection) }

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

    var agent: SetupAgent? { target?.agent }
    var latestAnswer: String? { transcript.latestAnswer }
    var requiresExplicitSend: Bool { target?.project?.profile == .execution }
    var readyAttempt: UUID? { status == .ready ? connection?.attempt : nil }

    func workflowIdentity(for projectID: UUID) -> String? {
        guard target?.project?.project.id == projectID, requiresExplicitSend, status == .ready else { return nil }
        return transcript.resumeID ?? conversationID.uuidString
    }

    func activate(_ target: ConversationTarget?, restoreLatest: Bool = true) {
        guard self.target != target else { return }
        saveHistoryIfNeeded()
        stopConnection()
        conversationID = UUID()
        transcript.clear()
        draft = ""
        attachment = nil
        queue.removeAll()
        history = []
        historyError = nil
        resetCapabilities()
        self.target = target

        guard let target else {
            detail = "Sessão encerrada."
            return
        }
        if target.project != nil && restoreLatest {
            refreshHistory()
            if let latest = history.first, restore(latest.id) {
                reconnect()
                return
            }
        }
        open()
    }

    func reconnect() {
        guard status == .closed, let target else { return }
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
        guard status == .closed, target != nil else { return }
        if !transcript.messages.isEmpty {
            transcript.notice("Nova sessão ACP. O agente começa sem o contexto anterior.")
        }
        transcript.resumeID = nil
        transcript.profileRevision = nil
        open()
    }

    func reloadExecutionProfile(projectID: UUID) {
        guard target?.project?.project.id == projectID, requiresExplicitSend else { return }
        transcript.notice("Skills do AI-DLC atualizadas. A nova sessão usa o andamento salvo no projeto.")
        stopConnection()
        transcript.resumeID = nil
        transcript.profileRevision = nil
        saveHistoryIfNeeded()
        open()
    }

    private func resetCapabilities() {
        capabilities = Capabilities()
    }

    private func open(resuming resumeID: String? = nil) {
        guard let target else { return }
        stopConnection()
        resetCapabilities()
        let attempt = UUID()
        connection = ConversationConnection(target: target, attempt: attempt)
        detail = resumeID == nil ? "Abrindo sessão ACP…" : "Retomando sessão ACP…"

        var arguments = target.arguments
        if let resumeID {
            arguments.append(resumeID)
            if target.project != nil, let revision = transcript.profileRevision { arguments.append(revision) }
        }
        let decoder = JSONDecoder()
        do {
            try transportClient.start(arguments, receive: { [weak self] data in
                guard let event = try? decoder.decode(Event.self, from: data) else { return }
                self?.receive(event, attempt: attempt)
            }, ended: { [weak self] message in
                guard let self, self.connection?.accepts(attempt) == true else { return }
                self.fail(message)
            })
        } catch {
            fail("Não foi possível executar o cliente ACP.")
        }
    }

    func updateDraft(_ value: String) { draft = value }
    func removeAttachment() { attachment = nil }

    func send(_ text: String, intent: StageIntent? = nil) -> UUID? {
        guard !text.isEmpty, status == .ready else { return nil }
        guard text.utf8.count <= 12_000 else {
            detail = "A mensagem é longa demais para enviar de uma vez."
            return nil
        }

        guard write(Command(text: text, intent: intent)) else { return nil }
        let id = transcript.begin(text)
        beginWork()
        detail = "Aguardando resposta…"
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
        attachment = TextAttachment(name: url.lastPathComponent, text: content)
    }

    private struct AttachmentError: LocalizedError {
        var errorDescription: String? { "Escolha um arquivo de texto UTF-8 de até 8 KB." }
    }

    func sendDraft() -> UUID? {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let attachment {
            let description = "Arquivo anexado: \(attachment.name)\n\n\(attachment.text)"
            text = text.isEmpty ? description : "\(text)\n\n\(description)"
        }
        guard !text.isEmpty else { return nil }
        if transcript.hasActiveTurn, status == .waiting, !stopping {
            guard text.utf8.count <= 12_000, queue.count < 5 else {
                detail = "A fila comporta até cinco mensagens de até 12 KB."
                return nil
            }
            let pending = QueuedMessage(text: text)
            queue.append(pending)
            draft = ""
            attachment = nil
            return pending.id
        }
        guard let id = send(text) else { return nil }
        draft = ""
        attachment = nil
        return id
    }

    func removeQueued(_ id: UUID) {
        queue.removeAll { $0.id == id }
    }

    func sendNextQueued() {
        guard let next = queue.first, send(next.text) != nil else { return }
        queue.removeFirst()
    }

    func appendVoiceDraft(_ text: String) {
        draft = draft.isEmpty ? text : draft + "\n" + text
    }

    func selectModel(_ value: String) {
        guard status == .ready, value != modelValue, models.contains(where: { $0.value == value }),
              write(Command(model: value)) else { return }
        beginWork()
        detail = "Alterando modelo…"
    }

    func select(_ control: Control, value: String) {
        guard status == .ready, value != control.currentValue,
              controls.contains(where: { $0.id == control.id && $0.choices.contains { $0.value == value } }),
              write(Command(control: control.id, value: value)) else { return }
        beginWork()
        detail = "Alterando opção do agente…"
    }

    func cancelTurn() {
        guard transcript.hasActiveTurn, !stopping, write(Command(cancel: true)) else { return }
        stopping = true
        transcript.stopRequested()
        detail = "Interrompendo resposta…"
    }

    func answer(_ request: PermissionRequest, option: PermissionRequest.Option?) {
        guard permissions.contains(where: { $0.id == request.id }),
              write(Command(permission: request.id, option: option?.id)) else { return }
        permissions.removeAll { $0.id == request.id }
    }

    func newConversation() {
        guard status != .waiting, target != nil else { return }
        saveHistoryIfNeeded()
        conversationID = UUID()
        transcript.clear()
        draft = ""
        attachment = nil
        queue.removeAll()
        open()
    }

    func refreshHistory() {
        guard let historyStore, let target else { return }
        do {
            history = try historyStore.list(agent: historyKeyOverride ?? target.historyKey)
            historyError = nil
        } catch {
            history = []
            historyError = error.localizedDescription
        }
    }

    func restore(_ id: UUID) -> Bool {
        guard status != .waiting, let historyStore, let target else { return false }
        if id == conversationID { return true }
        do {
            let saved = try historyStore.load(id, agent: historyKeyOverride ?? target.historyKey)
            saveHistoryIfNeeded()
            stopConnection()
            conversationID = id
            transcript.restore(saved)
            draft = drafts[id] ?? ""
            attachment = nil
            queue.removeAll()
            resetCapabilities()
            detail = saved.resumeID == nil ? "Histórico local. Reconecte para abrir uma nova sessão." :
                "Histórico local. Retome para carregar o contexto do agente."
            historyError = nil
            return true
        } catch {
            historyError = error.localizedDescription
            return false
        }
    }

    func close() { activate(nil) }

    private func saveHistoryIfNeeded() {
        guard let historyStore, let target else { return }
        drafts[conversationID] = draft.isEmpty ? nil : draft
        do {
            try historyStore.save(transcript, id: conversationID, agent: historyKeyOverride ?? target.historyKey)
        } catch {
            historyError = error.localizedDescription
        }
    }

    private func stopConnection() {
        connection = nil
        transportClient.close()
        transcript.interrupt()
        permissions.removeAll()
        stopping = false
        completedTurn = nil
    }

    private func write(_ command: Command) -> Bool {
        guard connection?.transport != nil else { return false }
        do {
            var frame = try JSONEncoder().encode(command)
            frame.append(0x0A)
            try transportClient.send(frame)
            return true
        } catch {
            fail("Não foi possível enviar a solicitação pela sessão ACP.")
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
                fail("O cliente ACP não confirmou a identidade da sessão.")
                return
            }
            connected.reduce(.connected(attempt, provider, transport))
            guard connected.phase != current.phase else {
                if current.phase == .opening { fail("O agente retornado diverge do agente solicitado.") }
                return
            }
            confirmed = connected
        } else if current.transport == nil, event.kind != "error", event.kind != "notice" {
            return
        }
        switch event.kind {
        case "ready", "models", "modelResult":
            capabilities = Capabilities(modelName: event.modelName, modelValue: event.modelValue,
                                         models: event.models ?? [], controls: event.controls ?? [],
                                         commands: commands)
            if event.kind == "ready" {
                transcript.resumeID = event.resumeId
                transcript.profileRevision = event.profileRevision
            }
            if event.kind != "models" {
                detail = event.text ?? "Sessão ACP aberta"
                if let confirmed {
                    connection = confirmed
                } else {
                    transition(.finishWork(attempt))
                }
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
            if let tool = event.tool { transcript.receiveTool(tool) }
        case "toolOutput":
            if let itemID = event.itemId, let text = event.text { transcript.receiveToolOutput(text, itemID: itemID) }
        case "permission":
            if let permission = event.permission, !permissions.contains(where: { $0.id == permission.id }) {
                transcript.receiveTool(permission.toolCall)
                permissions.append(permission)
            }
        case "permissionResolved":
            permissions.removeAll { $0.id == event.request }
        case "done":
            guard let turn = transcript.finish(cancelled: event.text == "cancelled", failed: event.text == "failed") else { return }
            let wasStopping = stopping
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
                detail = connection?.transport == .codexAppServer ? "Sessão Codex aberta" : "Sessão ACP aberta"
            }
            transition(.finishWork(attempt))
            completedTurn = turn
            saveHistoryIfNeeded()
            if !turn.cancelled && !turn.failed && !wasStopping && !requiresExplicitSend { sendNextQueued() }
        case "error":
            fail(event.text ?? "O agente retornou um erro ACP.")
        default:
            break
        }
    }

    private func fail(_ message: String) {
        stopConnection()
        saveHistoryIfNeeded()
        detail = message
    }
}
