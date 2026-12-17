import Foundation

struct ProjectConversation: Hashable, Sendable {
    let project: ChatHistoryStore.Project
    let profile: ProjectProfile
    let agent: SetupAgent
    var managed = false
    var construction = false
    var observer = false
    var assistant = false
    var journey = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.project.id == rhs.project.id && lhs.project.path == rhs.project.path &&
        lhs.profile == rhs.profile && lhs.agent == rhs.agent && lhs.managed == rhs.managed &&
        lhs.construction == rhs.construction && lhs.observer == rhs.observer && lhs.assistant == rhs.assistant && lhs.journey == rhs.journey
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(project.id)
        hasher.combine(project.path)
        hasher.combine(profile)
        hasher.combine(agent)
        hasher.combine(managed)
        hasher.combine(construction)
        hasher.combine(observer)
        hasher.combine(assistant)
        hasher.combine(journey)
    }
}

enum ConversationTarget: Hashable, Sendable {
    case free(SetupAgent)
    case project(ProjectConversation)

    var agent: SetupAgent {
        switch self {
        case .free(let agent): agent
        case .project(let project): project.agent
        }
    }

    var project: ProjectConversation? {
        if case .project(let project) = self { return project }
        return nil
    }

    var historyKey: String {
        guard let project else { return agent.rawValue }
        if project.journey { return "project:\(project.project.id.uuidString):journey" }
        if project.assistant {
            return "assistant:\(project.project.id.uuidString):\(agent.rawValue):\(project.profile.rawValue)"
        }
        let scope = project.construction ? ":construction" : ""
        return "project:\(project.project.id.uuidString):\(agent.rawValue):\(project.profile.rawValue)\(scope)"
    }

    var arguments: [String] {
        guard let project else { return ["agents", "chat", agent.rawValue] }
        let route = project.observer ? "consult" : project.managed ? "coordinate" : "workflow"
        return ["project", route, project.project.path, project.profile.rawValue, project.agent.rawValue]
    }
}

extension ChatHistoryStore.ProjectEntry {
    var isJourney: Bool { parts[0] == "project" && parts[2] == "journey" }
    var savedAgent: SetupAgent? { SetupAgent(rawValue: String(parts[2])) }
    var isAssistant: Bool { parts[0] == "assistant" }
    var savedProfile: ProjectProfile? { ProjectProfile(rawValue: String(parts[3])) }
    var wasConstruction: Bool { parts[4] == "construction" }

    private var parts: [Substring] {
        let parts = historyKey.split(separator: ":", omittingEmptySubsequences: false)
        return parts + Array(repeating: "", count: max(0, 5 - parts.count))
    }

    func target(in project: ChatHistoryStore.Project, displayingWith profile: ProjectProfile, legacy: Bool) -> ConversationTarget? {
        guard (parts[0] == "project" || isAssistant), UUID(uuidString: String(parts[1])) == project.id,
              let savedAgent else { return nil }
        return .project(ProjectConversation(project: project, profile: savedProfile ?? profile, agent: savedAgent,
                                            managed: !legacy && !isAssistant, construction: wasConstruction,
                                            observer: !legacy && isAssistant, assistant: isAssistant))
    }
}

enum ConversationTransport: String, Decodable, Sendable {
    case acp
    case codexAppServer = "codex-app-server"
}

struct ConversationConnection: Equatable, Sendable {
    let target: ConversationTarget
    let attempt: UUID

    enum Phase: Equatable, Sendable {
        case opening
        case ready(ConversationTransport)
        case busy(ConversationTransport)
    }

    enum Action: Equatable, Sendable {
        case connected(UUID, SetupAgent, ConversationTransport)
        case beginWork(UUID)
        case finishWork(UUID)
    }

    private(set) var phase: Phase = .opening

    func accepts(_ attempt: UUID) -> Bool {
        self.attempt == attempt
    }

    mutating func reduce(_ action: Action) {
        switch action {
        case .connected(let attempt, let agent, let transport):
            guard accepts(attempt), phase == .opening, agent == target.agent else { return }
            phase = .ready(transport)
        case .beginWork(let attempt):
            guard accepts(attempt), case .ready(let transport) = phase else { return }
            phase = .busy(transport)
        case .finishWork(let attempt):
            guard accepts(attempt), case .busy(let transport) = phase else { return }
            phase = .ready(transport)
        }
    }

    var transport: ConversationTransport? {
        switch phase {
        case .ready(let transport), .busy(let transport): transport
        case .opening: nil
        }
    }
}

enum ProjectProfile: String, Sendable {
    case preparation = "aidlc-preparacao-v1"
    case execution = "aidlc-execucao-v1"

    var title: String { self == .preparation ? "Preparação" : "Execução v1" }

    var startPrompt: String {
        switch self {
        case .preparation:
            "Vamos preparar este projeto. Verifique se já temos a visão e o ambiente técnico e me oriente pelo próximo passo."
        case .execution:
            "Vamos usar vision.md e tech-env.md como entradas do AI-DLC v1. Verifique se já existe andamento e me conduza até a próxima revisão humana."
        }
    }
}

