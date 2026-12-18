import Foundation

/// A way to look at the documents of a stop. Documento is always available;
/// the other lenses apply only to some stops and need readable data.
enum ProcessReviewLens: String, Sendable, Equatable, CaseIterable {
    case route, dependencies, diagrams, prototype, codePlan = "code-plan", document

    var title: String {
        switch self {
        case .route: "Rota"
        case .dependencies: "Dependências"
        case .diagrams: "Diagramas"
        case .prototype: "Protótipo"
        case .codePlan: "Plano de código"
        case .document: "Documento"
        }
    }
}

struct ProcessReviewLensOption: Sendable, Equatable, Identifiable {
    let lens: ProcessReviewLens
    /// Why the lens cannot be shown. The stop then opens on Documento.
    let reason: String?
    /// Documents of this lens not yet presented at the current revision.
    let pending: Int
    var id: ProcessReviewLens { lens }
    var available: Bool { reason == nil }
}

/// What the lenses need from the stop and from `project overview`.
struct ProcessReviewLensInput: Sendable, Equatable {
    var kind: String
    var document: String?
    var documents: [ProcessReviewDocument]
    var overview: ProcessOverview?
    var overviewError: String?
    var overviewLoading = false
}

struct ProcessRouteRow: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let decision: String
    let reason: String?
    let skipped: Bool

    var accessibilityLabel: String { [title, decision, reason].compactMap { $0 }.joined(separator: ", ") }
}

enum ProcessReviewLenses {
    static let executionPlanPath = "aidlc-docs/inception/plans/execution-plan.md"
    static let routeKind = "plan"
    static let unitsKind = "units"
    static let codePlanKind = "construction-plan"

    /// The lenses that apply to the stop, in the order the best one is chosen.
    /// Documento comes last and is always present.
    static func options(_ input: ProcessReviewLensInput) -> [ProcessReviewLensOption] {
        var options: [ProcessReviewLensOption] = []
        if input.kind == routeKind {
            options.append(option(.route, input, reason: routeReason(input)))
        }
        if input.kind == unitsKind {
            options.append(option(.dependencies, input, reason: dependenciesReason(input)))
        }
        for lens in [ProcessReviewLens.diagrams, .prototype] where !documents(lens, in: input.documents).isEmpty {
            options.append(option(lens, input, reason: nil))
        }
        if input.kind == codePlanKind {
            options.append(option(.codePlan, input, reason: codePlanReason(input)))
        }
        options.append(option(.document, input, reason: nil))
        return options
    }

    /// The lens on screen: the person's choice while it stays available,
    /// otherwise the first available lens.
    static func current(_ options: [ProcessReviewLensOption], chosen: ProcessReviewLens?) -> ProcessReviewLens {
        if let chosen, options.contains(where: { $0.lens == chosen && $0.available }) { return chosen }
        return options.first(where: \.available)?.lens ?? .document
    }

    /// Lenses that apply to the stop but cannot be shown, with the reason.
    static func unavailable(_ options: [ProcessReviewLensOption]) -> [ProcessReviewLensOption] {
        options.filter { !$0.available }
    }

    /// The documents a lens lists. Documento lists the text documents, or every
    /// document when the stop has only diagrams and prototypes.
    static func documents(_ lens: ProcessReviewLens, in documents: [ProcessReviewDocument]) -> [ProcessReviewDocument] {
        switch lens {
        case .diagrams: documents.filter { isDiagram($0.path) }
        case .prototype: documents.filter { isPrototype($0.path) }
        case .route, .dependencies, .codePlan: []
        case .document:
            documents.filter { !isDiagram($0.path) && !isPrototype($0.path) }.nonEmpty ?? documents
        }
    }

    static func isDiagram(_ path: String) -> Bool {
        ["excalidraw", "mmd", "mermaid"].contains((path as NSString).pathExtension.lowercased())
    }

    static func isPrototype(_ path: String) -> Bool {
        ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }

    /// The route of the execution plan, titled by the stage catalog.
    static func route(_ overview: ProcessOverview, stageTitles: [String: String]) -> [ProcessRouteRow] {
        overview.route.map { step in
            let decision = switch step.decision {
            case "execute": "Executar"
            case "skip": "Pular"
            default: "Sem decisão"
            }
            return ProcessRouteRow(id: step.stage, title: stageTitles[step.stage] ?? step.stage, decision: decision,
                                   reason: step.reason.flatMap { $0.isEmpty ? nil : $0 }, skipped: step.decision == "skip")
        }
    }

    /// The code plan of the stop, when the overview read the same document.
    static func codePlan(_ input: ProcessReviewLensInput) -> ProcessOverview.CodePlan? {
        guard let plan = input.overview?.codePlan, plan.total > 0 else { return nil }
        if let document = input.document, document != plan.document { return nil }
        return plan
    }

    private static func option(_ lens: ProcessReviewLens, _ input: ProcessReviewLensInput, reason: String?) -> ProcessReviewLensOption {
        ProcessReviewLensOption(lens: lens, reason: reason,
                                pending: documents(lens, in: input.documents).filter { !$0.presented }.count)
    }

    /// While the first reading runs, the lens stays selectable and shows the
    /// wait, so the center does not jump from Documento to the lens.
    private static func routeReason(_ input: ProcessReviewLensInput) -> String? {
        guard let overview = input.overview else { return input.overviewLoading ? nil : failure(input) }
        if let issue = overview.issues.first(where: { $0.source == executionPlanPath }) { return issue.message }
        return overview.route.isEmpty ? "O plano de execução não lista etapas com EXECUTE ou SKIP." : nil
    }

    private static func dependenciesReason(_ input: ProcessReviewLensInput) -> String? {
        guard let overview = input.overview else { return input.overviewLoading ? nil : failure(input) }
        if case .failure(let unavailable) = ProcessDependencies.graph(overview) { return unavailable.reason }
        return nil
    }

    private static func codePlanReason(_ input: ProcessReviewLensInput) -> String? {
        guard let overview = input.overview else { return input.overviewLoading ? nil : failure(input) }
        if let document = input.document, let issue = overview.issues.first(where: { $0.source == document }) {
            return issue.message
        }
        return codePlan(input) == nil ? "O andamento do plano não pôde ser lido. Confira se a unidade está em unit-of-work.md " +
            "e se o plano usa caixas \"- [ ]\" agrupadas por título." : nil
    }

    private static func failure(_ input: ProcessReviewLensInput) -> String {
        "A leitura do projeto falhou: \(input.overviewError ?? "sem resposta do aplicativo auxiliar")."
    }
}

private extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}
