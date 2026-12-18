import Foundation

/// What a stage of AI-DLC v1 is about: what happens, what is ready at the
/// end, and what the person decides. Presentation copy, keyed by stage id.
struct ProcessStageGuide: Sendable, Equatable {
    let happens: String
    let produces: String
    let decides: String
}

enum ProcessMap {
    private static let guides: [String: ProcessStageGuide] = [
        "workspace-detection": .init(happens: "O agente examina a pasta e identifica se o projeto é novo ou existente.",
                                     produces: "O registro do workspace no andamento.",
                                     decides: "Nada. A etapa segue sozinha."),
        "reverse-engineering": .init(happens: "O agente lê o código existente e descreve a arquitetura e os componentes.",
                                     produces: "Os documentos de engenharia reversa.",
                                     decides: "Aprovar a descrição do sistema existente."),
        "requirements-analysis": .init(happens: "O agente pergunta sobre o problema e consolida os requisitos.",
                                       produces: "O documento de requisitos.",
                                       decides: "Responder às perguntas e aprovar os requisitos."),
        "user-stories": .init(happens: "O agente escreve personas e histórias a partir dos requisitos.",
                              produces: "As histórias de usuário e as personas.",
                              decides: "Aprovar as histórias."),
        "workflow-planning": .init(happens: "O agente escolhe as etapas que o projeto precisa e explica as que pula.",
                                   produces: "O plano de execução.",
                                   decides: "Aprovar o plano de execução."),
        "application-design": .init(happens: "O agente desenha os componentes, os serviços e as interações entre eles.",
                                    produces: "O design da aplicação, com diagramas e protótipo quando houver.",
                                    decides: "Aprovar o design."),
        "units-generation": .init(happens: "O agente divide o trabalho em unidades e define a ordem entre elas.",
                                  produces: "As unidades, as dependências e o mapa de histórias.",
                                  decides: "Aprovar as unidades."),
        "functional-design": .init(happens: "Para a unidade atual, o agente detalha regras de negócio e modelos.",
                                   produces: "O design funcional da unidade.",
                                   decides: "Responder às perguntas e aprovar o design funcional."),
        "nfr-requirements": .init(happens: "O agente levanta desempenho, segurança e outros requisitos não funcionais da unidade.",
                                  produces: "Os requisitos não funcionais da unidade.",
                                  decides: "Responder às perguntas e aprovar os requisitos."),
        "nfr-design": .init(happens: "O agente decide como a unidade atende aos requisitos não funcionais.",
                            produces: "O design não funcional da unidade.",
                            decides: "Aprovar o design não funcional."),
        "infrastructure-design": .init(happens: "O agente associa a unidade aos serviços de infraestrutura.",
                                       produces: "O design de infraestrutura da unidade.",
                                       decides: "Aprovar o design de infraestrutura."),
        "code-generation": .init(happens: "O agente planeja em passos, espera você e só então gera o código.",
                                 produces: "O código e os testes no projeto.",
                                 decides: "Aprovar o plano e depois o código."),
        "build-and-test": .init(happens: "O agente reúne as instruções de build e de testes de todas as unidades.",
                                produces: "As instruções e os resultados de build e testes.",
                                decides: "Aprovar o resultado."),
    ]

    /// The guide of a known stage. A stage this app does not know has none.
    static func guide(_ stage: String) -> ProcessStageGuide? { guides[stage] }

    /// The stage the map opens on: the current one, else the next planned,
    /// else the last one ready.
    static func focus(_ phases: [ProcessRailPhase]) -> String? {
        let items = phases.flatMap(\.items)
        return (items.first { [.yourTurn, .agent, .stopped].contains($0.situation) }
            ?? items.first { $0.situation == .next }
            ?? items.last { $0.situation == .done })?.id
    }

    /// Where the project is, in one sentence.
    static func location(_ phases: [ProcessRailPhase]) -> String {
        let items = phases.flatMap(\.items)
        if let current = items.first(where: { [.yourTurn, .agent, .stopped].contains($0.situation) }) {
            switch current.situation {
            case .yourTurn: return "Sua vez em \(current.title)."
            case .agent: return "O agente trabalha em \(current.title)."
            default: return "Parado em \(current.title)."
            }
        }
        if let done = items.last(where: { $0.situation == .done }) { return "Última etapa pronta: \(done.title)." }
        return "O andamento ainda não registra etapas."
    }
}
