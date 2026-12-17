import Combine
import Foundation

/// Loads `project overview` for the visible project. Responses from another
/// project or an older request are dropped. During a Construction turn with
/// the window visible it reads again on an interval, and marks the data as
/// provisional until the turn ends.
@MainActor
final class ProcessOverviewModel: ObservableObject {
    struct Snapshot: Equatable, Sendable {
        let overview: ProcessOverview
        /// Read while the agent was still working: not yet confirmed.
        let provisional: Bool
    }

    struct Conditions: Equatable, Sendable {
        var turnRunning = false
        var construction = false
        var visible = false
    }

    typealias Loader = @Sendable (String) async throws -> ProcessOverview
    typealias Sleeper = @Sendable (Duration) async throws -> Void

    static let interval: Duration = .seconds(5)

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private(set) var project: UUID?

    private var workspace: String?
    private var attempt = 0
    private var conditions = Conditions()
    private var request: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private let loader: Loader
    private let sleeper: Sleeper

    init(loader: @escaping Loader, sleeper: @escaping Sleeper = { try await Task.sleep(for: $0) }) {
        self.loader = loader
        self.sleeper = sleeper
    }

    /// Switches to a project. The previous project's data is cleared at once.
    func show(project: UUID, workspace: String) {
        guard project != self.project || workspace != self.workspace else { return }
        self.project = project
        self.workspace = workspace
        snapshot = nil
        error = nil
        stopPolling()
        reload()
        schedule()
    }

    /// Reads the overview now. A newer request supersedes the one in flight.
    func reload() {
        guard let project, let workspace else { return }
        attempt += 1
        let current = attempt
        let provisional = conditions.turnRunning
        loading = true
        request?.cancel()
        let loader = loader
        request = Task { [weak self] in
            let result: Result<ProcessOverview, any Error>
            do {
                result = .success(try await loader(workspace))
            } catch {
                result = .failure(error)
            }
            self?.finish(result, attempt: current, project: project, provisional: provisional)
        }
    }

    /// Follows the turn and the window. A turn that ends while visible, or a
    /// window that shows provisional or missing data again, reads once more.
    func update(_ next: Conditions) {
        let previous = conditions
        conditions = next
        let turnEnded = previous.turnRunning && !next.turnRunning
        let shown = !previous.visible && next.visible
        if next.visible && (turnEnded || shown && snapshot?.provisional != false) {
            reload()
        }
        schedule()
    }

    private func finish(_ result: Result<ProcessOverview, any Error>, attempt current: Int, project: UUID, provisional: Bool) {
        guard current == attempt, project == self.project else { return }
        loading = false
        switch result {
        case let .success(overview):
            snapshot = Snapshot(overview: overview, provisional: provisional)
            error = nil
        case let .failure(failure):
            if failure is CancellationError { return }
            // Keep the last good data on screen and explain the failed read.
            error = (failure as? LocalizedError)?.errorDescription ?? "Não foi possível ler o andamento do projeto."
        }
    }

    private func schedule() {
        guard conditions.turnRunning && conditions.construction && conditions.visible && project != nil else {
            stopPolling()
            return
        }
        guard polling == nil else { return }
        let sleeper = sleeper
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await sleeper(Self.interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.reload()
            }
        }
    }

    private func stopPolling() {
        polling?.cancel()
        polling = nil
    }
}
