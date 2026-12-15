import Combine
import Foundation

enum SetupAgent: String, CaseIterable, Decodable, Sendable {
    case claude, codex, antigravity, kiro

    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .kiro: "Kiro CLI"
        }
    }

    var vendor: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .antigravity: "Google"
        case .kiro: "AWS"
        }
    }

    var requiresAdapter: Bool { self == .claude || self == .codex }
    var transport: String { requiresAdapter ? "ACP via adaptador" : "ACP nativo" }

    var installGuide: URL {
        switch self {
        case .claude: URL(string: "https://code.claude.com/docs/en/setup")!
        case .codex: URL(string: "https://developers.openai.com/codex/cli/")!
        case .antigravity: URL(string: "https://antigravity.google/docs/overview/?tab=cli")!
        case .kiro: URL(string: "https://kiro.dev/docs/cli/installation/")!
        }
    }

    var acpGuide: URL {
        switch self {
        case .antigravity: URL(string: "https://antigravity.google/docs/ide/extensions/acp/")!
        case .kiro: URL(string: "https://kiro.dev/docs/cli/acp/")!
        default: installGuide
        }
    }
}

struct AgentAvailability: Decodable {
    enum State: String, Decodable {
        case ready, missingCLI, missingAdapter, updateCLI, unverified
    }

    let id: SetupAgent
    let cliPath: String?
    let cliVersion: String?
    let state: State
    let canInstallAdapter: Bool
    let transport: String?

    var command: String? {
        guard let cliPath else { return nil }
        let name = URL(fileURLWithPath: cliPath).lastPathComponent
        return cliVersion.map { "\(name) \($0)" } ?? name
    }
}

enum AgentSetupService {
    @MainActor
    static func discover(onResult: (AgentAvailability) -> Void) async throws {
        try Task.checkCancellation()
        let process = try AIDLCHelper.process(["agents", "discover", "--stream"])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        try await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
                try? output.fileHandleForReading.close()
            }
            let decoder = JSONDecoder()
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                let availability = try decoder.decode(AgentAvailability.self, from: Data(line.utf8))
                onResult(availability)
            }
            let succeeded = await Task.detached {
                process.waitUntilExit()
                return process.terminationStatus == 0
            }.value
            try Task.checkCancellation()
            guard succeeded else { throw AIDLCHelper.Failure.unsuccessfulExit }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    static func install(_ agent: SetupAgent) async throws {
        try await Task.detached(priority: .utility) {
            _ = try AIDLCHelper.run(["agents", "install", agent.rawValue])
        }.value
    }
}

@MainActor
final class AgentDiscovery: ObservableObject {
    enum Status { case idle, checking, finished, failed }

    @Published private(set) var availability: [SetupAgent: AgentAvailability] = [:]
    @Published private(set) var status = Status.idle

    struct InstallNotice {
        let message: String
        let failed: Bool
    }

    @Published private(set) var installing: SetupAgent?
    @Published private(set) var installNotice: InstallNotice?

    func install(_ agent: SetupAgent) async -> Bool {
        guard installing == nil, !isChecking else { return false }
        installing = agent
        installNotice = nil
        defer { installing = nil }
        do {
            try await AgentSetupService.install(agent)
            await start(force: true)?.value
            let ready = availability[agent]?.state == .ready
            installNotice = ready
                ? InstallNotice(message: "Adaptador ACP de \(agent.name) instalado e verificado.", failed: false)
                : InstallNotice(message: "Adaptador instalado. A verificação ACP precisa ser repetida.", failed: true)
            return ready
        } catch {
            installNotice = InstallNotice(message: "Não foi possível instalar o ACP de \(agent.name). Confira o Node.js e tente novamente.", failed: true)
            return false
        }
    }

    func clearInstallNotice() { installNotice = nil }

    private var check: Task<Void, Never>?

    var isChecking: Bool { status == .checking }

    var canShowPicker: Bool {
        status == .finished || status == .failed || availability.values.contains { $0.state == .ready }
    }

    @discardableResult
    func start(force: Bool = false) -> Task<Void, Never>? {
        if let check { return check }
        guard force || status == .idle else { return nil }
        availability.removeAll()
        installNotice = nil
        status = .checking
        let check = Task { [weak self] in
            do {
                try await AgentSetupService.discover { result in
                    self?.availability[result.id] = result
                }
                guard !Task.isCancelled else { return }
                self?.status = .finished
            } catch {
                guard !Task.isCancelled else { return }
                self?.status = .failed
            }
            self?.check = nil
        }
        self.check = check
        return check
    }

    func cancel() {
        guard let check else { return }
        check.cancel()
        self.check = nil
        status = .idle
        availability.removeAll()
    }
}
