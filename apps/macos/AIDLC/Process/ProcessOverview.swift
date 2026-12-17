import Foundation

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
