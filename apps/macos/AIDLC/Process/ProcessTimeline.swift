import Foundation

/// One event of the project history as the timeline shows it.
struct ProcessTimelineEntry: Sendable, Equatable, Identifiable {
    enum Origin: Sendable, Equatable {
        /// A decision the Harness recorded.
        case receipt
        /// A block of `aidlc-docs/audit.md`.
        case audit
        case other(String)

        var title: String {
            switch self {
            case .receipt: "Recibo do Harness"
            case .audit: "Auditoria do AI-DLC"
            case let .other(source): source
            }
        }
    }

    let id: Int
    let kind: String
    let actor: String
    let mine: Bool
    let title: String
    let stage: String?
    let unit: String?
    let time: String?
    let origin: Origin

    var accessibilityLabel: String {
        [actor, title, stage.map { "etapa \($0)" }, unit.map { "unidade \($0)" }, time, "origem: \(origin.title)"]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct ProcessTimelineGroup: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let entries: [ProcessTimelineEntry]
}

enum ProcessTimeline {
    static let auditPath = "aidlc-docs/audit.md"

    /// Events by day, newest first as the helper sorted them, with undated
    /// events in their own group at the end. Only the person's decisions
    /// remain when `onlyMine` is set.
    static func groups(_ events: [ProcessOverview.Event], stageTitles: [String: String], onlyMine: Bool,
                       timeZone: TimeZone, locale: Locale) -> [ProcessTimelineGroup] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parser = ISO8601DateFormatter()
        let day = DateFormatter()
        day.calendar = calendar
        day.locale = locale
        day.timeZone = timeZone
        day.dateStyle = .long
        day.timeStyle = .none
        let hour = DateFormatter()
        hour.calendar = calendar
        hour.locale = locale
        hour.timeZone = timeZone
        hour.dateFormat = "HH:mm"

        var order: [String] = []
        var titles: [String: String] = [:]
        var grouped: [String: [ProcessTimelineEntry]] = [:]
        for (index, event) in events.enumerated() where !onlyMine || event.actor == "person" {
            let date = event.at.flatMap(parser.date(from:))
            let key: String
            if let date {
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                key = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                titles[key] = day.string(from: date)
            } else {
                key = "undated"
                titles[key] = "Sem data"
            }
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(ProcessTimelineEntry(
                id: index, kind: event.kind, actor: actor(event.actor), mine: event.actor == "person", title: event.title,
                stage: event.stage.map { stageTitles[$0] ?? $0 }, unit: event.unit, time: date.map(hour.string(from:)),
                origin: origin(event.source)))
        }
        order.removeAll { $0 == "undated" }
        if grouped["undated"] != nil { order.append("undated") }
        return order.map { ProcessTimelineGroup(id: $0, title: titles[$0] ?? $0, entries: grouped[$0] ?? []) }
    }

    /// Finished stages that required approval and have no record of it. The
    /// app never creates or infers the approval.
    static func missingApprovals(_ phases: [ProcessRailPhase]) -> [String] {
        phases.flatMap(\.items).filter(\.approvalMissing).map(\.title)
    }

    static func truncationNotice(_ truncated: [String]) -> String? {
        truncated.contains("timeline") ? "Mostrando os 500 eventos mais recentes. Os anteriores continuam na auditoria." : nil
    }

    private static func actor(_ value: String) -> String {
        switch value {
        case "person": "Você"
        case "harness": "Harness"
        default: "Agente"
        }
    }

    private static func origin(_ source: String) -> ProcessTimelineEntry.Origin {
        switch source {
        case "receipt": .receipt
        case "audit": .audit
        default: .other(source)
        }
    }
}

/// What the timeline view receives from the overview read.
struct ProcessTimelineState: Sendable, Equatable {
    var events: [ProcessOverview.Event]?
    var truncated: [String] = []
    var error: String?
    var loading = false
}
