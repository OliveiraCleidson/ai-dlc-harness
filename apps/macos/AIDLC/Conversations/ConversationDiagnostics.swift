import Foundation

struct AgentDiagnostic: Decodable {
    let phase: String?
    let cause: String?
    let rpcCode: Int?
    let deadlineMs: Int?
    let agentExit: Int?
    let agentSignal: Int?
    let stderrHints: [String]?
    let invalidAgentFrames: Int?

    var evidence: ConversationDiagnostic.Evidence {
        let phases = ["initialize", "session/new", "session/load", "session/resume", "session/prompt",
                      "session/set_config_option", "thread/start", "thread/resume", "turn/start", "turn/completed"]
        let causes = ["turn_timeout", "stop_unconfirmed", "resume_unavailable", "project_access_unavailable",
                      "rpc_error", "agent_disconnected", "agent_output_closed", "agent_frame_too_large",
                      "agent_read_failed", "agent_error", "rpc_timeout", "agent_start_failed", "agent_turn_failed"]
        let hints = ["present", "authentication", "rate_limit", "overloaded", "network"]
        return .init(phase: phases.first { $0 == phase }, cause: causes.first { $0 == cause },
                     rpcCode: rpcCode, deadlineMs: deadlineMs, agentExit: agentExit, agentSignal: agentSignal,
                     stderrHints: hints.filter { stderrHints?.contains($0) == true }, invalidAgentFrames: invalidAgentFrames)
    }
}

struct ConversationDiagnostic: Encodable {
    enum Kind: String, Encodable {
        case opening, resuming, ready, resumed, recoveryScheduled, recoveryUnavailable
        case promptSent, agentRequestWritten, accepted, firstActivity, activity, stopRequested, turnCompleted, turnCancelled, turnFailed
        case permissionRequested, permissionResponded, permissionResolved, questionRequested, questionResolved, toolStatus
        case agentFailure, helperEnded, connectionClosed, launchFailure, writeFailure, invalidFrame
    }

    struct Evidence: Encodable {
        var phase: String?
        var cause: String?
        var rpcCode: Int?
        var deadlineMs: Int?
        var agentExit: Int?
        var agentSignal: Int?
        var stderrHints: [String]?
        var invalidAgentFrames: Int?
        var helperExit: Int32?
        var helperSignal: Int32?
        var unterminatedFrame: Bool?
        var toolStatus: String?
        var tool: Int?
    }

    let kind: Kind
    let timestamp: Date
    let attempt: UUID
    let turn: UUID?
    let agent: String?
    let transport: String?
    let elapsedMs: Int?
    let idleMs: Int?
    let awaitingPermission: Bool?
    let awaitingQuestion: Bool?
    let awaitingQuestionReceipt: Bool?
    let runningTools: Int?
    let evidence: Evidence?

    var jsonLine: String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }
}
