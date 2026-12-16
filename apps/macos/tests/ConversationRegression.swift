import Foundation

@MainActor
private final class TransportFixture: ACPTransport {
    private var receivers: [(Data) -> Void] = []
    private var endings: [(String) -> Void] = []
    private(set) var arguments: [[String]] = []
    private(set) var sent: [Data] = []
    private(set) var closes = 0

    func start(_ arguments: [String], receive: @escaping (Data) -> Void, ended: @escaping (String) -> Void) {
        self.arguments.append(arguments)
        receivers.append(receive)
        endings.append(ended)
    }

    func send(_ data: Data) { sent.append(data) }
    func close() { closes += 1 }

    func emit(_ record: String, from attempt: Int) { receivers[attempt](Data(record.utf8)) }
    func end(_ message: String, from attempt: Int) { endings[attempt](message) }
}

@main
struct ConversationRegression {
    @MainActor
    static func main() throws {
        try verifyNavigation()
        try verifyConnectionIsolation()
        try verifyContextHistory()
    }

    static func verifyNavigation() throws {
        var state = JourneyState(route: .workspace, previousRoute: .workspace,
                                 preferredAgent: .kiro, readReplies: false)
        state.reduce(.requestAgents)
        state.reduce(.showAgents)
        state.reduce(.chooseAgent(.codex))
        state.reduce(.review(.codex))
        state.reduce(.editReadReplies(true))
        state.reduce(.cancel)
        precondition(state.route == .agents && state.preferredAgent == .kiro && state.candidate == .codex)
        state.reduce(.review(.codex))
        state.reduce(.editReadReplies(true))
        state.reduce(.confirm(openConversation: true))
        precondition(state.route == .workspace && state.preferredAgent == .codex && state.readReplies)
        print("Navegação: candidato não altera a preferência antes de confirmar.")
    }

    @MainActor
    static func verifyConnectionIsolation() throws {
        let transport = TransportFixture()
        let viewModel = ConversationViewModel(transport: transport)
        let project = ChatHistoryStore.Project(id: UUID(), path: "/tmp/aidlc-test-project")
        let context = ConversationTarget.project(ProjectConversation(project: project, profile: .execution, agent: .kiro))

        viewModel.activate(.free(.codex))
        precondition(transport.arguments.last == ["agents", "chat", "codex"])
        transport.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server","modelName":"Codex A","resumeId":"codex-app-server:a"}"#, from: 0)
        precondition(viewModel.status == .ready && viewModel.modelName == "Codex A")
        precondition(viewModel.send("turno A") != nil)

        let oldCloses = transport.closes
        viewModel.activate(context)
        precondition(transport.closes > oldCloses)
        precondition(transport.arguments.last == ["project", "workflow", project.path, ProjectProfile.execution.rawValue, "kiro"])
        precondition(viewModel.agent == .kiro && viewModel.status == .opening && viewModel.modelName == nil)
        transport.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server","modelName":"obsoleto"}"#, from: 0)
        transport.end("obsoleto", from: 0)
        precondition(viewModel.status == .opening && viewModel.modelName == nil)
        transport.emit(#"{"kind":"ready","provider":"kiro","transport":"acp","modelName":"Kiro B","resumeId":"b","profileRevision":"v1"}"#, from: 1)
        precondition(viewModel.status == .ready && viewModel.requiresExplicitSend)
        precondition(viewModel.send("turno B") != nil)
        transport.emit(#"{"kind":"text","text":"obsoleto"}"#, from: 0)
        transport.emit(#"{"kind":"permission","permission":{"request":"obsoleto","toolCall":{"toolCallId":"old"},"options":[]}}"#, from: 0)
        transport.emit(#"{"kind":"done"}"#, from: 0)
        precondition(viewModel.status == .waiting && viewModel.latestAnswer == nil && viewModel.permissions.isEmpty)
        transport.emit(#"{"kind":"permission","permission":{"request":"atual","toolCall":{"toolCallId":"current"},"options":[]}}"#, from: 1)
        precondition(viewModel.permissions.map(\.request) == ["atual"])
        let renamed = ChatHistoryStore.Project(id: project.id, path: project.path, displayName: "Projeto renomeado")
        let renamedContext = ConversationTarget.project(ProjectConversation(project: renamed, profile: .execution, agent: .kiro))
        let beforeRename = transport.closes
        viewModel.activate(renamedContext)
        precondition(transport.closes == beforeRename && viewModel.permissions.map(\.request) == ["atual"])
        transport.emit(#"{"kind":"text","text":"resposta B"}"#, from: 1)
        transport.emit(#"{"kind":"done"}"#, from: 1)
        precondition(viewModel.latestAnswer == "resposta B" && viewModel.completedTurn?.text == "resposta B")

        transport.end("interrupção", from: 1)
        viewModel.reconnect()
        precondition(transport.arguments.last?.suffix(2) == ["b", "v1"])
        transport.emit(#"{"kind":"ready","provider":"kiro","transport":"acp","modelName":"obsoleto"}"#, from: 1)
        precondition(viewModel.status == .opening && viewModel.modelName == nil)
        transport.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server"}"#, from: 2)
        precondition(viewModel.status == .closed && viewModel.detail.contains("diverge"))
        print("Sessão: descarta eventos antigos, protege retomada e recusa identidade divergente.")
    }

    @MainActor
    static func verifyContextHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ChatHistoryStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
        let transport = TransportFixture()
        let model = ConversationViewModel(history: history, transport: transport)
        let project = try history.registerProject(path: directory.path)
        let target = ConversationTarget.project(ProjectConversation(project: project, profile: .preparation, agent: .kiro))
        let codex = ConversationTarget.project(ProjectConversation(project: project, profile: .preparation, agent: .codex))
        precondition(codex.historyKey != target.historyKey && codex.arguments.last == "codex")
        model.activate(.free(.kiro))
        transport.emit(#"{"kind":"ready","provider":"kiro","transport":"acp"}"#, from: 0)
        precondition(model.send("mensagem livre") != nil)
        transport.emit(#"{"kind":"done"}"#, from: 0)
        model.activate(target)
        transport.emit(#"{"kind":"ready","provider":"kiro","transport":"acp"}"#, from: 1)
        precondition(model.send("mensagem do projeto") != nil)
        transport.emit(#"{"kind":"done"}"#, from: 1)
        let freeTitles = try history.list(agent: ConversationTarget.free(.kiro).historyKey).map(\.title)
        let projectTitles = try history.list(agent: target.historyKey).map(\.title)
        precondition(freeTitles == ["mensagem livre"] && projectTitles == ["mensagem do projeto"])

        let assistantKey = "assistant:\(project.id.uuidString):codex"
        var priorAssistant = ChatTranscript()
        _ = priorAssistant.begin("conversa da aba anterior")
        _ = priorAssistant.finish()
        let assistantID = UUID()
        try history.save(priorAssistant, id: assistantID, agent: assistantKey)
        let assistant = ConversationViewModel(history: history, historyKeyOverride: assistantKey, transport: TransportFixture())
        assistant.activate(codex, restoreLatest: false)
        assistant.refreshHistory()
        precondition(assistant.history.map(\.id) == [assistantID] && assistant.restore(assistantID))
        precondition(assistant.transcript.title == "conversa da aba anterior")
        print("Histórico: chat livre, projeto e abas anteriores preservam chaves distintas no SQLite.")
    }
}
