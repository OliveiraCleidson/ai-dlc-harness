import Foundation

/// The columns of the Quadro, computed by the Go reader (Reference 4).
enum ProcessBoardColumn: String, Sendable, Equatable, CaseIterable {
    case yourTurn = "your-turn", queue, design, generating, codeReady = "code-ready"

    var title: String {
        switch self {
        case .yourTurn: "Sua vez"
        case .queue: "Na fila"
        case .design: "Em design"
        case .generating: "Gerando código"
        case .codeReady: "Código pronto"
        }
    }
}

struct ProcessBoardCard: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let unit: String
    let interrupted: Bool
    let approvalMissing: Bool

    var notes: [String] {
        (interrupted ? ["Interrompida"] : []) + (approvalMissing ? ["Sem registro de aprovação"] : [])
    }

    func accessibilityLabel(_ column: String) -> String {
        ([title, title == unit ? nil : "unidade \(unit)", column] + notes.map(Optional.some)).compactMap { $0 }.joined(separator: ", ")
    }
}

struct ProcessBoardLane: Sendable, Equatable, Identifiable {
    /// A column the app knows, or the raw value a newer helper sent.
    let id: String
    let title: String
    let cards: [ProcessBoardCard]
}

struct ProcessBoard: Sendable, Equatable {
    let lanes: [ProcessBoardLane]
    /// Cards are stories when a story map assigns them to units.
    let byStories: Bool
    /// Stories the map did not assign to any unit.
    let unassignedStories: Int

    var isEmpty: Bool { lanes.allSatisfy { $0.cards.isEmpty } }
}

struct ProcessMatrixCell: Sendable, Equatable, Identifiable {
    let id: String
    let stage: String
    let situation: String
    let symbol: String
    let approvalMissing: Bool

    var text: String { approvalMissing ? "\(situation), sem registro de aprovação" : situation }
}

struct ProcessMatrixRow: Sendable, Equatable, Identifiable {
    let id: String
    let unit: String
    let cells: [ProcessMatrixCell]
}

enum ProcessFollow {
    /// The stages each unit goes through, in the order of the v1 workflow.
    static let unitStages = ["functional-design", "nfr-requirements", "nfr-design", "infrastructure-design", "code-generation"]

    static let stageTitles = [
        "functional-design": "Design funcional", "nfr-requirements": "Requisitos não funcionais",
        "nfr-design": "Design não funcional", "infrastructure-design": "Design de infraestrutura",
        "code-generation": "Geração de código",
    ]

    static func board(_ overview: ProcessOverview) -> ProcessBoard {
        let names = Dictionary(overview.units.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let mapped = overview.stories.filter { $0.unit.map { names[$0] != nil } == true }
        let byStories = !mapped.isEmpty
        var cards: [String: [ProcessBoardCard]] = [:]
        var order = ProcessBoardColumn.allCases.map(\.rawValue)
        for unit in overview.units {
            if !order.contains(unit.column) { order.append(unit.column) }
            let interrupted = unit.interrupted == true
            let missing = unit.approvalMissing == true
            let unitCards = byStories
                ? mapped.filter { $0.unit == unit.id }.map {
                    ProcessBoardCard(id: $0.id, title: $0.title, unit: unit.name, interrupted: interrupted, approvalMissing: missing)
                }
                : [ProcessBoardCard(id: unit.id, title: unit.name, unit: unit.name, interrupted: interrupted, approvalMissing: missing)]
            cards[unit.column, default: []].append(contentsOf: unitCards)
        }
        let lanes = order.map { column in
            ProcessBoardLane(id: column, title: ProcessBoardColumn(rawValue: column)?.title ?? column, cards: cards[column] ?? [])
        }
        return ProcessBoard(lanes: lanes, byStories: byStories,
                            unassignedStories: byStories ? overview.stories.count - mapped.count : 0)
    }

    /// Each unit against the unit stages, with the situation as text.
    static func matrix(_ overview: ProcessOverview, stageTitles: [String: String] = [:]) -> [ProcessMatrixRow] {
        overview.units.map { unit in
            ProcessMatrixRow(id: unit.id, unit: unit.name, cells: unitStages.map { stage in
                let entry = unit.stages.first { $0.stage == stage }
                let (situation, symbol) = cell(entry?.status)
                return ProcessMatrixCell(id: "\(unit.id)|\(stage)", stage: stageTitles[stage] ?? self.stageTitles[stage] ?? stage,
                                         situation: situation, symbol: symbol, approvalMissing: entry?.approval == "missing")
            })
        }
    }

    /// The unit the workflow is on, if any.
    static func currentUnit(_ overview: ProcessOverview) -> ProcessOverview.Unit? {
        overview.units.first { unit in unit.stages.contains { $0.status == "current" } }
    }

    /// The heading of Acompanhar for the current unit.
    static func title(_ overview: ProcessOverview?) -> String {
        guard let overview, let unit = currentUnit(overview) else { return "Construction" }
        return switch unit.column {
        case ProcessBoardColumn.yourTurn.rawValue: "Sua vez em \(unit.name)"
        case ProcessBoardColumn.generating.rawValue: "Gerando o código de \(unit.name)"
        case ProcessBoardColumn.codeReady.rawValue: "Código de \(unit.name) pronto"
        default: "\(unit.name) em design"
        }
    }

    static func progress(_ plan: ProcessOverview.CodePlan) -> String {
        plan.total == 1 ? "\(plan.done) de 1 passo concluído" : "\(plan.done) de \(plan.total) passos concluídos"
    }

    private static func cell(_ status: String?) -> (String, String) {
        switch status {
        case "done": ("Pronta", "checkmark.circle.fill")
        case "current": ("Em andamento", "ellipsis.circle")
        case "planned": ("A seguir", "circle")
        case "skipped": ("Pulada", "arrow.uturn.forward.circle")
        case "undecided": ("A decidir", "questionmark.circle")
        default: ("Sem registro", "circle.dashed")
        }
    }
}

/// The views of Acompanhar. Quadro comes first.
enum ProcessFollowLens: String, Sendable, Equatable, CaseIterable {
    case board, matrix, dependencies, codePlan = "code-plan"

    var title: String {
        switch self {
        case .board: "Quadro"
        case .matrix: "Matriz"
        case .dependencies: "Dependências"
        case .codePlan: "Plano de código"
        }
    }
}

struct ProcessFollowLensOption: Sendable, Equatable, Identifiable {
    let lens: ProcessFollowLens
    let reason: String?
    var id: ProcessFollowLens { lens }
    var available: Bool { reason == nil }
}

extension ProcessFollow {
    /// Every lens with the reason it cannot be shown. While the first reading
    /// runs, every lens stays selectable and shows the wait.
    static func lenses(_ overview: ProcessOverview?, loading: Bool, error: String?) -> [ProcessFollowLensOption] {
        ProcessFollowLens.allCases.map { lens in
            guard let overview else {
                return ProcessFollowLensOption(lens: lens, reason: loading ? nil :
                    "A leitura do projeto falhou: \(error ?? "sem resposta do aplicativo auxiliar").")
            }
            let noUnits = overview.units.isEmpty
                ? overview.issues.first { $0.source == ProcessDependencies.unitsPath }?.message
                    ?? "Nenhuma unidade reconhecida em unit-of-work.md."
                : nil
            let reason: String? = switch lens {
            case .board, .matrix: noUnits
            case .dependencies:
                if case .failure(let unavailable) = ProcessDependencies.graph(overview) { unavailable.reason } else { nil }
            case .codePlan: overview.codePlan == nil ? "A unidade atual ainda não tem um plano de código com passos." : nil
            }
            return ProcessFollowLensOption(lens: lens, reason: reason)
        }
    }

    /// The person's choice while it stays available, otherwise the first
    /// available lens, and Quadro when none is.
    static func current(_ options: [ProcessFollowLensOption], chosen: ProcessFollowLens?) -> ProcessFollowLens {
        if let chosen, options.contains(where: { $0.lens == chosen && $0.available }) { return chosen }
        return options.first(where: \.available)?.lens ?? .board
    }
}
