import Foundation

/// One unit placed in the dependency graph.
struct ProcessDependencyNode: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    /// Position in `unit-of-work.md`, starting at 1.
    let number: Int
    let layer: Int
    let dependsOn: [String]
    let unlocks: [String]
    let stories: [String]

    var title: String { "\(number). \(name)" }

    var storyCount: String {
        switch stories.count {
        case 0: "Sem histórias"
        case 1: "1 história"
        default: "\(stories.count) histórias"
        }
    }
}

/// Units in layers: a unit sits one layer after the last unit it depends on.
/// Within a layer, units keep the order of `unit-of-work.md`.
struct ProcessDependencyGraph: Sendable, Equatable {
    /// Every unit, in the order of `unit-of-work.md`.
    let nodes: [ProcessDependencyNode]
    private let index: [String: Int]

    init(nodes: [ProcessDependencyNode]) {
        self.nodes = nodes
        index = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var layers: [[ProcessDependencyNode]] {
        let depth = (nodes.map(\.layer).max() ?? -1) + 1
        return (0..<depth).map { layer in nodes.filter { $0.layer == layer } }
    }

    var edges: [(from: String, to: String)] { nodes.flatMap { node in node.dependsOn.map { (from: $0, to: node.id) } } }
    var hasEdges: Bool { nodes.contains { !$0.dependsOn.isEmpty } }

    func node(_ id: String) -> ProcessDependencyNode? { index[id].map { nodes[$0] } }

    /// The selected unit, every unit it waits for, and every unit it unlocks.
    func path(_ id: String) -> Set<String> {
        guard node(id) != nil else { return [] }
        var path: Set<String> = [id]
        let steps: [KeyPath<ProcessDependencyNode, [String]>] = [\.dependsOn, \.unlocks]
        for step in steps {
            var queue = [id]
            while let next = queue.popLast() {
                for neighbor in node(next)?[keyPath: step] ?? [] where path.insert(neighbor).inserted {
                    queue.append(neighbor)
                }
            }
        }
        return path
    }

    /// The names of the given units, in the order of `unit-of-work.md`.
    func names(_ ids: [String]) -> String {
        let names = ids.compactMap { node($0) }.sorted { $0.number < $1.number }.map(\.name)
        return names.isEmpty ? "nenhuma" : names.joined(separator: ", ")
    }

    /// The text equivalent of a node, for the list and for VoiceOver.
    func accessibilityLabel(_ node: ProcessDependencyNode) -> String {
        "\(node.title), camada \(node.layer + 1), depende de: \(names(node.dependsOn)), libera: \(names(node.unlocks)), \(node.storyCount)"
    }
}

enum ProcessDependencies {
    static let unitsPath = "aidlc-docs/inception/application-design/unit-of-work.md"
    static let dependenciesPath = "aidlc-docs/inception/application-design/unit-of-work-dependency.md"

    /// The graph, or why it cannot be drawn. A cycle, an unknown unit, or an
    /// unreadable document never produces an invented order.
    static func graph(_ overview: ProcessOverview) -> Result<ProcessDependencyGraph, Unavailable> {
        if let issue = overview.issues.first(where: { $0.source == unitsPath || $0.source == dependenciesPath }) {
            return .failure(Unavailable(issue.message))
        }
        if overview.truncated.contains("units") {
            return .failure(Unavailable("O documento de unidades passa do limite que o app lê."))
        }
        let units = overview.units
        if units.isEmpty { return .failure(Unavailable("Nenhuma unidade reconhecida em unit-of-work.md.")) }
        let known = Set(units.map(\.id))
        if let unknown = units.flatMap(\.dependsOn).first(where: { !known.contains($0) }) {
            return .failure(Unavailable("A dependência \(unknown) não aparece em unit-of-work.md."))
        }
        var layer: [String: Int] = [:]
        var remaining = units
        while !remaining.isEmpty {
            let ready = remaining.filter { $0.dependsOn.allSatisfy { layer[$0] != nil } }
            if ready.isEmpty { return .failure(Unavailable("As dependências formam um ciclo.")) }
            for unit in ready { layer[unit.id] = (unit.dependsOn.compactMap { layer[$0] }.max() ?? -1) + 1 }
            remaining.removeAll { unit in ready.contains { $0.id == unit.id } }
        }
        let nodes = units.enumerated().map { index, unit in
            ProcessDependencyNode(id: unit.id, name: unit.name, number: index + 1, layer: layer[unit.id] ?? 0,
                                  dependsOn: unit.dependsOn,
                                  unlocks: units.filter { $0.dependsOn.contains(unit.id) }.map(\.id),
                                  stories: overview.stories.filter { $0.unit == unit.id }.map(\.title))
        }
        return .success(ProcessDependencyGraph(nodes: nodes))
    }

    struct Unavailable: Error, Sendable, Equatable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }
}
