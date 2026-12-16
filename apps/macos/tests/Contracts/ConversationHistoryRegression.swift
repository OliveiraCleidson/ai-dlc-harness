import Foundation
import SQLite3

extension ConversationRegression {
    @MainActor
    static func verifyHistoricalConversation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("historical.sqlite")
        try seedHistoricalDatabase(at: database)
        let target = ConversationTarget.free(.codex)
        let id = UUID(uuidString: "20000000-0000-0000-0000-000000000000")!
        let message = UUID(uuidString: "30000000-0000-0000-0000-000000000000")!
        let foreign = UUID(uuidString: "50000000-0000-0000-0000-000000000000")!
        let corrupt = UUID(uuidString: "60000000-0000-0000-0000-000000000000")!

        for pass in 0..<3 {
            let store = ChatHistoryStore(databaseURL: database)
            let transport = TransportFixture()
            let model = ConversationViewModel(history: store, transport: transport, metadataGenerator: { _ in nil })
            defer { model.close() }
            model.activate(target, restoreLatest: false, startConnection: false)
            precondition(!model.restore(corrupt), "FA35 corrupted history should fail closed")
            precondition(!model.restore(foreign), "FA35 another agent must retain separate history")
            precondition(model.restore(id), "FA35 pre-receipt history must load")
            precondition(model.title == "Título histórico" && model.latestAnswer == "Resposta histórica")
            precondition(model.queue.map(\.draft) == ["Ação histórica"])
            precondition(model.draft == (pass == 0 ? "Rascunho histórico" : "Rascunho atualizado"))
            let projects = try store.projects()
            precondition(projects.map(\.name) == ["Projeto histórico"])
            if pass == 0 {
                precondition(model.questionReceipts.isEmpty)
                let reserved = try store.reserveQuestion("interrompida", conversation: id, agent: "codex", message: message)
                precondition(reserved)
                model.updateDraft("Rascunho atualizado")
            } else {
                precondition(model.questionReceipts.count == 1 && model.questionReceipts.first?.state == .uncertain)
                model.answerQuestion("interrompida", values: ["answer": "Aprovar"])
                precondition(transport.sent.isEmpty, "FA19 reopening a reserved question must send zero commands")
                if pass == 1 {
                    let repeated = try store.reserveQuestion("interrompida", conversation: id, agent: "codex", message: message)
                    precondition(!repeated, "FA19 duplicate reservation")
                }
            }
        }
        print("FA35 / FA19: histórico sintético anterior a recibos reaberto duas vezes sem reenvio.")
    }

    private static func seedHistoricalDatabase(at url: URL) throws {
        var database: OpaquePointer?
        let result = sqlite3_open(url.path, &database)
        defer { sqlite3_close(database) }
        let source = "contracts/aidlc-cli/history/sqlite/81bf6fe.sql"
        let sql = try String(contentsOfFile: source, encoding: .utf8)
        precondition(result == SQLITE_OK && sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "invalid historical fixture")
    }

    @MainActor
    static func verifyLateQuestionEvents() async throws {
        for switchProject in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = ChatHistoryStore(databaseURL: root.appendingPathComponent("chat.sqlite"))
            let transport = TransportFixture()
            let model = ConversationViewModel(history: store, transport: transport,
                                              recoveryDelays: [.milliseconds(80)], metadataGenerator: { _ in nil })
            defer { model.close() }

            let projects = try ["Origem", "Destino"].map { try store.registerProject(path: root.appendingPathComponent($0).path) }
            let origin = ConversationTarget.project(ProjectConversation(project: projects[0], profile: .preparation, agent: .codex))
            let destination = ConversationTarget.project(ProjectConversation(project: projects[switchProject ? 1 : 0],
                                                                              profile: .preparation, agent: .codex))
            let ready = #"{"kind":"ready","provider":"codex","transport":"codex-app-server","nativeQuestions":true}"#
            model.activate(origin, restoreLatest: false)
            transport.emit(ready, from: 0)
            let a = model.conversationID
            precondition(model.send("Primeiro contexto", userInitiated: true) != nil)
            transport.emit(#"{"kind":"accepted","turnId":"turn-a"}"#, from: 0)
            transport.emit(#"{"kind":"question","question":{"version":1,"id":"request-a","turn":"turn-a","timeout":120,"fields":[{"id":"answer","header":"Formato","prompt":"Qual?","options":[],"custom":true}]}}"#, from: 0)
            model.answerQuestion("request-a", values: ["answer": "A"])
            precondition(transport.sent.count == 2)
            transport.end("EOF A", from: 0)

            model.activate(nil)
            model.activate(destination, restoreLatest: false)
            let b = model.conversationID
            precondition(a != b)
            transport.emit(ready, from: 1)
            precondition(model.send("Segundo contexto", userInitiated: true) != nil)
            transport.emit(#"{"kind":"accepted","turnId":"turn-b"}"#, from: 1)
            transport.emit(#"{"kind":"question","question":{"version":1,"id":"request-b","turn":"turn-b","timeout":120,"fields":[{"id":"answer","header":"Formato","prompt":"Qual?","options":[],"custom":true}]}}"#, from: 1)
            model.updateDraft("Rascunho B")
            let transcript = model.transcript.messages
            transport.emit(#"{"kind":"questionResult","request":"request-a","text":"written"}"#, from: 0)
            transport.emit(#"{"kind":"done","text":"end_turn"}"#, from: 0)
            transport.end("EOF tardio A", from: 0)
            try await Task.sleep(for: .milliseconds(250))
            precondition(transport.arguments.count == 2 && transport.sent.count == 3, "FA30 obsolete reconnect timer or outgoing command")
            precondition(model.question?.id == "request-b" && model.questionReceipts.isEmpty && model.status == .waiting)
            precondition(model.transcript.messages == transcript && model.draft == "Rascunho B")
            let old = try store.questionReceipts(conversation: a, agent: origin.historyKey)
            let new = try store.questionReceipts(conversation: b, agent: destination.historyKey)
            precondition(old.count == 1 && old[0].state == .uncertain && new.isEmpty, "FA30 receipts must remain isolated")
        }
        print("FA30: resultado e EOF tardios ignorados no mesmo projeto e entre projetos, sem retomar a tentativa anterior.")
    }
}
