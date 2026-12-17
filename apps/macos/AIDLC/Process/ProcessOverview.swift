import Foundation

/// One stage of the journey as `project status` reports it. Status and
/// approval stay strings so a newer helper can add values.
struct ProcessStage: Decodable, Sendable, Equatable, Identifiable {
    let id: String
    let phase: String
    let title: String
    let scope: String
    let status: String
    let decision: String?
    let reason: String?
    let approval: String
    let source: String?
}

/// How the rail shows a stage. The text always accompanies the symbol, so the
/// situation never depends on color alone.
enum ProcessRailSituation: String, Sendable, Equatable {
    case done, yourTurn, agent, stopped, skipped, next, undecided, unrecorded

    var title: String {
        switch self {
        case .done: "Pronta"
        case .yourTurn: "Sua vez"
        case .agent: "Agente"
        case .stopped: "Parada"
        case .skipped: "Pulada"
        case .next: "A seguir"
        case .undecided: "A decidir"
        case .unrecorded: "Sem registro"
        }
    }

    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .yourTurn: "person.crop.circle.badge.exclamationmark"
        case .agent: "ellipsis.circle"
        case .stopped: "pause.circle"
        case .skipped: "arrow.uturn.forward.circle"
        case .next: "circle"
        case .undecided: "questionmark.circle"
        case .unrecorded: "circle.dashed"
        }
    }
}

struct ProcessRailItem: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let situation: ProcessRailSituation
    let reason: String?
    /// A finished stage that required approval and has no record of it.
    let approvalMissing: Bool
    let source: String?

    var accessibilityLabel: String {
        var parts = [title, situation.title]
        if approvalMissing { parts.append("sem registro de aprovação") }
        if let reason { parts.append(reason) }
        return parts.joined(separator: ", ")
    }
}

struct ProcessRailPhase: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let items: [ProcessRailItem]
    var doneCount: Int { items.filter { $0.situation == .done }.count }
    var isCurrent: Bool { items.contains { [.yourTurn, .agent, .stopped].contains($0.situation) } }
}

enum ProcessRail {
    /// Groups the stages by phase and combines the current stage with the stop
    /// and the session: the person's turn, the agent working, or stopped.
    static func phases(_ stages: [ProcessStage], stopOpen: Bool, turnRunning: Bool) -> [ProcessRailPhase] {
        var order: [String] = []
        var grouped: [String: [ProcessRailItem]] = [:]
        for stage in stages {
            if grouped[stage.phase] == nil { order.append(stage.phase) }
            let situation: ProcessRailSituation = switch stage.status {
            case "current": stopOpen ? .yourTurn : (turnRunning ? .agent : .stopped)
            case "done": .done
            case "skipped": .skipped
            case "planned": .next
            case "undecided": .undecided
            default: .unrecorded
            }
            grouped[stage.phase, default: []].append(ProcessRailItem(
                id: stage.id, title: stage.title, situation: situation,
                reason: stage.status == "skipped" ? stage.reason : nil,
                approvalMissing: stage.approval == "missing", source: stage.source))
        }
        return order.map { ProcessRailPhase(id: $0, title: phaseTitle($0), items: grouped[$0] ?? []) }
    }

    static func phaseTitle(_ phase: String) -> String {
        switch phase {
        case "inception": "Inception"
        case "construction": "Construction"
        case "operations": "Operations"
        default: phase.capitalized
        }
    }
}

/// The read-only projection returned by `project overview`. Values that a
/// newer helper may extend, such as columns, statuses, and kinds, stay strings.
struct ProcessOverview: Decodable, Sendable, Equatable {
    struct Work: Decodable, Sendable, Equatable {
        let title: String
        let source: String
    }

    struct RouteStep: Decodable, Sendable, Equatable {
        let stage: String
        let decision: String?
        let reason: String?
    }

    struct UnitStage: Decodable, Sendable, Equatable {
        let stage: String
        let status: String
        let approval: String
        let source: String?
    }

    struct Unit: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let name: String
        let dependsOn: [String]
        let column: String
        let interrupted: Bool?
        let approvalMissing: Bool?
        let stages: [UnitStage]
    }

    struct Story: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let unit: String?
        let done: Bool
    }

    struct CodePlan: Decodable, Sendable, Equatable {
        struct Section: Decodable, Sendable, Equatable {
            let title: String
            let done: Int
            let total: Int
        }

        let unit: String
        let document: String
        let done: Int
        let total: Int
        let sections: [Section]
    }

    struct Event: Decodable, Sendable, Equatable {
        let at: String?
        let actor: String
        let kind: String
        let stage: String?
        let unit: String?
        let title: String
        let source: String
    }

    struct Issue: Decodable, Sendable, Equatable {
        let source: String
        let code: String
        let message: String
    }

    let version: Int
    let stateRevision: String
    let work: Work?
    let route: [RouteStep]
    let units: [Unit]
    let stories: [Story]
    let codePlan: CodePlan?
    let timeline: [Event]
    let issues: [Issue]
    let truncated: [String]
}
