import Foundation

@MainActor
enum ChatContractRegression {
    struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ step: String) throws {
        guard condition() else { throw Failure(detail: step) }
    }

    static func run(arguments: [String]) async throws {
        try require(arguments.count == 2, "expected scenario and handoff directory")
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        switch arguments[0] {
        case "isolated", "receipt":
            try isolated(root, checkResult: arguments[0] == "receipt")
        case "question-limits":
            try questionLimits(root)
        case "content":
            try content(root)
        case "framing":
            try await framing(root)
        case "forms", "form-receipts":
            try forms(root, checkResult: arguments[0] == "form-receipts")
        case "codex", "codex-disabled":
            try await codex(root, enabled: arguments[0] == "codex")
        default:
            throw Failure(detail: "unknown scenario \(arguments[0])")
        }
    }

    private static func records(_ root: URL, _ name: String) throws -> [Data] {
        try Data(contentsOf: root.appendingPathComponent(name)).split(separator: 10).map { Data($0) }
    }

    private static func model(_ store: ChatHistoryStore, _ transport: any ACPTransport) -> ConversationViewModel {
        ConversationViewModel(history: store, transport: transport, recoveryDelays: [], metadataGenerator: { _ in nil })
    }

    private static func isolated(_ root: URL, checkResult: Bool) throws {
        let store = ChatHistoryStore(databaseURL: root.appendingPathComponent(checkResult ? "receipt.sqlite" : "isolated.sqlite"))
        for (name, advertised) in [("events.jsonl", true), ("no-capability.jsonl", false)] {
            let frames = try records(root, name)
            try require(frames.count == 3, "Go → Swift: expected ready, accepted and question")
            let transport = TransportFixture()
            let viewModel = model(store, transport)
            defer { viewModel.close() }
            viewModel.activate(.free(.codex), restoreLatest: false)
            transport.emit(frames[0], from: 0)
            try require(viewModel.send("Pergunte", userInitiated: true) != nil, "Go → Swift $.kind: ready must enable sending")
            for frame in frames.dropFirst() { transport.emit(frame, from: 0) }
            try require((viewModel.question != nil) == advertised, "Go → Swift $.nativeQuestions: capability and question projection diverged")
            guard let question = viewModel.question else { continue }
            try require(question.id == "test-question" && question.turn == "turn" && question.timeout == 120,
                        "Go → Swift $.question: wrong identity, turn or timeout")
            try require(question.fields.map(\.id) == ["format", "notes"] &&
                        question.fields[0].options.map(\.label) == ["Curto", "Completo"] && question.fields[1].custom,
                        "Go → Swift $.question.fields: lost ordering, labels or custom-answer capability")
            viewModel.answerQuestion(question.id, values: ["format": "Curto", "notes": "Resumo"])
            viewModel.answerQuestion(question.id, values: ["format": "Curto", "notes": "Resumo"])
            try require(transport.sent.count == 2 && transport.sent[1].last == 10, "Swift → Go: expected one LF-terminated response after the prompt")
            let reserved = try store.questionReceipts(conversation: viewModel.conversationID, agent: "codex")
            try require(reserved.count == 1 && reserved.first?.state == .uncertain,
                        "SQLite: reopening the in-flight reservation must be uncertain")
            if checkResult {
                for frame in try records(root, "result.jsonl") { transport.emit(frame, from: 0) }
                try require(viewModel.questionReceipts.first?.state == .written && viewModel.status == .ready,
                            "Go → Swift $.text: written receipt and done must be projected")
            } else {
                try transport.sent[1].write(to: root.appendingPathComponent("command.jsonl"))
            }
        }
    }

    private static func questionLimits(_ root: URL) throws {
        struct Probe: Decodable {
            let name: String
            let goAccepted: Bool
            let request: ChatQuestionRequest
        }
        let probes = try records(root, "question-limits.jsonl").map { try JSONDecoder().decode(Probe.self, from: $0) }
        let allowed: Set<String> = ["one-field-one-second", "five-fields-120-seconds", "eight-options",
                                    "multibyte-at-limit", "unicode-distinct-labels"]
        let denied: Set<String> = ["no-fields", "six-fields", "nine-options", "zero-seconds", "121-seconds",
                                   "multibyte-over-limit", "repeated-ids", "nul-field-id", "nul-request-id",
                                   "unicode-equivalent-labels", "unicode-equivalent-field-ids"]
        try require(Set(probes.map(\.name)) == allowed.union(denied) && probes.count == allowed.count + denied.count,
                    "FA34 question validation: incomplete boundary matrix")
        for probe in probes {
            let expected = allowed.contains(probe.name)
            let swiftAccepted = probe.request.isValid
            try require(swiftAccepted == expected && probe.goAccepted == expected,
                        "FA34 question validation \(probe.name): expected \(expected), Go=\(probe.goAccepted), Swift=\(swiftAccepted)")
        }
    }

    private static func content(_ root: URL) throws {
        let frames = try records(root, "content.jsonl")
        try require(frames.count == 29, "FA34 content: incomplete event matrix")
        let store = ChatHistoryStore(databaseURL: root.appendingPathComponent("content.sqlite"))
        let transport = TransportFixture()
        let viewModel = model(store, transport)
        defer { viewModel.close() }
        viewModel.activate(.free(.codex), restoreLatest: false)
        transport.emit(frames[0], from: 0)
        try require(viewModel.canAttachImage && viewModel.skills.map(\.name) == ["revisar"], "Go → Swift $.skills or $.canAttachImage")
        viewModel.selectModel("b")
        transport.emit(frames[1], from: 0)
        try require(viewModel.pendingOption != nil && viewModel.modelValue == "a", "stale model result altered the selected model")
        let option = try JSONSerialization.jsonObject(with: transport.sent[0]) as? [String: Any]
        guard let request = option?["optionRequest"] as? String else { throw Failure(detail: "missing model request ID") }
        transport.emit(#"{"kind":"modelResult","request":"\#(request)","modelValue":"a","text":"Opção recusada"}"#, from: 0)
        try require(viewModel.pendingOption == nil && viewModel.optionFeedback == "Opção recusada", "model rejection was not projected")
        let image = ComposerImage(id: "synthetic.png", name: "Imagem", bytes: 32, path: "/fixture")
        let editor = "Pedido sintético @docs/a.md $revisar"
        let details = ComposerDraftDetails(images: [image], references: ["docs/a.md"], skillNames: ["revisar"])
        let direct = viewModel.send("Pedido sintético", userInitiated: true, images: [image],
                                    editorText: editor, payload: details)
        guard let id = direct else { throw Failure(detail: "Swift → Go content: prompt was not sent") }
        transport.emit(frames[2], from: 0)
        viewModel.updateDraft("Oriente")
        viewModel.steerDraft()
        transport.emit(Data(#"{"kind":"truncated""#.utf8), from: 0)
        for frame in frames[3...16] { transport.emit(frame, from: 0) }
        guard let permission = viewModel.permissions.first, let allow = permission.options.first else {
            throw Failure(detail: "Go → Swift $.permission: active provider permission missing")
        }
        viewModel.answer(permission, option: allow)
        for frame in frames[17...22] { transport.emit(frame, from: 0) }
        let activity = viewModel.transcript.activities[id]
        try require(viewModel.latestAnswer == "Resposta canônica" && viewModel.completedTurn?.hasImage == true,
                    "Go → Swift $.text and $.artifact: expected replacement and attached image")
        try require(activity?.tools.first?.status == "completed" && activity?.tools.first?.output == "Saída",
                    "Go → Swift $.tool: separate output must stay correlated")
        try require(activity?.entries.contains(where: {
            if case .comment(let note) = $0 { return note.text == "Revisado" }
            return false
        }) == true, "Go → Swift $.progress: replacement should keep one updated entry")
        try require(viewModel.transcript.messages.contains(where: { $0.text == "Aviso sintético" }) &&
                    viewModel.permissions.isEmpty && viewModel.commands.map(\.name) == ["plan"] &&
                    viewModel.modelValue == "b" && viewModel.status == .ready,
                    "Go → Swift notice, permission resolution, command, models or done projection differs")
        try require(transport.sent.count == 4, "Swift → Go: unexpected outgoing command")
        try transport.sent.reduce(into: Data()) { $0.append($1) }.write(to: root.appendingPathComponent("content-commands.jsonl"))
        let failures = ["conexão encerrada", "sessão anterior indisponível", "proteção de escrita indisponível",
                        "tempo limite da resposta atingido", "interrupção sem confirmação", "falha do agente"]
        for (frame, reason) in zip(frames.dropFirst(23), failures) {
            let transport = TransportFixture()
            let model = model(store, transport)
            defer { model.close() }
            model.activate(.free(.codex), restoreLatest: false)
            transport.emit(frames[0], from: 0)
            transport.emit(frame, from: 0)
            transport.end("EOF após falha", from: 0)
            try require(model.status == .closed && model.diagnostics.failure == reason &&
                        transport.arguments.count == 1 && transport.sent.isEmpty,
                        "Go → Swift error/EOF: expected \(reason) with one closed attempt")
            if reason == "tempo limite da resposta atingido" {
                try require(model.diagnosticReport.contains(#""cause":"turn_timeout""#) &&
                            model.diagnosticReport.contains(#""deadlineMs":300000"#), "Go → Swift: missing structured deadline")
            }
        }
    }

    private static func framing(_ root: URL) async throws {
        let wire = Data("{\"kind\":\"text\",\"text\":\"Olá 🌸\"}\n\n{\"kind\":\"done\"}\n{\"kind\":\"future\"}".utf8)
        let rows = wire.split(separator: 0x0A).map { Data($0) }
        for split in 0...wire.count {
            var buffer = ACPLineBuffer()
            let first = buffer.append(wire.prefix(split))
            let second = buffer.append(wire.dropFirst(split))
            try require(first + second == Array(rows.dropLast()) && buffer.pending == rows.last,
                        "Go → Swift JSONL: bytes omitted or duplicated at split \(split)")
        }
        let message = root.appendingPathComponent("bytes")
        try wire.write(to: message)
        let process = ProcessACPTransport { _ in
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/cat")
            child.arguments = [message.path]
            return child
        }
        defer { process.close() }
        var delivered: [Data] = []
        var endings: [ACPTransportEnd] = []
        try process.start([], receive: { delivered.append($0) }, ended: { endings.append($0) })
        try await wait(for: "Go → Swift JSONL: timed out waiting for EOF") { !endings.isEmpty }
        try require(delivered == rows && endings.count == 1 && endings[0].code == 0 && endings[0].unterminatedFrame,
                    "Go → Swift JSONL: final line and process status must be delivered once before EOF")
    }

    private static func forms(_ root: URL, checkResult: Bool) throws {
        for action in ["accept", "decline", "cancel", "disabled"] {
            let transport = TransportFixture()
            let viewModel = model(ChatHistoryStore(databaseURL: root.appendingPathComponent("form.sqlite")), transport)
            defer { viewModel.close() }
            viewModel.activate(.free(.claude), restoreLatest: false)
            let frames = try records(root, "form-\(action).jsonl")
            transport.emit(frames[0], from: 0)
            try require(viewModel.send("Pergunte", userInitiated: true) != nil, "ACP $.kind: ready must enable sending")
            for frame in frames.dropFirst() { transport.emit(frame, from: 0) }
            if action == "disabled" {
                try require(viewModel.question == nil && transport.sent.count == 1, "ACP disabled form was projected")
                continue
            }
            guard let question = viewModel.question else { throw Failure(detail: "ACP $.question: form missing") }
            try require(question.form == true && question.fields.map(\.id) == ["format", "include", "notes"] &&
                        question.fields[1].boolean == true && question.fields[2].optional == true,
                        "ACP $.question.fields: lost boolean or optional field")
            let values = action == "accept" ? ["format": "Curto", "include": "false"] : [:]
            viewModel.answerQuestion(question.id, values: values, action: action == "accept" ? nil : action)
            viewModel.answerQuestion(question.id, values: values, action: action == "accept" ? nil : action)
            try require(transport.sent.count == 2, "ACP: expected one answer after prompt")
            if checkResult {
                for frame in try records(root, "form-result-\(action).jsonl") { transport.emit(frame, from: 0) }
                let expected = action == "accept" ? "written" : action
                try require(viewModel.questionReceipts.first?.state.rawValue == expected, "ACP $.text: expected \(expected)")
            } else {
                try transport.sent[1].write(to: root.appendingPathComponent("form-command-\(action).jsonl"))
            }
        }
    }

    private static func wait(for step: String, until predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !predicate() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        try require(predicate(), step)
    }

    private static func codex(_ root: URL, enabled: Bool) async throws {
        let name = enabled ? "codex" : "codex-disabled"
        let run = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: false)
        let database = run.appendingPathComponent("conversation.sqlite")
        let transport = ProcessACPTransport { arguments in
            let child = Process()
            child.executableURL = root.appendingPathComponent("aidlc")
            child.currentDirectoryURL = run
            child.arguments = arguments
            child.environment = [
                "PATH": "\(root.appendingPathComponent("bin").path):/usr/bin:/bin",
                "HOME": run.path,
                "XDG_CONFIG_HOME": run.path,
                "AIDLC_TEST_DISCOVERY_DIR": run.path,
                "AIDLC_TEST_CODEX_QUESTION_CONTRACT": root.appendingPathComponent("codex-fixture.json").path,
                "AIDLC_NATIVE_QUESTIONS": enabled ? "1" : "0",
                "AIDLC_NATIVE_FORMS": "0",
            ]
            return child
        }
        let viewModel = model(ChatHistoryStore(databaseURL: database), transport)
        defer { viewModel.close() }
        viewModel.activate(.free(.codex), restoreLatest: false)
        try await wait(for: "Go → Swift $.kind: Codex process did not deliver ready") { viewModel.status == .ready }
        try require(viewModel.diagnostics.transport == "codex-app-server", "Go → Swift $.transport: expected codex-app-server")
        let message = viewModel.send("Exercite uma pergunta nativa", userInitiated: true)
        try require(message != nil, "Swift → Go: expected one prompt")
        if enabled {
            try await wait(for: "Go → Swift $.question: process did not project the native question") { viewModel.question != nil }
            guard let question = viewModel.question else { throw Failure(detail: "missing projected question") }
            try require(question.turn != message?.uuidString && question.id != "native-question" &&
                        question.fields.map(\.id) == ["format", "notes"] && question.fields[0].custom &&
                        question.fields[1].custom && question.timeout == 120, "Go → Swift $.question: unexpected identity, fields or deadline")
            let values = ["format": "Resumo em tópicos", "notes": "Inclua o resumo"]
            viewModel.answerQuestion(question.id, values: values)
            viewModel.answerQuestion(question.id, values: values)
            try await wait(for: "Go → Swift: expected written receipt and done") {
                viewModel.questionReceipts.first?.state == .written && viewModel.questionReceipts.first?.persistence == .saved &&
                    viewModel.status == .ready
            }
            let id = viewModel.conversationID
            viewModel.close()
            let reopenedTransport = TransportFixture()
            let reopened = model(ChatHistoryStore(databaseURL: database), reopenedTransport)
            defer { reopened.close() }
            reopened.activate(.free(.codex), restoreLatest: false, startConnection: false)
            try require(reopened.restore(id), "SQLite: could not reopen conversation")
            try require(reopened.questionReceipts.count == 1 && reopened.questionReceipts[0].state == .written &&
                        reopened.questionReceipts[0].messageID == message, "SQLite: expected one written receipt linked to original prompt")
            reopened.answerQuestion(question.id, values: values)
            try require(reopenedTransport.sent.isEmpty, "Swift → Go: reopened conversation resent a response")
        } else {
            try await wait(for: "disabled capability did not complete ordinary turn") { viewModel.status == .ready }
            try require(viewModel.question == nil && viewModel.questionReceipts.isEmpty, "disabled capability produced a native interaction")
        }
    }
}
