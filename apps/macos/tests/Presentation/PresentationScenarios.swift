import Foundation

struct PresentationLayoutStability {
    private var previous: CGSize?
    private var consecutive = 0

    static func windowSize(for fittingSize: CGSize) -> CGSize {
        CGSize(width: fittingSize.width, height: fittingSize.height.rounded(.up))
    }

    mutating func observe(requested: CGSize, actual: CGSize) -> Bool {
        if requested.width != actual.width || requested.height != actual.height {
            consecutive = 0
        } else {
            let sameAsPrevious = previous?.width == actual.width && previous?.height == actual.height
            consecutive = sameAsPrevious ? consecutive + 1 : 1
        }
        previous = actual
        return consecutive >= 3
    }
}

struct PresentationScenario: Identifiable, Codable, Equatable {
    enum Surface: String, Codable, CaseIterable {
        case markdown, message, activity, image, permission, decision, suggestion, composer, transcript, question, artifact, toolApp
    }

    enum Interaction: String, Codable {
        case composer, question, toolApp
    }

    let version: Int
    let id: String
    let title: String
    let surface: Surface
    let source: String
    let expectedCode: String?
    let expectedLink: String?
    let widths: [Int]
    let interaction: Interaction?

    init(_ id: String, _ title: String, _ surface: Surface, _ source: String = "",
         code: String? = nil, link: String? = nil, widths: [Int] = [340, 680], interaction: Interaction? = nil) {
        self.version = 1
        self.id = id
        self.title = title
        self.surface = surface
        self.source = source
        self.expectedCode = code
        self.expectedLink = link
        self.widths = widths
        self.interaction = interaction
    }

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func validate(_ scenarios: [Self]) throws {
        guard !scenarios.isEmpty, scenarios.count <= 100 else {
            throw Invalid(reason: "Expected 1–100 scenarios.")
        }
        var ids = Set<String>()
        for scenario in scenarios {
            guard scenario.version == 1 else { throw Invalid(reason: "\(scenario.id): unsupported version") }
            guard scenario.id.utf8.count <= 72,
                  scenario.id.range(of: #"^[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+$"#, options: .regularExpression) != nil,
                  ids.insert(scenario.id).inserted else { throw Invalid(reason: "\(scenario.id): invalid or duplicate id") }
            guard !scenario.title.isEmpty, scenario.title.utf8.count <= 160,
                  scenario.source.utf8.count <= 65_536 else { throw Invalid(reason: "\(scenario.id): title or source size") }
            guard !scenario.widths.isEmpty, scenario.widths.count <= 4,
                  Set(scenario.widths).count == scenario.widths.count,
                  scenario.widths.allSatisfy({ (300...960).contains($0) }) else {
                throw Invalid(reason: "\(scenario.id): invalid widths")
            }
        }
    }

    static func select(_ filter: String?) throws -> [Self] {
        try validate(catalog)
        let selection = catalog.filter { filter == nil || $0.id == filter || $0.surface.rawValue == filter }
        guard !selection.isEmpty else { throw Invalid(reason: "No scenarios match \(filter ?? "").") }
        return selection
    }

    static let longCode = """
    let itens = ["Resumo", "Pendências", "Próximos passos", "Dependências", "Critérios de aceite", "Riscos e acompanhamento"]
    print(itens.joined(separator: " · "))

    /// Synthetic preview inputs only.
    let fim = "Última linha"
    """
    static let catalog: [Self] = [
        .init("markdown.code-long", "Markdown com código longo", .markdown, """
        ## Revisão do projeto

        Separei as **três seções** que vão aparecer no relatório.

        ```swift
        \(longCode)
        ```

        > O relatório continua disponível nesta conversa.

        Confira os títulos antes de publicar.
        """, code: longCode + "\n"),
        .init("markdown.streaming-fence", "Cerca de código durante streaming", .markdown,
              "Em andamento\n\n```swift\nlet último = 42\n", code: "let último = 42\n"),
        .init("markdown.project-link", "Link interno e caminho recusado", .markdown,
              "[Visão](docs/Visao.md) · [Exterior](../fora.md)", link: "docs/Visao.md"),
        .init("message.response", "Resposta com formatação", .message, "## Relatório\n\nConfira a **decisão**."),
        .init("message.long", "Resposta extensa", .message, String(repeating: "Uma linha de texto sintético. ", count: 80)),
        .init("activity.running", "Atividade recolhida", .activity, "Preparando o relatório"),
        .init("activity.failed", "Ferramenta com falha", .activity, "Falha sintética na ferramenta"),
        .init("image.preview", "Prévia de imagem", .image, "Imagem sintética"),
        .init("image.unavailable", "Imagem indisponível", .image),
        .init("permission.pending", "Permissão de ferramenta", .permission, "Consultar documento"),
        .init("permission.duplicate", "Permissão já enviada", .permission, "Consultar documento"),
        .init("decision.review", "Decisão formal em revisão", .decision, "Revise os requisitos antes de avançar."),
        .init("suggestion.insert", "Sugestão editável", .suggestion, "Resuma as decisões"),
        .init("composer.multiline", "Compositor multilinha", .composer, "Primeira linha\nSegunda linha", interaction: .composer),
        .init("composer.empty", "Compositor vazio", .composer),
        .init("question.multiple", "Pergunta com opção e texto", .question, "Qual formato você prefere?", interaction: .question),
        .init("question.codex-fixture", "Pergunta nativa do Codex", .question, "Contrato de integração do Codex", interaction: .question),
        .init("question.write-unknown", "Resposta sem confirmação", .question),
        .init("artifact.preview", "Prévia estática", .artifact, "<script>synthetic()</script>"),
        .init("artifact.revoked", "Artefato indisponível", .artifact),
        .init("tool-app.inspect", "Painel de ferramenta isolado", .toolApp, "Resultado sintético disponível.", interaction: .toolApp),
        .init("tool-app.fallback", "Resultado em texto", .toolApp, "Resultado sintético disponível."),
        .init("transcript.composed", "Conversa com atividade", .transcript, "## Resumo\n\nTudo pronto."),
        .init("transcript.interrupted", "Conversa interrompida", .transcript, "Resposta parcial"),
    ]
}

enum PresentationCoreChecks {
    static func verify(_ scenario: PresentationScenario) throws {
        guard scenario.surface == .markdown else { return }
        let blocks = ChatMarkdown.blocks(in: scenario.source, projectLinks: true)
        guard !blocks.isEmpty else { throw PresentationScenario.Invalid(reason: "\(scenario.id): no Markdown blocks") }
        if let expected = scenario.expectedCode {
            let codes = blocks.compactMap { block -> String? in
                if case .code(let text, _) = block { return text }
                return nil
            }
            guard codes == [expected] else { throw PresentationScenario.Invalid(reason: "\(scenario.id): code differs") }
            if scenario.id == "markdown.code-long" && blocks.count != 5 {
                throw PresentationScenario.Invalid(reason: "\(scenario.id): expected five blocks, got \(blocks.count)")
            }
            if scenario.id == "markdown.streaming-fence" {
                let finished = ChatMarkdown.blocks(in: scenario.source + "```", projectLinks: true)
                let finalCode = finished.compactMap { if case .code(let code, _) = $0 { code } else { nil } }
                guard finalCode == codes else { throw PresentationScenario.Invalid(reason: "Streaming fence changed code") }
            }
        }
        if let expected = scenario.expectedLink {
            let links = blocks.flatMap { block -> [ProjectDocumentLink] in
                if case .prose(let content, _, _, _) = block {
                    return content.runs.compactMap { $0.link.flatMap(ProjectDocumentLink.init) }
                }
                return []
            }
            guard links.count == 1,
                  links.first?.candidates(under: "/synthetic", canonicalAbsolutePath: nil) == [expected] else {
                throw PresentationScenario.Invalid(reason: "\(scenario.id): project link policy differs")
            }
        }
    }
}
