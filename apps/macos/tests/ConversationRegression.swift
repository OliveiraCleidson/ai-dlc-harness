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
    static func main() async throws {
        try verifyNavigation()
        try verifyConnectionIsolation()
        try verifySessionOptionsAndUsage()
        try verifyComposerQueue()
        try verifyComposerAlternativeDelivery()
        try verifyContextHistory()
        try verifyProjectFocusAndResume()
        try await verifyConnectionRecovery()
        try await verifyMetadata()
        try await verifyLateMetadata()
    }

    @MainActor
    static func verifyComposerAlternativeDelivery() throws {
        let fixture = TransportFixture()
        let model = ConversationViewModel(transport: fixture)
        model.activate(.free(.codex))
        fixture.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server","resumeId":"codex-app-server:sa","canSteer":true}"#, from: 0)
        precondition(model.send("Primeiro turno", userInitiated: true) != nil)
        fixture.emit(#"{"kind":"accepted","turnId":"t1"}"#, from: 0)
        model.updateDraft("Oriente com um exemplo curto")
        model.steerDraft()
        let steer = try JSONSerialization.jsonObject(with: fixture.sent[1]) as! [String: Any]
        let request = steer["deliveryRequest"] as! String
        precondition(steer["steerTurn"] as? String == "t1" && model.draft == "Oriente com um exemplo curto")
        fixture.emit(#"{"kind":"steerResult","request":"antigo"}"#, from: 0)
        precondition(!model.draft.isEmpty)
        fixture.emit(#"{"kind":"steerResult","request":"\#(request)"}"#, from: 0)
        precondition(model.draft.isEmpty && model.status == .waiting)
        model.updateDraft("Envie depois da parada")
        model.stopAndSendDraft()
        let stop = try JSONSerialization.jsonObject(with: fixture.sent[2]) as! [String: Any]
        precondition(fixture.sent.count == 3 && stop["cancel"] as? Bool == true)
        fixture.emit(#"{"kind":"done","text":"cancelled"}"#, from: 0)
        let send = try JSONSerialization.jsonObject(with: fixture.sent[3]) as! [String: Any]
        precondition(send["text"] as? String == "Envie depois da parada" && model.queue.first?.state == .submitting)
        fixture.emit(#"{"kind":"done","text":"end_turn"}"#, from: 0)
        precondition(model.queue.isEmpty)
        print("Compositor: orientação vinculada ao turno e novo envio após confirmação de parada.")
    }

    @MainActor
    static func verifyComposerQueue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = ChatHistoryStore(databaseURL: root.appendingPathComponent("chat.sqlite"))
        let target = ConversationTarget.free(.claude)
        let ready = #"{"kind":"ready","provider":"claude","transport":"acp","sessionId":"queue-session","resumeId":"queue-session"}"#
        let first = TransportFixture()
        let initial = ConversationViewModel(history: saved, transport: first)
        initial.activate(target)
        first.emit(ready, from: 0)
        precondition(initial.send("Turno anterior", userInitiated: true) != nil)
        let quote = ChatTranscript.Message(role: .agent, text: "Evidência da revisão")
        initial.quote(quote)
        initial.updateDraft("Conferir evidência em fila")
        precondition(initial.sendDraft() != nil && initial.queue.count == 1 && initial.draft.isEmpty)
        first.emit(#"{"kind":"done","text":"cancelled"}"#, from: 0)
        let id = initial.conversationID
        initial.close()

        func restore() -> (ConversationViewModel, TransportFixture) {
            let fixture = TransportFixture()
            let model = ConversationViewModel(history: saved, transport: fixture)
            model.activate(target)
            precondition(model.restore(id, targeting: target))
            model.reconnect()
            fixture.emit(ready, from: 1)
            return (model, fixture)
        }
        let (a, transportA) = restore()
        let (b, transportB) = restore()
        precondition(a.queue.first?.details.quote?.messageID == quote.id && a.queue.first?.draft == "Conferir evidência em fila")
        a.sendNextQueued()
        b.sendNextQueued()
        precondition(transportA.sent.count == 1 && transportB.sent.isEmpty)
        let (unconfirmed, unconfirmedTransport) = restore()
        precondition(unconfirmed.queue.first?.state == .submitting && unconfirmed.queueNotice?.contains("Entrega sem confirmação") == true)
        unconfirmed.sendNextQueued()
        precondition(unconfirmedTransport.sent.isEmpty)
        transportA.end("queda durante entrega", from: 1)
        let uncertain = try saved.composerQueue(id)
        precondition(uncertain.first?.state == .uncertain)
        let (c, transportC) = restore()
        c.sendNextQueued()
        precondition(transportC.sent.isEmpty && c.queue.first?.state == .uncertain)
        c.recoverQueuedDraft(uncertain[0].id)
        precondition(c.queue.isEmpty && c.draft == "Conferir evidência em fila" && c.draftDetails.quote?.messageID == quote.id)
        precondition(c.sendDraft() != nil)
        transportC.emit(#"{"kind":"done","text":"failed","detail":"referência indisponível","deliveryRejected":true}"#, from: 1)
        precondition(c.draft == "Conferir evidência em fila" && c.draftDetails.quote?.messageID == quote.id)
        print("Compositor: fila e citação persistidas, entrega única entre janelas e recuperação explícita de envio incerto.")
    }

    @MainActor
    static func verifySessionOptionsAndUsage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = ChatHistoryStore(databaseURL: root.appendingPathComponent("chat.sqlite3"))
        let fixture = TransportFixture()
        let model = ConversationViewModel(history: history, transport: fixture)
        let target = ConversationTarget.free(.codex)
        let ready = #"{"kind":"ready","provider":"codex","transport":"codex-app-server","sessionId":"codex-app-server:s","resumeId":"codex-app-server:s","modelName":"A","modelValue":"a","models":[{"value":"a","name":"A"},{"value":"b","name":"B"}],"controls":[{"id":"effort","category":"thought_level","name":"Esforço","currentValue":"medium","choices":[{"value":"medium","name":"Médio"}]}]}"#
        model.activate(target)
        fixture.emit(ready, from: 0)
        model.updateDraft("Preserve meu rascunho")
        model.selectModel("b")
        let request = model.pendingOption!
        precondition(model.status == .ready && model.sendDraft() == nil && fixture.sent.count == 1)
        fixture.emit(#"{"kind":"modelResult","request":"outro","modelValue":"b"}"#, from: 0)
        precondition(model.pendingOption == request && model.modelValue == "a")
        fixture.emit(#"{"kind":"modelResult","request":"\#(request)","text":"Modelo recusado","modelName":"A","modelValue":"a","models":[{"value":"a","name":"A"},{"value":"b","name":"B"}]}"#, from: 0)
        precondition(model.canSend && model.optionFeedback == "Modelo recusado" && model.draft == "Preserve meu rascunho")
        model.selectModel("b")
        let requested = model.pendingOption!
        fixture.emit(#"{"kind":"modelResult","request":"\#(requested)","modelName":"B","modelValue":"b","controls":[{"id":"effort","category":"thought_level","name":"Esforço","currentValue":"high","choices":[{"value":"high","name":"Alto"}]}]}"#, from: 0)
        precondition(model.optionsForNextTurn && model.controls.first?.currentValue == "high")
        precondition(model.sendDraft() != nil)
        fixture.emit(#"{"kind":"accepted"}"#, from: 0)
        precondition(!model.optionsForNextTurn && model.status == .waiting)
        let usage = #"{"kind":"contextUsage","contextUsage":{"used":9000,"window":10000,"model":"b","session":"codex-app-server:s","revision":"turn#"}}"#
        fixture.emit(usage.replacingOccurrences(of: "9000", with: "8900"), from: 0)
        precondition(model.contextUsage?.isCritical == false)
        fixture.emit(usage.replacingOccurrences(of: "9000", with: "11000"), from: 0)
        precondition(model.contextUsage?.percent == 100 && model.contextUsage?.used == 11000)
        fixture.emit(usage, from: 0)
        precondition(model.contextUsage?.percent == 90 && model.contextUsage?.isCritical == true)
        fixture.emit(#"{"kind":"text","text":"Resposta"}"#, from: 0)
        fixture.emit(#"{"kind":"done","text":"end_turn"}"#, from: 0)
        let id = model.conversationID
        let resumed = TransportFixture()
        let reopened = ConversationViewModel(history: history, transport: resumed)
        reopened.activate(target, restoreLatest: false)
        precondition(reopened.restore(id, targeting: target))
        precondition(reopened.contextUsage == nil)
        reopened.reconnect()
        precondition(resumed.arguments.count == 2)
        resumed.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server","sessionId":"codex-app-server:s","resumeId":"codex-app-server:s","modelValue":"b","contextRevision":"turn#"}"#, from: 1)
        precondition(reopened.contextUsage?.isCritical == true)
        resumed.emit(usage.replacingOccurrences(of: "codex-app-server:s", with: "foreign"), from: 1)
        precondition(reopened.contextUsage?.used == 9000)
        resumed.emit(usage.replacingOccurrences(of: "10000", with: "0"), from: 1)
        precondition(reopened.contextUsage == nil)
        let invalidated = try history.load(id, agent: target.historyKey)
        precondition(invalidated.contextUsage == nil)
        reopened.activate(.free(.kiro))
        resumed.emit(usage, from: 1)
        precondition(reopened.contextUsage == nil && reopened.status == .opening)
        print("Opções e contexto: confirmação correlacionada, erro local, rascunho, uso crítico e restauração com fronteira verificada.")
    }

    @MainActor
    static func verifyConnectionRecovery() async throws {
        let fixture = TransportFixture()
        let model = ConversationViewModel(transport: fixture, recoveryDelays: [.zero, .zero, .zero])
        func waitForAttempt(_ attempts: Int) async {
            for _ in 0..<200 where fixture.arguments.count < attempts { await Task.yield() }
            precondition(fixture.arguments.count == attempts && model.status == .opening)
        }
        model.activate(.free(.claude))
        let ready = #"{"kind":"ready","provider":"claude","transport":"acp","resumeId":"existing"}"#
        fixture.emit(ready, from: 0)
        model.updateDraft("rascunho")
        fixture.end("queda em repouso", from: 0)
        precondition(model.isRecovering)
        await waitForAttempt(2)
        precondition(fixture.arguments.count == 2 && fixture.arguments.last?.last == "existing")
        precondition(model.draft == "rascunho" && fixture.sent.isEmpty)
        fixture.emit(ready, from: 1)
        fixture.end("nova queda", from: 1)
        await waitForAttempt(3)
        fixture.emit(ready, from: 2)
        precondition(model.sendDraft() != nil)
        fixture.emit(#"{"kind":"text","text":"Resposta parcial"}"#, from: 2)
        model.updateDraft("mensagem em fila")
        precondition(model.sendDraft() != nil)
        fixture.end("queda no turno", from: 2)
        precondition(model.status == .closed && model.latestAnswer == "Resposta parcial")
        precondition(model.queue.first?.text == "mensagem em fila" && fixture.sent.count == 1)
        precondition(model.detail.contains("interrompida"))
        await waitForAttempt(4)
        fixture.emit(ready, from: 3)
        precondition(model.status == .ready && fixture.sent.count == 1 && model.queue.count == 1)
        precondition(model.send("Pergunta independente", userInitiated: true) != nil)
        fixture.emit(#"{"kind":"text","text":"Nova resposta"}"#, from: 3)
        fixture.emit(#"{"kind":"done","text":"end_turn"}"#, from: 3)
        precondition(fixture.sent.count == 2 && model.queue.count == 1)
        model.sendNextQueued()
        precondition(fixture.sent.count == 3 && model.queue.first?.state == .submitting)
        fixture.end("queda após rearmar tentativas", from: 3)
        precondition(model.queue.first?.state == .uncertain)
        await waitForAttempt(5)
        fixture.emit(#"{"kind":"error","detail":"resume_unavailable","text":"Sessão expirada"}"#, from: 4)
        precondition(model.status == .closed && model.resumeUnavailable && model.offersNewConversation && !model.canReconnect)
        model.reconnectWithoutContext()
        precondition(fixture.arguments.count == 6 && fixture.arguments.last == ["agents", "chat", "claude"])
        precondition(fixture.sent.count == 3)

        let budget = TransportFixture()
        let limited = ConversationViewModel(transport: budget, recoveryDelays: [.zero, .zero])
        limited.activate(.free(.claude))
        budget.emit(ready, from: 0)
        for attempt in 0..<2 {
            budget.end("queda transitória", from: attempt)
            for _ in 0..<200 where budget.arguments.count < attempt + 2 { await Task.yield() }
            precondition(budget.arguments.count == attempt + 2)
        }
        budget.end("tentativas esgotadas", from: 2)
        precondition(limited.status == .closed && !limited.isRecovering && limited.canReconnect)

        let stableFixture = TransportFixture()
        let stable = ConversationViewModel(transport: stableFixture, recoveryDelays: [.zero], stableConnectionInterval: 0)
        stable.activate(.free(.claude))
        for attempt in 0..<2 {
            stableFixture.emit(ready, from: attempt)
            stableFixture.end("queda depois de estabilizar", from: attempt)
            for _ in 0..<200 where stableFixture.arguments.count < attempt + 2 { await Task.yield() }
            precondition(stableFixture.arguments.count == attempt + 2)
        }
        print("Sessão: recupera em repouso e durante o turno, limita tentativas, preserva a fila e oferece nova sessão após expiração.")
    }

    @MainActor
    static func verifyMetadata() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatHistoryStore(databaseURL: folder.appendingPathComponent("history.sqlite3"))
        let fixture = TransportFixture()
        var requests: [ConversationMetadata.Input] = []
        var titleResult: CheckedContinuation<ConversationMetadata.Output?, Never>?
        let model = ConversationViewModel(history: store, transport: fixture, metadataGenerator: { input in
            requests.append(input)
            if input.wantsTitle {
                return await withCheckedContinuation { titleResult = $0 }
            }
            return .init(title: nil, suggestions: ["Quais requisitos ainda estão pendentes?",
                                                    "Quais requisitos ainda estão pendentes?", "Aprovo o plano.", "/run"])
        })
        model.activate(.free(.claude))
        fixture.emit(#"{"kind":"ready","provider":"claude","transport":"acp"}"#, from: 0)
        model.updateDraft("Especificar o checkout")
        precondition(model.sendDraft() != nil)
        for _ in 0..<100 where titleResult == nil { await Task.yield() }
        precondition(titleResult != nil && model.status == .waiting)
        let modifiedBefore = try store.list(agent: "claude").first?.modified
        precondition(model.rename("Título escolhido"))
        let modifiedAfter = try store.list(agent: "claude").first?.modified
        precondition(modifiedBefore == modifiedAfter)
        fixture.emit(#"{"kind":"text","text":"Falta decidir o fluxo de estorno."}"#, from: 0)
        fixture.emit(#"{"kind":"done"}"#, from: 0)
        titleResult?.resume(returning: .init(title: "Título tardio", suggestions: nil))
        for _ in 0..<100 where model.suggestions.isEmpty { await Task.yield() }
        precondition(model.title == "Título escolhido")
        precondition(model.suggestions == ["Quais requisitos ainda estão pendentes?"])
        precondition(requests.count == 2 && requests.last?.messages.last?.text == "Falta decidir o fluxo de estorno.")
        precondition(fixture.sent.count == 1)
        let restored = try store.list(agent: "claude").first?.title
        precondition(restored == "Título escolhido")
        let separateID = UUID()
        var separate = ChatTranscript()
        _ = separate.begin("Conferir devoluções")
        _ = separate.finish()
        try store.save(separate, id: separateID, agent: "claude")
        let generated = try store.setTitle("Fluxo de devoluções", for: separateID, manual: false)
        precondition(generated)
        try store.save(separate, id: separateID, agent: "claude")
        let titles = try store.list(agent: "claude").map(\.title)
        precondition(Set(titles) == ["Fluxo de devoluções", "Título escolhido"])
        model.close()
        print("Metadados: tarefa contextual separada, filtro de sugestões e edição manual persistente.")
    }

    @MainActor
    static func verifyLateMetadata() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatHistoryStore(databaseURL: folder.appendingPathComponent("history.sqlite3"))
        let fixture = TransportFixture()
        var suggestionResult: CheckedContinuation<ConversationMetadata.Output?, Never>?
        let model = ConversationViewModel(history: store, transport: fixture, metadataGenerator: { request in
            if request.wantsTitle { return .init(title: nil, suggestions: nil) }
            precondition(request.workflow?.stage == "requirements")
            precondition(request.messages.last?.text == "Falta rever os requisitos.")
            return await withCheckedContinuation { suggestionResult = $0 }
        })
        let project = ChatHistoryStore.Project(id: UUID(), path: folder.path)
        model.activate(.project(.init(project: project, profile: .execution, agent: .kiro)))
        model.updateWorkflow(.init(phase: "inception", stage: "requirements", revision: "v1", awaitingDecision: false), refreshed: true)
        fixture.emit(#"{"kind":"ready","provider":"kiro","transport":"acp"}"#, from: 0)
        model.updateDraft("Rever os requisitos")
        precondition(model.sendDraft() != nil)
        fixture.emit(#"{"kind":"text","text":"Falta rever os requisitos."}"#, from: 0)
        fixture.emit(#"{"kind":"done"}"#, from: 0)
        precondition(suggestionResult == nil)
        model.updateWorkflow(.init(phase: "inception", stage: "requirements", revision: "v1", awaitingDecision: false), refreshed: true)
        for _ in 0..<100 where suggestionResult == nil { await Task.yield() }
        precondition(suggestionResult != nil)
        model.updateWorkflow(.init(phase: "inception", stage: "requirements", revision: "v2", awaitingDecision: true), refreshed: true)
        suggestionResult?.resume(returning: .init(title: nil, suggestions: ["Sugestão atrasada"]))
        for _ in 0..<10 { await Task.yield() }
        precondition(model.suggestions.isEmpty)

        var transcript = ChatTranscript()
        _ = transcript.begin("mensagem interna", workflowInstruction: true)
        _ = transcript.finish()
        let user = transcript.begin("Rever checkout\n\nsenha: exemplo\n\nArquivo anexado: arquivo.md\n\nconteúdo privado")!
        transcript.rememberTitleSource(user)
        transcript.receiveText("Revisão necessária.")
        _ = transcript.finish()
        let input = ConversationMetadata.Input(transcript: transcript, workflow: nil, title: true, suggestions: true)
        precondition(input.messages.map(\.text) == ["Rever checkout", "Revisão necessária."])
        let request = try ConversationMetadataService.request(for: input, key: "test-key")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(request.url?.host == "api.openai.com" && body["tools"] == nil && body["store"] as? Bool == false)
        let payload = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(!payload.contains("test-key") && !payload.contains("conteúdo privado"))
        model.close()
        print("Metadados: aguardam etapa atualizada, descartam resultado obsoleto e excluem anexos e linhas de credenciais.")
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

        var latest = ChatTranscript()
        _ = latest.begin("atividade mais recente no contexto")
        _ = latest.finish()
        let latestID = UUID()
        try history.save(latest, id: latestID, agent: target.historyKey)
        let legacyLaunch = ConversationViewModel(history: history, transport: TransportFixture())
        legacyLaunch.activate(target)
        precondition(legacyLaunch.conversationID == latestID)
        print("Histórico: chat livre, projeto e abas anteriores preservam chaves distintas no SQLite.")
    }

    @MainActor
    static func verifyProjectFocusAndResume() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ChatHistoryStore(databaseURL: url.appendingPathComponent("history.sqlite"))
        let project = try store.registerProject(path: url.appendingPathComponent("A").path)
        let other = try store.registerProject(path: url.appendingPathComponent("B").path)
        let target = ConversationTarget.project(ProjectConversation(project: project, profile: .execution, agent: .codex,
                                                                     observer: true, assistant: true))
        let first = TransportFixture()
        let old = ConversationViewModel(history: store, transport: first)
        old.activate(target, restoreLatest: false, startConnection: false)
        old.setProjectFocus(true)
        old.configureProjectConnection(allowed: true, start: true)
        let id = old.conversationID
        let ready = #"{"kind":"ready","provider":"codex","transport":"codex-app-server","resumeId":"codex-app-server:older","profileRevision":"rev1"}"#
        first.emit(ready, from: 0)
        precondition(old.send("Conversa anterior", userInitiated: true) != nil)
        first.emit(#"{"kind":"text","text":"Histórico anterior"}"#, from: 0)
        first.emit(#"{"kind":"done"}"#, from: 0)
        old.updateDraft("rascunho com acentos e 🌸")

        old.setProjectFocus(false)
        var transcript = ChatTranscript()
        _ = transcript.begin("Conversa mais recente")
        _ = transcript.finish()
        let newerID = UUID()
        try store.save(transcript, id: newerID, agent: target.historyKey)
        old.setProjectFocus(true)
        let focus = try store.projectFocus(project.id)
        let otherFocus = try store.projectFocus(other.id)
        let entries = try store.projectConversations(project.id)
        precondition(focus == .conversation(id) && otherFocus == .legacy)
        precondition(entries.map(\.id) == [newerID, id])
        precondition(entries[1].target(in: project, displayingWith: .preparation, legacy: false) == target)
        precondition(entries[1].target(in: other, displayingWith: .preparation, legacy: false) == nil)

        let next = TransportFixture()
        let restored = ConversationViewModel(history: store, transport: next)
        restored.activate(target, restoreLatest: false, startConnection: false)
        precondition(restored.restore(id))
        precondition(restored.latestAnswer == "Histórico anterior" && restored.draft == "rascunho com acentos e 🌸")
        restored.configureProjectConnection(allowed: false, start: true)
        precondition(next.arguments.isEmpty && next.sent.isEmpty)
        restored.configureProjectConnection(allowed: true, start: true)
        restored.configureProjectConnection(allowed: true, start: true)
        precondition(next.arguments == [target.arguments + ["codex-app-server:older", "rev1"]] && next.sent.isEmpty)
        next.emit(ready, from: 0)
        precondition(restored.status == .ready && restored.conversationID == id && next.sent.isEmpty)
        let reconnected = try store.projectConversations(project.id)
        precondition(reconnected.map(\.id) == entries.map(\.id))
        precondition(reconnected.map(\.entry.modified) == entries.map(\.entry.modified))
        next.end("queda após restaurar", from: 0)
        restored.reconnect()
        next.emit(#"{"kind":"ready","provider":"codex","transport":"codex-app-server","resumeId":"wrong","profileRevision":"rev1"}"#, from: 1)
        precondition(restored.status == .closed && restored.latestAnswer == "Histórico anterior")
        precondition(restored.resumeUnavailable && restored.offersNewConversation && !restored.canReconnect)

        try store.setProjectFocus(project.id, conversation: nil)
        let closedFocus = try store.projectFocus(project.id)
        let retained = try store.projectConversations(project.id, id: id)
        precondition(closedFocus == .main && retained.first?.id == id)

        let emptyTarget = ConversationTarget.project(ProjectConversation(project: other, profile: .preparation, agent: .kiro))
        let blank = ConversationViewModel(history: store, transport: TransportFixture())
        blank.activate(emptyTarget, restoreLatest: false, startConnection: false)
        blank.setProjectFocus(true)
        blank.updateDraft("Primeira mensagem ainda não enviada")
        let blankHistory = try store.load(blank.conversationID, agent: emptyTarget.historyKey)
        let blankDraft = try store.conversationDraft(blank.conversationID)
        precondition(blankHistory.messages.isEmpty && blankDraft == "Primeira mensagem ainda não enviada")
        print("Retomada por projeto: foco distinto da atividade, rascunho persistente, identidade validada e zero reenvios.")
    }
}
