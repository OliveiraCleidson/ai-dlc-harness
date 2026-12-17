import Foundation

struct ChatTranscript: Codable {
    struct Message: Identifiable, Equatable, Codable {
        enum Role: String, Codable { case user, agent, status }
        var id = UUID()
        let role: Role
        var text: String
        var artifacts: [ChatArtifact]?
        var workflowInstruction: Bool?
        var promptDraft: String?
    }

    struct CompletedTurn: Equatable {
        let id: UUID
        let text: String
        var cancelled = false
        var failed = false
        var hasImage = false
    }

    private struct Turn {
        let id: UUID
        var answerIndex: Int?
        var items: [TextItem] = []
        var images: [(itemID: String, artifact: ChatArtifact)] = []
    }

    private struct TextItem {
        let id: String?
        var text: String
    }

    private(set) var messages: [Message] = []
    private(set) var revision = 0
    private(set) var activities: [UUID: ChatActivity] = [:]
    private var turn: Turn?
    var resumeID: String?
    var profileRevision: String?
    var remoteScope: String?
    private(set) var contextUsage: ConversationContextUsage?
    private(set) var titleAnchor: UUID?
    private enum CodingKeys: String, CodingKey { case messages, activities, resumeID, profileRevision, titleAnchor, contextUsage, remoteScope }

    var hasActiveTurn: Bool { turn != nil }
    var activeMessageID: UUID? { turn?.id }

    func isStreaming(_ id: UUID) -> Bool {
        guard let index = turn?.answerIndex else { return false }
        return messages[index].id == id
    }
    var title: String {
        guard let text = (messages.first { $0.id == titleAnchor } ?? messages.first { $0.role == .user })?.text else {
            return "Nova conversa"
        }
        return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(64))
    }

    var latestAnswer: String? { messages.last(where: { $0.role == .agent })?.text }

    @discardableResult mutating func recordContext(_ usage: ConversationContextUsage?) -> Bool {
        guard usage != contextUsage else { return false }
        contextUsage = usage
        revision += 1
        return true
    }

    mutating func rememberTitleSource(_ id: UUID) {
        if titleAnchor == nil { titleAnchor = id }
    }

    mutating func begin(_ text: String, workflowInstruction: Bool = false, promptDraft: String? = nil) -> UUID? {
        guard turn == nil, !text.isEmpty else { return nil }
        let message = Message(role: .user, text: text, workflowInstruction: workflowInstruction ? true : nil, promptDraft: promptDraft)
        append(message)
        turn = Turn(id: message.id)
        activities[message.id] = ChatActivity()
        return message.id
    }

    mutating func recordSteering(_ text: String, draft: String) {
        append(Message(role: .user, text: text, promptDraft: draft))
    }

    mutating func receiveText(_ text: String, itemID: String? = nil, replacing: Bool = false) {
        guard var active = turn, !text.isEmpty || replacing else { return }
        let index = itemID.flatMap { id in active.items.firstIndex { $0.id == id } }
            ?? (itemID == nil && active.items.last?.id == nil ? active.items.indices.last : nil)
        if let index {
            if replacing { active.items[index].text = text }
            else { active.items[index].text += text }
        } else {
            active.items.append(TextItem(id: itemID, text: text))
        }
        let combined = active.items.reduce(into: "") { answer, item in
            guard !item.text.isEmpty else { return }
            if answer.isEmpty || item.text.hasPrefix(answer) {
                answer = item.text
            } else if !answer.hasSuffix(item.text) {
                answer += "\n\n" + item.text
            }
        }
        turn = active
        if combined.isEmpty && active.answerIndex == nil { return }
        let answer = answerIndex()
        messages[answer].text = combined
        revision += 1
    }

    mutating func receiveProgress(_ text: String, itemID: String?, replacing: Bool) {
        guard let id = turn?.id, !text.isEmpty || replacing else { return }
        activities[id]?.updateProgress(text, id: itemID ?? "progress", replacing: replacing)
        revision += 1
    }

    func activeImages(for turnID: UUID) -> [String: [ChatArtifact]] {
        guard let turn, turn.id == turnID else { return [:] }
        return Dictionary(grouping: turn.images, by: \.itemID).mapValues { $0.map(\.artifact) }
    }

    mutating func receiveArtifact(_ artifact: ChatArtifact, itemID: String? = nil) {
        guard turn != nil else { return }
        if let itemID {
            if turn?.images.contains(where: { $0.itemID == itemID && $0.artifact.id == artifact.id }) == false {
                turn?.images.append((itemID, artifact))
                revision += 1
            }
        } else {
            attachImages([artifact])
        }
    }

    private mutating func attachImages(_ images: [ChatArtifact]) {
        guard !images.isEmpty else { return }
        let index = answerIndex()
        var artifacts = messages[index].artifacts ?? []
        var ids = Set(artifacts.map(\.id))
        artifacts.append(contentsOf: images.filter { ids.insert($0.id).inserted })
        messages[index].artifacts = artifacts
        revision += 1
    }

    private mutating func answerIndex() -> Int {
        if let existing = turn?.answerIndex { return existing }
        let index = messages.count
        turn?.answerIndex = index
        append(Message(role: .agent, text: ""))
        return index
    }

    mutating func introduceJourney() {
        let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        guard !messages.contains(where: { $0.id == id }) else { return }
        messages.insert(Message(id: id, role: .status, text: """
            Boas-vindas ao AI-DLC. Vamos construir juntos a visão do projeto e o ambiente técnico. Você pode começar com uma ideia e refinar os dois em várias mensagens. Depois de revisar os documentos, responda às perguntas aqui no chat e decida se quer encerrar com os artefatos ou seguir para a implementação.
            """), at: 0)
        revision += 1
    }

    mutating func notice(_ text: String) {
        guard !text.isEmpty else { return }
        append(Message(role: .status, text: text))
    }

    mutating func receiveTool(_ update: ChatTool) {
        guard let id = turn?.id else { return }
        activities[id]?.update(update)
        revision += 1
    }

    mutating func receiveToolOutput(_ text: String, itemID: String) {
        guard let id = turn?.id, !text.isEmpty else { return }
        activities[id]?.appendOutput(text, itemID: itemID)
        revision += 1
    }

    mutating func stopRequested() {
        guard let id = turn?.id else { return }
        activities[id]?.stopPendingTools()
        revision += 1
    }

    mutating func finish(cancelled: Bool = false, failed: Bool = false) -> CompletedTurn? {
        attachImages(turn?.images.map(\.artifact) ?? [])
        guard let active = turn else { return nil }
        activities[active.id]?.finish(cancelled ? .cancelled : (failed ? .failed : .completed))
        turn = nil
        revision += 1
        let answer = active.answerIndex.map { messages[$0] }
        return CompletedTurn(id: active.id, text: answer?.text ?? "", cancelled: cancelled, failed: failed,
                             hasImage: answer?.artifacts?.isEmpty == false)
    }

    mutating func interrupt() {
        guard let id = turn?.id else { return }
        attachImages(turn?.images.map(\.artifact) ?? [])
        activities[id]?.finish(.interrupted)
        turn = nil
        revision += 1
    }

    mutating func restore(_ saved: ChatTranscript) {
        interrupt()
        messages = saved.messages
        activities = saved.activities
        let unfinished = activities.keys.filter { activities[$0]?.state == .running }
        for id in unfinished { activities[id]?.finish(.interrupted) }
        if !unfinished.isEmpty {
            notice("Havia um envio em andamento. Confira a conversa antes de reenviar.")
        }
        resumeID = saved.resumeID
        remoteScope = saved.remoteScope
        profileRevision = saved.profileRevision
        contextUsage = saved.contextUsage
        titleAnchor = saved.titleAnchor
        revision += 1
    }

    mutating func clear() {
        interrupt()
        messages.removeAll()
        activities.removeAll()
        resumeID = nil
        remoteScope = nil
        profileRevision = nil
        contextUsage = nil
        titleAnchor = nil
        revision += 1
    }

    private mutating func append(_ message: Message) {
        messages.append(message)
        revision += 1
    }
}

struct ConversationContextUsage: Codable, Equatable {
    struct Category: Codable, Equatable {
        let name: String
        let tokens: Int64
        let onDemand: Bool?
    }

    let session: String
    let model: String?
    let revision: String?
    let used: Int64
    let window: Int64
    let estimated: Bool?
    let categories: [Category]?

    var isValid: Bool { used >= 0 && window > 0 }
    var fill: Double { isValid ? min(1, Double(used) / Double(window)) : 0 }
    var percent: Int { Int((fill * 100 + 1e-9).rounded(.down)) }
    var isCritical: Bool { percent >= 90 }

    func isRestorable(session: String?, model: String?, revision: String?) -> Bool {
        isValid && session == self.session && self.model != nil && self.model == model &&
            self.revision?.isEmpty == false && self.revision == revision
    }
}

struct ChatArtifact: Identifiable, Equatable, Codable {
    let id: String
    let path: String
    let mimeType: String
}

struct ChatTool: Identifiable, Equatable, Codable {
    enum Status: String {
        case pending, completed, failed, interrupted, cancelled, unconfirmed
        case inProgress = "in_progress"
        case previewUnavailable = "preview_unavailable"
    }

    struct Output: Identifiable, Equatable, Codable {
        struct TextBlock: Equatable, Codable { let type: String; let text: String? }
        let type: String
        let content: TextBlock?
        let path: String?
        let oldText: String?
        let newText: String?
        var id: String { path ?? type }
    }

    let toolCallId: String
    var title: String?
    var status: String?
    var content: [Output]?
    var output: String?
    var id: String { toolCallId }

    var isRunning: Bool {
        status == nil || status == "pending" || status == "in_progress"
    }

    var needsAttention: Bool { status == "failed" || status == "preview_unavailable" }

    func displayStatus(in activity: ChatActivity.State) -> Status {
        let current = status.flatMap(Status.init(rawValue:)) ?? .inProgress
        if activity != .running && (current == .pending || current == .inProgress) {
            return .unconfirmed
        }
        return current
    }
}

struct ChatActivity: Equatable, Codable {
    enum State: String, Codable { case running, completed, cancelled, interrupted, failed }
    struct ProgressNote: Equatable, Codable {
        let id: String
        var text: String
    }
    enum Entry: Identifiable {
        case tool(ChatTool), comment(ProgressNote)
        var id: String {
            switch self {
            case .tool(let tool): "tool:" + tool.id
            case .comment(let note): "comment:" + note.id
            }
        }
    }
    var tools: [ChatTool] = []
    private var comments: [ProgressNote]?
    private var order: [String]?
    var state: State = .running
    var started = Date.now
    var ended: Date?

    var entries: [Entry] {
        let all = tools.map(Entry.tool) + (comments ?? []).filter { !$0.text.isEmpty }.map(Entry.comment)
        guard let order else { return all }
        let indexed = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return order.compactMap { indexed[$0] }
    }

    mutating func update(_ incoming: ChatTool) {
        guard let index = tools.firstIndex(where: { $0.id == incoming.id }) else {
            record(.tool(incoming))
            tools.append(incoming)
            return
        }
        if let title = incoming.title { tools[index].title = title }
        if let status = incoming.status { tools[index].status = status }
        if let content = incoming.content { tools[index].content = content }
        if let output = incoming.output { tools[index].output = output }
    }

    mutating func appendOutput(_ text: String, itemID: String) {
        guard let index = tools.firstIndex(where: { $0.id == itemID }) else { return }
        tools[index].output = (tools[index].output ?? "") + text
    }

    mutating func updateProgress(_ text: String, id: String, replacing: Bool) {
        var current = comments ?? []
        if let index = current.firstIndex(where: { $0.id == id }) {
            if replacing { current[index].text = text }
            else { current[index].text += text }
        } else {
            let note = ProgressNote(id: id, text: text)
            record(.comment(note))
            current.append(note)
        }
        comments = current
    }

    private mutating func record(_ entry: Entry) {
        var current = order ?? tools.map { Entry.tool($0).id }
        current.append(entry.id)
        order = current
    }

    mutating func stopPendingTools() {
        settlePendingTools(as: "cancelled")
    }

    private mutating func settlePendingTools(as status: String) {
        for index in tools.indices where tools[index].isRunning {
            tools[index].status = status
        }
    }

    mutating func finish(_ outcome: State) {
        state = outcome
        ended = .now
        switch outcome {
        case .cancelled: stopPendingTools()
        case .failed: settlePendingTools(as: "failed")
        case .interrupted: settlePendingTools(as: "interrupted")
        default: break
        }
    }
}
