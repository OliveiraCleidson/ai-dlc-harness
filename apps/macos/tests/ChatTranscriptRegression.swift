import Foundation

@main
struct ChatTranscriptRegression {
    static func main() {
        let groups = Set(CommandLine.arguments.dropFirst())
        precondition(groups.isSubset(of: ["transcript", "documents", "storage"]), "Unknown regression group")
        if groups.isEmpty || groups.contains("transcript") {
            verifyTranscript()
            verifyMarkdown()
            try! verifyCodexTurn()
        }
        if groups.isEmpty || groups.contains("documents") { try! verifyDocumentReferences() }
        if groups.isEmpty || groups.contains("storage") {
            try! verifyActivityAndHistory()
            try! verifyProjectLibrary()
        }
    }

    private static func verifyTranscript() {
        var chat = ChatTranscript()
        let first = chat.begin("Primeira pergunta")!
        precondition(chat.begin("Envio concorrente") == nil)

        chat.receiveText("Pri")
        let answer = chat.messages.last!.id
        chat.notice("Aviso")
        chat.receiveText("meira")
        precondition(chat.messages.map(\.text) == ["Primeira pergunta", "Primeira", "Aviso"])
        precondition(chat.messages[1].id == answer)
        precondition(chat.finish() == .init(id: first, text: "Primeira"))
        precondition(chat.finish() == nil)
        chat.receiveText("Fragmento fora de turno")
        precondition(chat.messages[1].text == "Primeira")

        let second = chat.begin("Segunda pergunta")!
        chat.receiveText("Segunda")
        precondition(first != second && chat.messages.last!.id != answer)
        precondition(chat.finish() == .init(id: second, text: "Segunda"))

        let empty = chat.begin("Sem texto")!
        precondition(chat.finish() == .init(id: empty, text: ""))

        _ = chat.begin("Caiu a conexão")
        chat.receiveText("Resposta parcial")
        chat.interrupt()
        precondition(chat.finish() == nil && chat.latestAnswer == "Resposta parcial")
        _ = chat.begin("Outro envio após reconectar")
        chat.receiveText("Nova sessão")
        precondition(chat.messages.suffix(3).map(\.text) == [
            "Resposta parcial", "Outro envio após reconectar", "Nova sessão"
        ])
        print("Transcript: streaming, avisos, finalização única, turnos e falha parcial")
    }

    static func verifyCodexTurn() throws {
        var chat = ChatTranscript()
        let turn = chat.begin("Gere uma imagem")!
        chat.receiveProgress("Ge", itemID: "comment", replacing: false)
        chat.receiveTool(.init(toolCallId: "operation", title: "Gerar imagem", status: "in_progress"))
        chat.receiveProgress("Gerando a imagem.", itemID: "comment", replacing: true)
        chat.receiveTool(.init(toolCallId: "operation", status: "completed"))
        chat.receiveTool(.init(toolCallId: "command", title: "Executar comando", status: "in_progress"))
        chat.receiveToolOutput("saída ao vivo", itemID: "command")
        precondition(chat.activities[turn]?.tools.last?.output == "saída ao vivo")
        chat.receiveTool(.init(toolCallId: "command", status: "completed", output: "saída final"))
        precondition(chat.activities[turn]?.tools.last?.output == "saída final")
        chat.receiveText("A imagem está pronta.", itemID: "partial", replacing: true)
        chat.receiveText("A imagem", itemID: "final")
        chat.receiveText("A imagem está pronta. Segue o PNG.", itemID: "final", replacing: true)
        let picture = ChatArtifact(id: "digest", path: "/cache/digest.png", mimeType: "image/png")
        chat.receiveArtifact(picture, itemID: "operation")
        chat.receiveArtifact(picture, itemID: "operation")
        precondition(chat.activeImages(for: turn)["operation"] == [picture] && chat.messages.last?.artifacts == nil)
        let result = chat.finish()
        precondition(result?.text == "A imagem está pronta. Segue o PNG." && result?.hasImage == true)
        precondition(chat.messages.count == 2 && chat.messages.last?.artifacts == [picture])
        precondition(chat.activeImages(for: turn).isEmpty)
        precondition(chat.activities[turn]?.entries.map(\.id) == ["comment:comment", "tool:operation", "tool:command"])
        if case .comment(let note) = chat.activities[turn]?.entries.first {
            precondition(note.text == "Gerando a imagem.")
        } else { preconditionFailure("Missing public comment in activity") }
        let failed = chat.begin("Resposta parcial")!
        chat.receiveText("Comecei", itemID: "another")
        precondition(chat.finish(failed: true)?.failed == true)
        precondition(chat.activities[failed]?.state == .failed && chat.latestAnswer == "Comecei")
        let restored = try JSONDecoder().decode(ChatTranscript.self, from: JSONEncoder().encode(chat))
        precondition(restored.messages == chat.messages && restored.activities == chat.activities)
        let imageOnly = chat.begin("Só a imagem")!
        chat.receiveArtifact(picture, itemID: "image-only")
        precondition(chat.messages.last?.role == .user)
        precondition(chat.finish() == .init(id: imageOnly, text: "", hasImage: true))
        precondition(chat.messages.last?.artifacts == [picture])
        _ = chat.begin("Queda depois de gerar")
        chat.receiveArtifact(picture, itemID: "image-interrupted")
        chat.interrupt()
        precondition(chat.messages.last?.artifacts == [picture])
        let legacy = Data("""
        {"messages":[{"id":"10000000-0000-0000-0000-000000000000","role":"agent","text":"Histórico original"}],"activities":[]}
        """.utf8)
        let old = try JSONDecoder().decode(ChatTranscript.self, from: legacy)
        precondition(old.messages.first?.text == "Histórico original" && old.messages.first?.artifacts == nil)
        print("Codex: comentários, snapshots, anexos, deduplicação e falha parcial")
    }

    static func verifyActivityAndHistory() throws {
        var chat = ChatTranscript()
        let turn = chat.begin("Uma pergunta sobre o arquivo")!
        chat.receiveTool(.init(toolCallId: "tool-1", title: "Ler arquivo", status: "in_progress"))
        chat.receiveTool(.init(toolCallId: "tool-1", status: "completed"))
        chat.receiveTool(.init(toolCallId: "tool-2", title: "Verificar", status: "pending"))
        chat.stopRequested()
        precondition(chat.activities[turn]?.tools.map(\.title) == ["Ler arquivo", "Verificar"])
        precondition(chat.activities[turn]?.tools.map(\.status) == ["completed", "cancelled"])
        chat.receiveText("Texto parcial.")
        precondition(chat.finish(cancelled: true)?.cancelled == true)
        precondition(chat.activities[turn]?.state == .cancelled)

        let completed = chat.begin("Outra verificação")!
        chat.receiveTool(.init(toolCallId: "confirmed", status: "pending"))
        chat.receiveTool(.init(toolCallId: "unconfirmed", status: "in_progress"))
        precondition(chat.activities[completed]?.tools.map { $0.displayStatus(in: .running) } == [.pending, .inProgress])
        chat.receiveTool(.init(toolCallId: "confirmed", status: "completed"))
        _ = chat.finish()
        let closed = chat.activities[completed]!
        precondition(closed.tools.map { $0.displayStatus(in: closed.state) } == [.completed, .unconfirmed])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.sqlite3")
        let store = ChatHistoryStore(databaseURL: url)
        let id = UUID()
        try store.save(chat, id: id, agent: "kiro")
        let reopened = ChatHistoryStore(databaseURL: url)
        let entries = try reopened.list(agent: "kiro")
        let others = try reopened.list(agent: "codex")
        let restored = try reopened.load(id, agent: "kiro")
        precondition(entries.count == 1 && entries[0].id == id && entries[0].title == chat.title)
        precondition(others.isEmpty)
        precondition(restored.messages == chat.messages && restored.activities == chat.activities)
        let first = try store.registerProject(path: directory.appendingPathComponent("Primeiro projeto").path)
        let repeated = try reopened.registerProject(path: first.path)
        let second = try store.registerProject(path: directory.appendingPathComponent("Segundo projeto").path)
        let projects = try reopened.projects()
        precondition(first == repeated && first.id != second.id && Set(projects) == Set([first, second]))
        let decisionKey = "design-review:\(first.id):revision"
        let claimed = try store.claimWorkflowDecision("session-one", key: decisionKey)
        let duplicate = try reopened.claimWorkflowDecision("session-two", key: decisionKey)
        let savedDecision = try reopened.workflowDraft(decisionKey)
        precondition(claimed && !duplicate && savedDecision == "session-one")
        let draftKey = "questions:\(first.id)"
        let inserted = try store.replaceWorkflowDraft("original", key: draftKey, replacing: nil)
        let competingInsert = try reopened.replaceWorkflowDraft("outdated", key: draftKey, replacing: nil)
        let nextDraft = try reopened.replaceWorkflowDraft("from second window", key: draftKey, replacing: "original")
        let staleWrite = try store.replaceWorkflowDraft("stale overwrite", key: draftKey, replacing: "original")
        let savedDraft = try store.workflowDraft(draftKey)
        precondition(inserted && !competingInsert && nextDraft && !staleWrite && savedDraft == "from second window")
        let base = directory.appendingPathComponent("Projetos")
        let suggested = try ChatHistoryStore.Project.reserveFolder(in: base, named: "Meu primeiro projeto")
        let document = suggested.appendingPathComponent("vision.md")
        try Data("visão existente".utf8).write(to: document)
        let next = try ChatHistoryStore.Project.reserveFolder(in: base, named: "Meu primeiro projeto")
        precondition(next.lastPathComponent == "Meu primeiro projeto 2")
        let existing = try String(contentsOf: document, encoding: .utf8)
        precondition(existing == "visão existente")
        let blocked = base.appendingPathComponent("arquivo")
        try Data().write(to: blocked)
        do {
            _ = try ChatHistoryStore.Project.reserveFolder(in: blocked, named: "Meu primeiro projeto")
            preconditionFailure("A file cannot become the project root")
        } catch {
            precondition(FileManager.default.fileExists(atPath: blocked.path))
        }
        print("Atividade: atualizações por ID, cancelamento e histórico SQLite reaberto")
        print("Projetos: pastas com identificadores estáveis no SQLite")
    }

    static func verifyProjectLibrary() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectFolder = directory.appendingPathComponent("original")
        let document = projectFolder.appendingPathComponent("vision.md")
        try files.createDirectory(at: projectFolder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        try "Visão preservada".write(to: document, atomically: true, encoding: .utf8)
        let database = directory.appendingPathComponent("history.sqlite")
        let store = ChatHistoryStore(databaseURL: database)
        let project = try store.registerProject(path: projectFolder.resolvingSymlinksInPath().path)
        let reopened = ChatHistoryStore(databaseURL: database)
        try store.renameProject(project.id, to: "  Novo nome  ")
        let renamed = try reopened.projects().first!
        precondition(renamed.name == "Novo nome" && renamed.path == project.path && renamed.id == project.id)
        try store.setProjectVisibility(.archived, id: project.id)
        let archived = try reopened.projects().first!
        precondition(archived.visibility == .archived && archived.id == project.id && files.fileExists(atPath: document.path))
        try store.setProjectVisibility(.active, id: project.id)
        let restored = try reopened.projects().first!
        precondition(restored == renamed)
        try store.setProjectVisibility(.removed, id: project.id)
        let listed = try reopened.projects()
        precondition(listed.isEmpty)
        let readded = try reopened.registerProject(path: project.path)
        let content = try String(contentsOf: document, encoding: .utf8)
        precondition(readded == renamed && content == "Visão preservada")
        let nested = try store.registerProject(path: project.path + "/outro")
        do {
            try store.trashProject(project)
            preconditionFailure("Um projeto da lista impede mover sua pasta pai.")
        } catch {
            precondition(error.localizedDescription.contains("outro projeto") && files.fileExists(atPath: document.path))
        }
        try store.setProjectVisibility(.removed, id: nested.id)
        let missing = try store.registerProject(path: project.path + "/inexistente")
        do {
            try store.trashProject(missing)
            preconditionFailure("A pasta ausente precisa gerar uma falha.")
        } catch {
            let unchanged = try reopened.projects()
            precondition(unchanged.contains(missing))
        }
        try store.setProjectVisibility(.removed, id: missing.id)
        let replacement = try reopened.registerProject(path: missing.path, name: "Novo", newFolder: true)
        precondition(replacement.id != missing.id && replacement.name == "Novo")
        print("Projetos: renomear, arquivar, restaurar, remover da lista, preservar arquivos e proteger pastas aninhadas.")
    }

    static func verifyDocumentReferences() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let project = folder.appendingPathComponent("Projeto", isDirectory: true)
        try files.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let source = "docs/subpasta/origem.md"
        let review = "docs/Visão de revisão.md"
        let examples = [source, review, "aidlc-docs/aidlc-state.md", "docs/subpasta/docs/mesmo.md", "docs/mesmo.md"]
        for path in examples {
            let item = project.appendingPathComponent(path)
            try files.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "# Visão de revisão\n".write(to: item, atomically: true, encoding: .utf8)
        }

        func resolves(_ href: String) -> ProjectDocumentLink.Destination? {
            guard let url = URL(string: href),
                  let address = ProjectDocumentLink.encode(url, directory: "docs/subpasta", document: source) else { return nil }
            return ProjectDocumentLink(address)?.resolve(in: project.path)
        }
        precondition(resolves("../Vis%C3%A3o%20de%20revis%C3%A3o.md#vis%C3%A3o-de-revis%C3%A3o") ==
                     .init(path: review, anchor: "visão-de-revisão"))
        precondition(resolves("aidlc-docs/aidlc-state.md")?.path == "aidlc-docs/aidlc-state.md")
        precondition(resolves("/aidlc-docs/aidlc-state.md")?.path == "aidlc-docs/aidlc-state.md")
        precondition(resolves("docs/mesmo.md")?.path == "docs/subpasta/docs/mesmo.md")
        precondition(resolves("./aidlc-docs/aidlc-state.md") == nil)
        precondition(resolves("#vis%C3%A3o") == .init(path: source, anchor: "visão"))
        precondition(resolves(project.appendingPathComponent(review).absoluteString)?.path == review)
        precondition(resolves("../nao-existe.md") == nil)
        precondition(resolves("../../../fora.md") == nil)
        precondition(resolves("../../../Projeto/" + source) == nil)
        precondition(resolves("../../.git/config") == nil)
        precondition(resolves("file:///etc/hosts") == nil)
        precondition(resolves("file://servidor/aidlc-docs/aidlc-state.md") == nil)
        precondition(resolves("https://example.com") == nil)

        let outside = folder.appendingPathComponent("fora.md")
        try "fora".write(to: outside, atomically: true, encoding: .utf8)
        try files.createSymbolicLink(at: project.appendingPathComponent("docs/externo.md"), withDestinationURL: outside)
        precondition(resolves("../externo.md") == nil)
        precondition(resolves(outside.absoluteString) == nil)

        let blocks = ChatMarkdown.blocks(in: "# Visão de revisão\n\n## Visão de revisão\n\n[Local](#vis%C3%A3o-de-revis%C3%A3o)",
                                         projectLinks: true, projectDirectory: "docs/subpasta", projectDocument: source)
        precondition(ChatMarkdown.headingAnchors(in: blocks) == [0: "visão-de-revisão", 1: "visão-de-revisão-1"])
        guard case .prose(let link, _, _, _) = blocks.last,
              let address = link.runs.first?.link else { preconditionFailure("Âncora perdeu o link") }
        precondition(ProjectDocumentLink(address)?.resolve(in: project.path) == .init(path: source, anchor: "visão-de-revisão"))
        print("Referências Markdown: caminhos relativos, raiz, nomes codificados, seções e limites do projeto.")
    }

    static func verifyMarkdown() {
        let source = """
        ## Título

        3. terceiro
        4. quarto

        [Documentação](https://example.com) e [inválido](javascript:alert).

        ```swift
        let x = 1

        ```
        """
        let blocks = ChatMarkdown.blocks(in: source)
        precondition(blocks.count == 5)
        guard case .prose(let title, nil, 2?, false) = blocks[0],
              case .prose(let item, "3."?, nil, false) = blocks[1],
              case .prose(let links, nil, nil, false) = blocks[3],
              case .code(let code, "swift"?) = blocks[4] else {
            preconditionFailure("Expected heading, list, prose and code blocks")
        }
        precondition(String(title.characters) == "Título")
        precondition(String(item.characters) == "terceiro")
        precondition(links.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com"])
        precondition(code == "let x = 1\n\n")
        let tokens = ChatMarkdown.tokens(in: code, language: "swift")
        precondition(tokens.map(\.text).joined() == code)
        precondition(tokens.contains { $0.tone == .keyword && $0.text == "let" })
        precondition(tokens.contains { $0.tone == .literal && $0.text == "1" })
        precondition(ChatMarkdown.tokens(in: code, language: "unknown").map(\.text) == [code])
        guard case .code(let partial, "swift"?) = ChatMarkdown.blocks(in: "```swift\nlet x =")[0] else {
            preconditionFailure("Incomplete code must remain readable during streaming")
        }
        precondition(partial == "let x =\n")
        let projectMarkdown = "[Relatório](relatorio.html) e `aidlc-docs/aidlc-state.md` e [fora](/etc/hosts)"
        if case .prose(let projectText, _, _, _) = ChatMarkdown.blocks(in: projectMarkdown, projectLinks: true, projectDirectory: "docs")[0] {
            precondition(projectText.runs.compactMap(\.link).map(\.absoluteString) == [
                "aidlc-file://project/docs/relatorio.html", "aidlc-file://project/aidlc-docs/aidlc-state.md",
                "aidlc-file://absolute/etc/hosts"
            ])
        } else {
            preconditionFailure("Expected project Markdown links")
        }
        let artifact = """
        <!-- instrução
        interna -->
        # Artefato
        Um <!-- comentário inline --> texto.
        \u{60}<!-- exemplo inline -->\u{60}
        \u{60}\u{60}\u{60}html
        <!-- exemplo citado -->
        \u{60}\u{60}\u{60}
        """
        let rendered = ChatMarkdown.blocks(in: artifact, hideHTMLComments: true).map { block in
            switch block {
            case .prose(let text, _, _, _): String(text.characters)
            case .code(let code, _): code
            }
        }.joined(separator: "\n")
        precondition(rendered.contains("Artefato") && rendered.contains("<!-- exemplo inline -->"))
        precondition(rendered.contains("<!-- exemplo citado -->"))
        precondition(!rendered.contains("instrução") && !rendered.contains("comentário inline"))
        precondition(ChatMarkdown.blocks(in: "<!-- só metadados -->", hideHTMLComments: true).isEmpty)

        let samples: [(path: String, source: String, highlighted: String, tone: ChatMarkdown.Token.Tone)] = [
            ("config.YAML", "port: 3000 # listen", "# listen", .comment),
            ("config.toml", "enabled = true", "enabled", .keyword),
            (".env.example", "BASE_URL=https://example.com", "BASE_URL", .keyword),
            ("Dockerfile.dev", "FROM alpine", "FROM", .keyword),
            ("api.ts", "const fetchURL = 'https://example.com'", "'https://example.com'", .literal),
            ("design.excalidraw", #"{"visible":false}"#, "false", .keyword),
            ("report.html", "<!-- author --><h1>Texto</h1>", "<!-- author -->", .comment),
            ("theme.css", "color: #f0a;", "#f0a", .literal),
            ("query.sql", "SELECT id -- comment", "SELECT", .keyword),
            ("flow.mmd", "flowchart LR\nA --> B", "flowchart", .keyword),
            ("notes.md", "# Header", "#", .keyword)
        ]
        for sample in samples {
            let tokens = ChatMarkdown.tokens(in: sample.source, language: ChatMarkdown.language(forPath: sample.path))
            precondition(tokens.map(\.text).joined() == sample.source)
            precondition(tokens.contains { $0.text == sample.highlighted && $0.tone == sample.tone }, sample.path)
        }
        let unknown = ChatMarkdown.tokens(in: "false + true", language: ChatMarkdown.language(forPath: "notes.txt"))
        precondition(unknown.count == 1 && unknown[0].tone == .plain)
        print("Markdown: título, lista, links e bloco de código completo e parcial")
        print("Artefatos: comentários ocultos na leitura, exemplos preservados e realce por tipo de arquivo.")
    }
}
