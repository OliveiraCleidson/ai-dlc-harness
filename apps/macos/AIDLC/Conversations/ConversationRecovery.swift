import Foundation

struct ConversationRecovery: Equatable {
    struct Access {
        let isProject: Bool
        let sessionID: String?
        let profileRevision: String?
        let showingHistory: Bool
        let connectionAllowed: Bool

        var canResume: Bool { sessionID != nil && (!isProject || profileRevision != nil) }
    }

    enum Action {
        case ready(at: Date)
        case resetBudget
        case disconnected(attempt: UUID, at: Date, wasOpening: Bool, access: Access)
        case delayElapsed(UUID)
        case cancel
        case sessionRejected
        case reset
    }

    enum Effect: Equatable {
        case wait(attempt: UUID, delay: Duration)
        case resume
    }

    let delays: [Duration]
    let stableInterval: TimeInterval
    private(set) var pendingAttempt: UUID?
    private(set) var sessionRejected = false
    private var attempts = 0
    private var readyAt: Date?

    init(delays: [Duration], stableInterval: TimeInterval) {
        self.delays = delays
        self.stableInterval = stableInterval
    }

    var hasRetried: Bool { attempts > 0 }

    func canReconnect(_ access: Access) -> Bool {
        access.connectionAllowed && !sessionRejected &&
            (access.canResume || (!access.showingHistory && access.sessionID == nil))
    }

    mutating func reduce(_ action: Action) -> Effect? {
        switch action {
        case .ready(let now):
            readyAt = now
        case .resetBudget:
            attempts = 0
        case .disconnected(let attempt, let now, let wasOpening, let access):
            if !wasOpening, let readyAt, now.timeIntervalSince(readyAt) >= stableInterval {
                attempts = 0
            }
            readyAt = nil
            guard access.canResume, canReconnect(access), attempts < delays.count else { return nil }
            let delay = delays[attempts]
            attempts += 1
            pendingAttempt = attempt
            return .wait(attempt: attempt, delay: delay)
        case .delayElapsed(let attempt):
            guard pendingAttempt == attempt else { return nil }
            pendingAttempt = nil
            return .resume
        case .cancel:
            pendingAttempt = nil
        case .sessionRejected:
            pendingAttempt = nil
            sessionRejected = true
        case .reset:
            self = Self(delays: delays, stableInterval: stableInterval)
        }
        return nil
    }
}
