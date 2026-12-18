import Combine
import Foundation

struct ProjectProgress: Decodable, Sendable {
    struct Journey: Decodable, Sendable {
        let step: String
        let action: String?
        let preparationRevision: String?
        let preparationConfirmed: String?
        let answerDelivery: WorkflowDecision.Delivery?
        let issue: String?
        let reconcileRevision: String?
        let observedPhase: String?
        let observedStage: String?
        let observedStatus: String?
    }

    struct Boundary: Decodable, Sendable {
        enum Mode: String, Decodable, Sendable { case ready, closed, authorized, construction }
        let mode: Mode
        let revision: String
        let stage: String?
        var canBuild: Bool { mode == .authorized || mode == .construction }
    }

    typealias Stage = ProcessStage

    struct GateDocument: Decodable, Sendable, Equatable {
        let path: String
        let title: String
        let digest: String
    }

    let installed: Bool
    let vision: Bool
    let environment: Bool
    let phase: String
    let stage: String?
    let status: String?
    let resourceIssue: String?
    let stale: Bool?
    let gate: String?
    let gateRevision: String?
    let gateIssue: String?
    let gateDocument: String?
    let gateDocumentDigest: String?
    let gateUnit: String?
    let questionRecoveryRevision: String?
    let gateRecoveryRevision: String?
    let gateApprovalStarted: Bool?
    let visualReview: WorkflowDecision.Gate.VisualReview?
    let visualSkillsAvailable: Bool?
    let offersStories: Bool?
    let artifacts: [ProjectDocuments.Artifact]?
    let phaseOutcomes: [String: String]?
    let stages: [Stage]?
    let gateDocuments: [GateDocument]?
    let boundary: Boundary?
    let reviewRevision: String?
    let reviews: [InceptionReview]?
    let journey: Journey?

    var decision: WorkflowDecision.Gate? {
        gate.map { WorkflowDecision.Gate(kind: $0, revision: gateRevision, offersStories: offersStories == true,
                                         visual: visualReview, issue: gateIssue, document: gateDocument,
                                         approvalStarted: gateApprovalStarted == true, questionRecoveryRevision: questionRecoveryRevision,
                                         unit: gateUnit, reviewRecoveryRevision: gateRecoveryRevision) }
    }

    var unresolvedConstructionReview: Bool { phase == "construction" && gate == nil && gateIssue != nil }

    var awaitsFirstQuestionsDocument: Bool {
        journey?.step == "first-questions" && questionRecoveryRevision != nil &&
            artifacts?.contains { $0.path == WorkspaceDocument.workflowStatePath } != true
    }

    var workspaceStatus: String? {
        switch gate {
        case "questions": questionRecoveryRevision == nil ? "Aguardando respostas" : "Perguntas a preparar"
        case "review": "Revisar requisitos"
        case "design": "Revisar design"
        default: status
        }
    }

    var planReviewScope: ConstructionPlanReviewModel.Scope? {
        guard gate == "construction-plan", let gateDocument, let gateRevision, let gateUnit else { return nil }
        return .init(document: gateDocument, revision: gateRevision, unit: gateUnit)
    }

    var nextAction: NextAction? {
        guard installed, journey?.issue == nil, gate == nil, phaseOutcomes?["operations"] != "complete",
              !unresolvedConstructionReview, boundary?.mode != .ready, boundary?.mode != .closed else { return nil }
        if boundary?.mode == .authorized { return .resumeConstruction }
        if stale == true { return .inspect }
        if let journey, journey.step == "preparation" {
            return journey.action == "confirm-preparation" ? .confirmPreparation : .prepare
        }
        if !vision || !environment { return .prepare }
        return phase == "preparation" ? .begin : .resume
    }

    enum NextAction: Equatable {
        case prepare, begin, confirmPreparation, resume, inspect, resumeConstruction

        var title: String {
            switch self {
            case .prepare: "Preparar projeto"
            case .begin: "Continuar AI-DLC"
            case .confirmPreparation: "Revisar e iniciar Inception"
            case .resume: "Retomar etapa"
            case .inspect: "Verificar andamento"
            case .resumeConstruction: "Retomar Construction"
            }
        }
    }

    var title: String {
        if boundary?.mode == .closed { return "Encerrado com artefatos" }
        return switch phase {
        case "inception": "Inception"
        case "construction": "Construction"
        case "operations": "Operations"
        case "preparation":
            if resourceIssue != nil { "Recursos pendentes" }
            else { installed ? (vision && environment ? "Entradas prontas" : "Preparação") : "A configurar" }
        default: "Andamento indisponível"
        }
    }

}

struct InceptionReview: Decodable, Identifiable, Sendable {
    let id: String
    let revision: String
    let attempt: String
    let status: String
    let report: String?
    let message: String?
    var active: Bool { ["reserved", "connecting", "running"].contains(status) }
}

enum ProjectWorkspaceService {
    enum Operation: String {
        case initialize = "init"
        case prepare, status
    }

    static func load(path: String, operation: Operation) throws -> ProjectProgress {
        let process = try AIDLCHelper.process(["project", operation.rawValue, path])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProjectError(message: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try JSONDecoder().decode(ProjectProgress.self, from: data)
    }
}

struct ProjectError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum WorkspaceSelection: Equatable {
    case projects
    case project(UUID, ProjectProfile?)
    case freeChat(SetupAgent?)

    var isFreeChat: Bool {
        if case .freeChat = self { return true }
        return false
    }

    var projectID: UUID? {
        if case .project(let id, _) = self { return id }
        return nil
    }

    var profile: ProjectProfile? {
        if case .project(_, let profile) = self { return profile }
        return nil
    }
}

@MainActor
final class ProjectWorkspaceModel: ObservableObject {
    struct State {
        var selection: WorkspaceSelection
        var projects: [ChatHistoryStore.Project] = []
        var projectsLoaded = false
        var progress: [UUID: ProjectProgress] = [:]
        var upgrades: [UUID: ProjectUpgrade] = [:]
        var upgradeBusy: Set<UUID> = []
        var upgradeMessages: [UUID: String] = [:]
        var upgradeReports: [UUID: String] = [:]
        var loading: Set<UUID> = []
        var errors: [UUID: String] = [:]
        var documentRevisions: [UUID: Int] = [:]
        var creatingProject = false
        var pendingProjectFolder: URL?
        var registrationError: String?
        var projectCreationError: String?
        var projectManagementError: String?
        var movingProjectID: UUID?
        var movingProjectFolder: Bool { movingProjectID != nil }
    }

    @Published private(set) var state: State
    @Published private(set) var projectAgent: SetupAgent?
    @Published private(set) var importFlow: ProjectImport?
    @Published private(set) var conversationHistoryError: String?
    /// Whether the side panel consultation of the selected project was asked a question.
    @Published private(set) var consultationRequested = false
    private var consultation: (project: UUID, agent: SetupAgent, conversation: ConversationViewModel)?
    private var consultationQuestion: String?
    private var consultationSubscription: AnyCancellable?
    private var availability: [SetupAgent: Bool] = [:]

    let fileTree = ProjectFileTree()
    let tabs: WorkspaceTabs
    /// Comments on the visible stop, stored with the other workflow drafts.
    let reviewComments: ReviewCommentsModel
    let legacyEntry: Bool
    private let session: ConversationViewModel
    private let repository: ChatHistoryStore
    private let preferences: UserDefaults
    let projectRoot: URL
    private var subscriptions: Set<AnyCancellable> = []
    private var loadingProjects = false
    private var refreshAgain: Set<UUID> = []
    private var profiles: [UUID: ProjectProfile] = [:]
    private var decisions: [UUID: WorkflowDecision] = [:]
    private var startSubscription: AnyCancellable?
    private var reviewTasks: [UUID: Task<Void, Never>] = [:]
    private var importTask: Task<Void, Never>?
    private var hydratedChatProject: UUID?
    private var restoringChatFocus = false
    private var chatContextConfirmed = false

    init(session: ConversationViewModel, repository: ChatHistoryStore, preferences: UserDefaults,
         preferredAgent: SetupAgent?, legacyEntry: Bool) {
        self.session = session
        self.repository = repository
        self.tabs = WorkspaceTabs(history: repository)
        reviewComments = ReviewCommentsModel(store: .init(load: { try repository.workflowDraft($0) },
                                                          replace: { try repository.replaceWorkflowDraft($0, key: $1, replacing: $2) }))
        self.preferences = preferences
        self.legacyEntry = legacyEntry
        projectAgent = legacyEntry ? .kiro : preferredAgent
        var root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("AI-DLC/Projetos", isDirectory: true)
        #if DEBUG
        if let testRoot = ProcessInfo.processInfo.environment["AIDLC_TEST_PROJECT_ROOT"] {
            root = URL(fileURLWithPath: testRoot, isDirectory: true)
        }
        #endif
        projectRoot = root
        if let id = preferences.string(forKey: "projects.selectedID").flatMap(UUID.init(uuidString:)) {
            let profile = preferences.string(forKey: "projects.profile").flatMap(ProjectProfile.init(rawValue:))
            profiles[id] = profile
            state = State(selection: .project(id, profile))
        } else {
            state = State(selection: .projects)
        }
        tabs.onChatFocus = { [weak self] projectID in
            guard let self, !self.restoringChatFocus, self.selected?.id == projectID else { return }
            self.reconcileConnection()
            if !self.legacyEntry, self.tabs.lastChat(in: .project(projectID)).id == .main,
               self.session.target?.project?.project.id != projectID {
                do { try self.repository.setProjectFocus(projectID, conversation: nil) }
                catch { self.conversationHistoryError = error.localizedDescription }
            }
        }
        session.$completedTurn
            .compactMap { $0 }
            .sink { [weak self] turn in
                guard let self, let project = self.session.target?.project?.project else { return }
                self.decisions[project.id]?.confirmNotice(turn)
                Task { await self.refresh(project, repeatIfLoading: true) }
            }
            .store(in: &subscriptions)
        session.statusChanges
            .scan((previous: ConversationViewModel.Status.closed, current: ConversationViewModel.Status.closed)) {
                (previous: $0.current, current: $1)
            }
            .filter { $0.previous == .waiting && $0.current == .closed }
            .sink { [weak self] _ in
                guard let self, let project = self.session.target?.project?.project else { return }
                Task { await self.refresh(project, repeatIfLoading: true) }
            }
            .store(in: &subscriptions)
    }

    var activeFreeAgent: SetupAgent? {
        if case .freeChat(let agent) = state.selection { return agent }
        return nil
    }

    var projects: [ChatHistoryStore.Project] { state.projects.filter { $0.visibility == .active } }
    var archivedProjects: [ChatHistoryStore.Project] { state.projects.filter { $0.visibility == .archived } }
    var selected: ChatHistoryStore.Project? { projects.first { $0.id == state.selection.projectID } }
    var canChangeProject: Bool { session.status != .waiting && !state.creatingProject && !state.movingProjectFolder }
    var decision: WorkflowDecision? { state.selection.projectID.flatMap { decisions[$0] } }

    func load() async {
        guard !loadingProjects, !state.projectsLoaded else { return }
        loadingProjects = true
        defer { loadingProjects = false }
        do {
            state.projects = try repository.projects()
            if !legacyEntry && !state.selection.isFreeChat && !projects.isEmpty {
                let original = state.selection
                let candidates = [selected].compactMap { $0 } + projects.filter { $0.id != original.projectID }
                let available = await Task.detached(priority: .utility) {
                    candidates.first { candidate in
                        var directory = ObjCBool(false)
                        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &directory) && directory.boolValue
                    }
                }.value
                guard !Task.isCancelled else { return }
                if state.selection == original, let project = available ?? candidates.first,
                   projects.contains(where: { $0.id == project.id }) {
                    changeSelection(.project(project.id, profiles[project.id]))
                }
            } else if state.selection.projectID != nil && selected == nil {
                changeSelection(.projects)
            }
            state.projectsLoaded = true
            hydrateChatFocus()
            reconcileConnection()
            if let current = selected { await refresh(current) }
            for project in projects where project.id != selected?.id {
                if Task.isCancelled { break }
                await refresh(project)
            }
        } catch {
            state.projectsLoaded = true
            state.registrationError = error.localizedDescription
        }
    }

    func select(_ project: ChatHistoryStore.Project) {
        guard canChangeProject, state.selection.projectID != project.id,
              projects.contains(where: { $0.id == project.id }) else { return }
        changeSelection(.project(project.id, legacyEntry ? nil : profiles[project.id]))
        Task { await refresh(project) }
    }

    func renameProject(_ project: ChatHistoryStore.Project, to name: String) throws {
        try repository.renameProject(project.id, to: name)
        state.projects = try repository.projects()
    }

    func changeProjectVisibility(_ project: ChatHistoryStore.Project, to visibility: ChatHistoryStore.ProjectVisibility) {
        guard canManageProject(project) else { return }
        do {
            try repository.setProjectVisibility(visibility, id: project.id)
            state.projects = try repository.projects()
            if visibility != .active { closeProject(project.id) }
        } catch {
            state.projectManagementError = error.localizedDescription
        }
    }

    func trashProject(_ project: ChatHistoryStore.Project) async {
        guard canManageProject(project) else { return }
        let previousSelection = state.selection.projectID == project.id ? state.selection : nil
        state.movingProjectID = project.id
        defer { state.movingProjectID = nil }
        if previousSelection != nil { changeSelection(.projects) }
        for (_, conversation) in tabs.assistants(in: .project(project.id)) { conversation.close() }
        do {
            let repository = repository
            try await Task.detached(priority: .userInitiated) { try repository.trashProject(project) }.value
            closeProject(project.id)
            state.projects.removeAll { $0.id == project.id }
        } catch {
            if let previousSelection { changeSelection(previousSelection) }
            state.projectManagementError = error.localizedDescription
        }
    }

    func clearProjectManagementError() { state.projectManagementError = nil }

    private func canManageProject(_ project: ChatHistoryStore.Project) -> Bool {
        guard !state.movingProjectFolder, !state.creatingProject,
              state.projects.contains(where: { $0.id == project.id }) else { return false }
        guard !state.loading.contains(project.id), reviewTasks[project.id] == nil,
              !(state.selection.projectID == project.id && session.status == .waiting),
              !tabs.assistants(in: .project(project.id)).contains(where: { $0.1.status == .waiting }) else {
            state.projectManagementError = "Aguarde o trabalho em andamento neste projeto e tente novamente."
            return false
        }
        return true
    }

    private func closeProject(_ id: UUID) {
        if state.selection.projectID == id { changeSelection(.projects) }
        if preferences.string(forKey: "projects.selectedID") == id.uuidString {
            preferences.removeObject(forKey: "projects.selectedID")
            preferences.removeObject(forKey: "projects.profile")
        }
        let scope = WorkspaceTabs.Scope.project(id)
        for tab in tabs.tabs(in: scope) where tab.id != .main { tabs.close(tab.id, in: scope) }
        state.progress.removeValue(forKey: id)
        state.upgrades.removeValue(forKey: id)
        state.upgradeReports.removeValue(forKey: id)
        state.upgradeMessages.removeValue(forKey: id)
        state.errors.removeValue(forKey: id)
        state.documentRevisions.removeValue(forKey: id)
        decisions.removeValue(forKey: id)
    }

    func openFreeChat(agent: SetupAgent?) {
        guard canChangeProject else { return }
        changeSelection(.freeChat(agent))
    }

    func updateAvailability(_ available: [SetupAgent: Bool]) {
        guard availability != available else { return }
        availability = available
        reconcileConnection()
    }

    func updatePreferredAgent(_ agent: SetupAgent) {
        guard !legacyEntry, projectAgent != agent else { return }
        projectAgent = agent
        startSubscription = nil
        if let selected { Task { await refresh(selected) } }
    }

    func openChat(agent: SetupAgent) {
        guard let project = selected else { tabs.openChat(agent: agent, project: nil); return }
        let target = state.selection.profile.map {
            ConversationTarget.project(ProjectConversation(project: project, profile: $0, agent: agent,
                                                           observer: !legacyEntry, assistant: true))
        }
        tabs.openChat(agent: agent, project: project, target: target) { [weak self] in
            Task { await self?.refresh(project, repeatIfLoading: true) }
        }
        Task { await refresh(project, repeatIfLoading: true) }
    }

    /// The read-only consultation of the side panel. It exists without a
    /// connection until the first question.
    var consultationConversation: ConversationViewModel? {
        guard let consultation, consultation.project == selected?.id else { return nil }
        return consultation.conversation
    }

    func askConsultation(_ question: String) {
        guard let consultation, consultation.project == selected?.id else { return }
        consultationQuestion = question
        consultationRequested = true
        consultationSubscription = consultation.conversation.statusChanges
            .filter { $0 == .ready }
            .first()
            .sink { [weak self] _ in
                Task { @MainActor in self?.sendConsultationQuestion() }
            }
        reconcileConnection()
    }

    private func sendConsultationQuestion() {
        guard let consultation, consultation.project == selected?.id, let question = consultationQuestion else { return }
        consultationQuestion = nil
        consultation.conversation.updateDraft(question)
        _ = consultation.conversation.sendDraft()
    }

    private func ensureConsultation(for project: ChatHistoryStore.Project) {
        if let current = consultation, current.project != project.id || current.agent != projectAgent {
            dropConsultation()
        }
        guard consultation == nil, !legacyEntry, let agent = projectAgent, let profile = state.selection.profile else { return }
        let conversation = ConversationViewModel(history: repository)
        conversation.activate(.project(ProjectConversation(project: project, profile: profile, agent: agent,
                                                           observer: true, assistant: true)),
                              restoreLatest: false, startConnection: false)
        consultation = (project.id, agent, conversation)
    }

    private func dropConsultation() {
        consultation?.conversation.close()
        consultation = nil
        consultationQuestion = nil
        consultationSubscription = nil
        if consultationRequested { consultationRequested = false }
    }

    func projectConversations() throws -> [ChatHistoryStore.ProjectEntry] {
        guard let selected else { return [] }
        return try repository.projectConversations(selected.id)
    }

    @discardableResult
    func showSavedConversation(_ entry: ChatHistoryStore.ProjectEntry) -> Bool {
        guard let project = selected, session.status != .waiting else { return false }
        if entry.isJourney {
            guard (try? repository.projectConversations(project.id, id: entry.id))?.first?.isJourney == true else { return false }
            tabs.select(.main, in: .project(project.id))
            return true
        }
        guard let target = entry.target(in: project, displayingWith: state.selection.profile ?? .preparation, legacy: legacyEntry)
        else { return false }
        let scope = WorkspaceTabs.Scope.project(project.id)
        if tabs.focusAssistant(entry.id, in: scope) { return true }
        if session.conversationID == entry.id, session.target == target {
            tabs.select(.main, in: scope)
            return true
        }
        let isMain = !entry.isAssistant && entry.savedProfile == state.selection.profile &&
            state.progress[project.id]?.boundary?.mode != .closed
        let wasRestoring = restoringChatFocus
        restoringChatFocus = true
        defer {
            restoringChatFocus = wasRestoring
            if !wasRestoring { reconcileConnection() }
        }
        if isMain {
            guard session.restore(entry.id, targeting: target) else { return false }
            session.deferProjectOpen()
            tabs.select(.main, in: scope)
            return true
        }
        return tabs.openChat(agent: target.agent, project: project, target: target, saved: entry) { [weak self] in
            Task { await self?.refresh(project, repeatIfLoading: true) }
        }
    }

    var canStartReplacement: Bool {
        guard let project = selected, let item = state.progress[project.id], item.installed,
              item.boundary?.mode != .closed, state.selection.profile != nil,
              state.errors[project.id] == nil, !state.loading.contains(project.id) else { return false }
        return chatContextConfirmed
    }

    @discardableResult
    func continueInNewConversation(_ previous: ConversationViewModel) -> Bool {
        guard canStartReplacement, canChangeProject, let project = selected else { return false }
        if previous !== session, let target = previous.target?.project, target.assistant,
           availability[target.agent] != false {
            openChat(agent: target.agent)
            return true
        }
        guard let projectAgent, legacyEntry || availability[projectAgent] != false else { return false }
        let scope = WorkspaceTabs.Scope.project(project.id)
        if previous === session, session.target?.project?.journey == true {
            session.reconnectWithoutContext()
            return true
        }
        session.setProjectFocus(false)
        session.close()
        restoringChatFocus = true
        tabs.select(.main, in: scope)
        restoringChatFocus = false
        reconcileConnection(restoreLegacyHistory: false)
        return true
    }

    func activate(_ profile: ProjectProfile) {
        guard canChangeProject, let project = selected, state.selection.profile != profile else { return }
        session.setProjectFocus(false)
        session.close()
        changeSelection(.project(project.id, profile))
    }

    func startProfile() {
        guard let project = selected, let profile = session.target?.project?.profile,
              session.target?.project?.project.id == project.id,
              state.progress[project.id]?.gate == nil else { return }
        _ = session.send(profile.startPrompt)
    }

    func performNextAction(in conversation: ConversationViewModel) {
        guard let project = selected, let item = state.progress[project.id], let action = item.nextAction,
              state.errors[project.id] == nil, !state.loading.contains(project.id),
              conversation.target?.project?.project.id == project.id, conversation.status == .ready else { return }
        switch action {
        case .confirmPreparation:
            return // The review dialog submits the captured revision.
        case .begin:
            guard canChangeProject, !tabs.assistants(in: .project(project.id)).contains(where: { $0.1.status == .waiting }) else { return }
            activate(.execution)
            guard let target = conversation.target?.project, target.profile == .execution else { return }
            startSubscription = conversation.statusChanges.filter { $0 == .ready }.first().sink { [weak self, weak conversation] _ in
                Task { @MainActor in
                    guard self?.selected?.id == project.id, let conversation, conversation.target?.project == target,
                          self?.state.progress[project.id]?.nextAction == .begin else { return }
                    _ = conversation.send(ProjectProfile.execution.startPrompt)
                }
            }
        case .prepare:
            _ = conversation.send(ProjectProfile.preparation.startPrompt)
        case .resume:
            _ = conversation.send("Confira o andamento atual do AI-DLC e me oriente sobre o próximo passo. Aguarde minha confirmação antes de atravessar uma revisão humana.")
        case .inspect:
            _ = conversation.send("Faça apenas uma leitura dos documentos do AI-DLC, explique por que o estado não pôde ser identificado e sugira como recuperá-lo. Aguarde confirmação antes de alterar arquivos.")
        case .resumeConstruction:
            startConstruction(in: conversation)
        }
    }

    enum LifecycleAction: String { case exit, authorize, reopen }

    struct LifecycleRequest: Encodable {
        var id: String = UUID().uuidString
        let action: String
        let revision: String
    }

    private static func ensureJourney(_ item: ProjectProgress, path: String) async throws -> ProjectProgress {
        guard item.installed, item.phase == "preparation", item.stale != true, item.journey == nil else { return item }
        let request = LifecycleRequest(id: "journey:preparation", action: "start-preparation", revision: "initial")
        return try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: path,
                                                   payload: JSONEncoder().encode(request))
    }

    func confirmPreparation(revision: String, in conversation: ConversationViewModel) async {
        guard conversation === session, let project = selected, conversation.status != .waiting,
              conversation.target?.project?.project.id == project.id,
              state.progress[project.id]?.journey?.preparationRevision == revision,
              state.loading.insert(project.id).inserted else { return }
        defer { state.loading.remove(project.id) }
        do {
            let request = LifecycleRequest(id: "journey:confirm:\(revision)", action: "confirm-preparation", revision: revision)
            let item = try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: project.path,
                                                           payload: JSONEncoder().encode(request))
            state.progress[project.id] = item
            state.documentRevisions[project.id, default: 0] += 1
            guard selected?.id == project.id else { return }
            state.errors[project.id] = nil
            let profile: ProjectProfile = item.journey?.step == "preparation" ? .preparation : .execution
            changeSelection(.project(project.id, profile), confirmedChatContext: true)
            guard let gate = item.decision, let target = session.target, target.project?.project.id == project.id else { return }
            if session.status == .ready {
                decisions[project.id]?.requestQuestionDocument(gate, in: session)
            } else {
                startSubscription = session.statusChanges.filter { $0 == .ready }.first().sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.selected?.id == project.id, self.session.target == target,
                              self.state.progress[project.id]?.decision == gate else { return }
                        self.decisions[project.id]?.requestQuestionDocument(gate, in: self.session)
                    }
                }
            }
        } catch {
            state.errors[project.id] = error.localizedDescription
            Task { await refresh(project, repeatIfLoading: true) }
        }
    }

    /// Accepts a state file that diverges from the confirmed checkpoint, after the person reviewed it.
    func acceptProgress(revision: String, project: ChatHistoryStore.Project) async {
        guard selected?.id == project.id, session.status != .waiting,
              state.progress[project.id]?.journey?.reconcileRevision == revision,
              state.loading.insert(project.id).inserted else { return }
        defer { state.loading.remove(project.id) }
        do {
            let request = LifecycleRequest(id: "journey:accept-progress:\(revision)", action: "accept-progress", revision: revision)
            let item = try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: project.path,
                                                           payload: JSONEncoder().encode(request))
            state.progress[project.id] = item
            state.documentRevisions[project.id, default: 0] += 1
            state.errors[project.id] = nil
            if selected?.id == project.id { reconcileConnection() }
        } catch {
            state.errors[project.id] = error.localizedDescription
            Task { await refresh(project, repeatIfLoading: true) }
        }
    }

    func decideLifecycle(_ action: LifecycleAction, project: ChatHistoryStore.Project) async {
        guard selected?.id == project.id, session.status != .waiting,
              let boundary = state.progress[project.id]?.boundary,
              state.loading.insert(project.id).inserted else { return }
        defer { state.loading.remove(project.id) }
        do {
            let payload = try JSONEncoder().encode(LifecycleRequest(action: action.rawValue, revision: boundary.revision))
            let item = try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: project.path, payload: payload)
            state.progress[project.id] = item
            state.documentRevisions[project.id, default: 0] += 1
            state.errors[project.id] = nil
            guard selected?.id == project.id else { return }
            chatContextConfirmed = true
            if action == .authorize, item.boundary?.canBuild == true,
               session.target?.project?.construction != true, item.journey == nil {
                session.setProjectFocus(false)
                session.close()
                tabs.select(.main, in: .project(project.id))
            }
            reconcileConnection(restoreLegacyHistory: action != .authorize)
            if action == .authorize, item.boundary?.canBuild == true, item.gate == nil, !item.unresolvedConstructionReview {
                if session.status == .ready { startConstruction(in: session) }
                else if let authorizedTarget = session.target {
                    startSubscription = session.statusChanges.filter { $0 == .ready }.first().sink { [weak self] _ in
                        // Published emits before the new connection is available to send a message.
                        Task { @MainActor in
                            guard let self, self.selected?.id == project.id, self.session.target == authorizedTarget else { return }
                            self.startConstruction(in: self.session)
                        }
                    }
                }
            }
        } catch {
            state.errors[project.id] = error.localizedDescription
        }
    }

    private func startConstruction(in conversation: ConversationViewModel) {
        guard let target = conversation.target?.project, target.construction,
              target.project.id == selected?.id, let item = state.progress[target.project.id], item.gate == nil,
              !item.unresolvedConstructionReview, let revision = item.boundary?.revision else { return }
        let prompt = item.phase == "construction"
            ? "Retome a fase Construction autorizada pela pessoa. Confira o estado salvo antes de agir. Se houver uma decisão humana pendente, explique qual é e aguarde confirmação explícita."
            : "Inicie a fase Construction autorizada pela pessoa para o plano de Inception aprovado. Confira o andamento salvo e execute até a próxima revisão humana."
        let intent = ConversationViewModel.StageIntent(id: UUID().uuidString, gate: "construction",
                                                        revision: revision, operation: "resume-construction")
        _ = conversation.send(prompt, intent: intent)
    }

    struct ReviewRequest: Encodable {
        let id = UUID()
        let agent = "codex"
        let category = "consistency"
        let revision: String
        let retryOf: String?
    }

    func requestReview(_ project: ChatHistoryStore.Project, retryOf: String? = nil) {
        guard selected?.id == project.id, reviewTasks[project.id] == nil,
              let revision = state.progress[project.id]?.reviewRevision else { return }
        reviewTasks[project.id] = Task {
            let poll = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { await refresh(project, repeatIfLoading: true) }
                }
            }
            defer { poll.cancel(); reviewTasks[project.id] = nil }
            do {
                let payload = try JSONEncoder().encode(ReviewRequest(revision: revision, retryOf: retryOf))
                _ = try await AIDLCHelper.projectRequest(InceptionReview.self, "review-inception", workspace: project.path, payload: payload)
                await refresh(project, repeatIfLoading: true)
            } catch {
                if !Task.isCancelled { state.errors[project.id] = error.localizedDescription }
            }
        }
    }

    func cancelReview(_ review: InceptionReview, project: ChatHistoryStore.Project) async {
        do {
            _ = try await AIDLCHelper.projectRequest(InceptionReview.self, "cancel-review", workspace: project.path, [review.id, review.attempt])
            reviewTasks[project.id]?.cancel()
            await refresh(project, repeatIfLoading: true)
        } catch {
            state.errors[project.id] = error.localizedDescription
        }
    }

    func register(_ result: Result<URL, Error>) {
        guard canChangeProject else { return }
        do {
            let folder = try result.get().standardizedFileURL.resolvingSymlinksInPath()
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw ProjectError(message: "Escolha uma pasta acessível.")
            }
            let project = try repository.registerProject(path: folder.path)
            state.projects = try repository.projects()
            select(project)
        } catch {
            state.registrationError = error.localizedDescription
        }
    }

    var canAnalyzeImport: Bool { availability[.codex] == true }

    func chooseImport(_ result: Result<URL, Error>) {
        guard canChangeProject else { return }
        if legacyEntry {
            register(result)
            return
        }
        do {
            let folder = try result.get().standardizedFileURL.resolvingSymlinksInPath()
            importFlow = ProjectImport(folder: folder)
            inspectImport()
        } catch {
            state.registrationError = error.localizedDescription
        }
    }

    func inspectImport(mapping: String? = nil) {
        guard let flow = importFlow, !flow.applying else { return }
        importTask?.cancel()
        importFlow?.operation = .inspect
        importFlow?.error = nil
        importFlow?.analysis = nil
        importTask = Task {
            do {
                let project = ChatHistoryStore.Project(id: flow.id, path: flow.folder.path)
                let preview = try await AIDLCHelper.projectRequest(ProjectImport.Preview.self, "inspect-import",
                                                                 workspace: project.path, mapping.map { [$0] } ?? [])
                guard !Task.isCancelled, importFlow?.id == flow.id else { return }
                importFlow?.setPreview(preview)
                importFlow?.operation = nil
            } catch {
                finishImportError(error, for: flow.id)
            }
        }
    }

    func recheckImport() { inspectImport(mapping: importFlow?.preview?.mapping) }

    func analyzeImport() {
        guard let flow = importFlow, let preview = flow.preview, flow.operation == nil, canAnalyzeImport else { return }
        importFlow?.operation = .analyze
        importFlow?.error = nil
        importTask = Task {
            do {
                let project = ChatHistoryStore.Project(id: flow.id, path: flow.folder.path)
                let analysis = try await AIDLCHelper.projectRequest(ProjectImport.Analysis.self, "analyze-import",
                                                                  workspace: project.path, [preview.fingerprint])
                guard !Task.isCancelled, importFlow?.id == flow.id else { return }
                if let plan = analysis.plan { importFlow?.setPreview(plan) }
                importFlow?.analysis = analysis
                importFlow?.operation = nil
            } catch {
                finishImportError(error, for: flow.id)
            }
        }
    }

    func setImportBranchCreation(_ enabled: Bool) { importFlow?.createBranch = enabled }
    func setImportBranch(_ branch: String) { importFlow?.branch = branch }
    func acknowledgeImportWorkingTree(_ acknowledged: Bool) { importFlow?.keepDirtyBranch = acknowledged }

    func reviseImport() {
        guard let flow = importFlow, flow.operation == nil else { return }
        importFlow?.revisePending = true
        importFlow?.error = nil
    }

    func closeImport() {
        guard importFlow?.applying != true else { return }
        importTask?.cancel()
        importTask = nil
        importFlow = nil
    }

    func openInspectedProject() {
        guard let flow = importFlow, flow.operation == nil,
              let preview = flow.preview, preview.kind == .plain || preview.kind == .compatible || preview.kind == .reviewUpdate else { return }
        importFlow?.operation = .inspect
        importTask = Task {
            do {
                let project = ChatHistoryStore.Project(id: flow.id, path: flow.folder.path)
                let checked = try await AIDLCHelper.projectRequest(ProjectImport.Preview.self, "inspect-import",
                                                                 workspace: project.path, preview.mapping.map { [$0] } ?? [])
                guard !Task.isCancelled, importFlow?.id == flow.id else { return }
                guard checked.fingerprint == preview.fingerprint, checked.recovery == nil else {
                    importFlow?.setPreview(checked)
                    importFlow?.operation = nil
                    importFlow?.error = "A pasta mudou. Confira a nova prévia antes de abrir."
                    return
                }
                finishImport(folder: flow.folder)
            } catch {
                finishImportError(error, for: flow.id)
            }
        }
    }

    func applyImport() {
        guard let flow = importFlow, flow.operation == nil, let submission = flow.request() else { return }
        importFlow?.operation = .apply
        importFlow?.error = nil
        importTask = Task {
            let project = ChatHistoryStore.Project(id: flow.id, path: flow.folder.path)
            do {
                let payload = try JSONEncoder().encode(submission)
                let receipt = try await AIDLCHelper.projectRequest(ProjectImport.Receipt.self, "apply-import",
                                                                 workspace: project.path, payload: payload)
                guard !Task.isCancelled, importFlow?.id == flow.id else { return }
                if receipt.complete {
                    finishImport(folder: flow.folder)
                } else {
                    let refreshed = try await AIDLCHelper.projectRequest(ProjectImport.Preview.self, "inspect-import", workspace: project.path)
                    guard !Task.isCancelled, importFlow?.id == flow.id else { return }
                    importFlow?.setPreview(refreshed)
                    importFlow?.operation = nil
                }
            } catch {
                if !Task.isCancelled, importFlow?.id == flow.id,
                   let refreshed = try? await AIDLCHelper.projectRequest(ProjectImport.Preview.self, "inspect-import", workspace: project.path),
                   importFlow?.id == flow.id, refreshed.recovery != nil {
                    importFlow?.setPreview(refreshed)
                }
                finishImportError(error, for: flow.id)
            }
        }
    }

    private func finishImport(folder: URL) {
        let reopening = selected?.path == folder.path ? selected : nil
        importFlow = nil
        importTask = nil
        register(.success(folder))
        if let reopening { Task { await refresh(reopening, repeatIfLoading: true) } }
    }

    private func finishImportError(_ error: Error, for id: UUID) {
        guard !Task.isCancelled, importFlow?.id == id else { return }
        importFlow?.operation = nil
        importFlow?.error = error.localizedDescription
    }

    func clearRegistrationError() { state.registrationError = nil }

    func clearProjectCreationError() { state.projectCreationError = nil }

    @discardableResult
    func createProject(named name: String? = nil, at requested: URL? = nil) async -> Bool {
        guard canChangeProject else { return false }
        state.creatingProject = true
        state.projectCreationError = nil
        defer { state.creatingProject = false }
        do {
            let folder: URL
            if let pending = state.pendingProjectFolder, requested == nil || requested?.standardizedFileURL == pending.standardizedFileURL {
                folder = pending
            } else if let requested {
                state.pendingProjectFolder = nil
                let files = FileManager.default
                try files.createDirectory(at: requested.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createDirectory(at: requested, withIntermediateDirectories: false)
                folder = requested
            } else {
                folder = try ChatHistoryStore.Project.reserveFolder(
                    in: projectRoot, named: projects.isEmpty ? "Meu primeiro projeto" : "Novo projeto"
                )
            }
            state.pendingProjectFolder = folder
            let initialized = try await Task.detached(priority: .utility) {
                try ProjectWorkspaceService.load(path: folder.path, operation: .initialize)
            }.value
            let item = if legacyEntry { initialized }
                else { try await Self.ensureJourney(initialized, path: folder.path) }
            let project = try repository.registerProject(path: folder.resolvingSymlinksInPath().path, name: name, newFolder: true)
            state.projects = try repository.projects()
            state.projectsLoaded = true
            state.progress[project.id] = item
            state.pendingProjectFolder = nil
            changeSelection(.project(project.id, .preparation), confirmedChatContext: true)
            return true
        } catch {
            let path = requested?.path ?? state.pendingProjectFolder?.path ?? projectRoot.path
            let message = "\(error.localizedDescription)\n\(path)"
            if requested != nil {
                state.projectCreationError = message
            } else {
                state.registrationError = message
            }
            return false
        }
    }

    func inspectUpgrade(_ project: ChatHistoryStore.Project, preserving skill: String? = nil) async {
        guard state.upgradeBusy.insert(project.id).inserted else { return }
        defer { state.upgradeBusy.remove(project.id) }
        do {
            let plan = try await AIDLCHelper.projectRequest(ProjectUpgrade.self, "inspect-upgrade", workspace: project.path,
                                                           skill.map { [$0] } ?? [])
            guard projects.contains(where: { $0.id == project.id }) else { return }
            state.upgrades[project.id] = plan.needsAttention ? plan : nil
            state.upgradeMessages[project.id] = nil
            if !plan.needsAttention { await refresh(project, repeatIfLoading: true) }
        } catch {
            state.upgradeMessages[project.id] = error.localizedDescription
        }
    }

    func analyzeUpgrade(_ project: ChatHistoryStore.Project) async {
        guard state.upgrades[project.id]?.kind == .review, state.upgradeBusy.insert(project.id).inserted else { return }
        defer { state.upgradeBusy.remove(project.id) }
        do {
            let analysis = try await AIDLCHelper.projectRequest(ProjectUpgrade.Analysis.self, "analyze-upgrade", workspace: project.path)
            guard projects.contains(where: { $0.id == project.id }) else { return }
            state.upgradeReports[project.id] = analysis.report
            state.upgradeMessages[project.id] = nil
        } catch {
            state.upgradeMessages[project.id] = error.localizedDescription
        }
    }

    func applyUpgrade(_ request: ProjectUpgrade.Request, project: ChatHistoryStore.Project) async {
        guard let plan = state.upgrades[project.id], plan.canApply, plan.fingerprint == request.fingerprint,
              state.upgradeBusy.insert(project.id).inserted else { return }
        defer { state.upgradeBusy.remove(project.id) }
        do {
            _ = try await AIDLCHelper.projectRequest(ProjectUpgrade.Receipt.self, "apply-upgrade", workspace: project.path,
                                                     payload: JSONEncoder().encode(request))
            guard projects.contains(where: { $0.id == project.id }) else { return }
            state.upgradeMessages[project.id] = nil
            state.upgradeReports[project.id] = nil
            let profile: ProjectProfile = plan.state.phase == "preparation" ? .preparation : .execution
            let historyKey = "project:\(project.id.uuidString):journey"
            do { try repository.promoteProjectConversation(project.id, profile: profile.rawValue, to: historyKey) }
            catch { conversationHistoryError = error.localizedDescription }
            await refresh(project, repeatIfLoading: true)
        } catch {
            if let updated = try? await AIDLCHelper.projectRequest(ProjectUpgrade.self, "inspect-upgrade", workspace: project.path),
               projects.contains(where: { $0.id == project.id }) {
                state.upgrades[project.id] = updated.needsAttention ? updated : nil
            }
            state.upgradeMessages[project.id] = error.localizedDescription
        }
    }

    func refresh(_ project: ChatHistoryStore.Project, prepare: Bool = false, repeatIfLoading: Bool = false) async {
        guard projects.contains(where: { $0.id == project.id }), state.movingProjectID != project.id else { return }
        guard state.loading.insert(project.id).inserted else {
            if repeatIfLoading { refreshAgain.insert(project.id) }
            return
        }
        defer { state.loading.remove(project.id) }
        let path = project.path
        var shouldPrepare = prepare
        repeat {
            let preparing = shouldPrepare
            let observedTurn = session.completedTurn?.id
            let previousSkills = state.progress[project.id]?.visualSkillsAvailable == true
            do {
                if !legacyEntry {
                    let plan = try await AIDLCHelper.projectRequest(ProjectUpgrade.self, "inspect-upgrade", workspace: path)
                    guard !Task.isCancelled, projects.contains(where: { $0.id == project.id }) else { break }
                    state.upgrades[project.id] = plan.needsAttention ? plan : nil
                    if plan.needsAttention {
                        state.progress[project.id] = nil
                        state.errors[project.id] = nil
                        if state.selection.projectID == project.id { reconcileConnection() }
                        break
                    }
                }
                let loaded = try await Task.detached(priority: .utility) {
                    try ProjectWorkspaceService.load(path: path, operation: preparing ? .prepare : .status)
                }.value
                let item = if !legacyEntry, selected?.id == project.id, session.status != .waiting {
                    try await Self.ensureJourney(loaded, path: path)
                } else { loaded }
                guard !Task.isCancelled else { break }
                state.progress[project.id] = item
                state.documentRevisions[project.id, default: 0] += 1
                state.errors[project.id] = nil
                if state.selection.projectID == project.id { chatContextConfirmed = true }
                if !legacyEntry, state.selection.projectID == project.id, item.installed {
                    let profile: ProjectProfile = if let journey = item.journey {
                        journey.step == "preparation" ? .preparation : .execution
                    } else if !item.vision || !item.environment { .preparation }
                    else if item.phase != "preparation" || state.selection.profile == .execution { .execution }
                    else { .preparation }
                    if state.selection.profile != profile { changeSelection(.project(project.id, profile)) }
                }
                if preparing, !previousSkills, item.visualSkillsAvailable == true, state.selection.projectID == project.id {
                    session.reloadExecutionProfile(projectID: project.id)
                    for (_, conversation) in tabs.assistants(in: .project(project.id)) {
                        conversation.reloadExecutionProfile(projectID: project.id)
                    }
                }
            } catch {
                // Preserve a confirmed conversation and gate when refreshing encounters a transient failure.
                state.errors[project.id] = error.localizedDescription
            }
            if state.selection.projectID == project.id {
                reconcileConnection(workflowRefreshed: state.errors[project.id] == nil && observedTurn == session.completedTurn?.id)
            }
            shouldPrepare = false
        } while refreshAgain.remove(project.id) != nil && !Task.isCancelled
    }

    private func changeSelection(_ selection: WorkspaceSelection, confirmedChatContext: Bool = false) {
        if state.selection != selection { startSubscription = nil }
        state.selection = selection
        if case .project(let id, let profile) = selection {
            profiles[id] = profile
            decisions[id] = decisions[id] ?? selected.map { WorkflowDecision(project: $0, store: repository) }
            preferences.set(id.uuidString, forKey: "projects.selectedID")
            preferences.set(profile?.rawValue ?? "", forKey: "projects.profile")
        }
        hydrateChatFocus()
        if confirmedChatContext { chatContextConfirmed = true }
        reconcileConnection()
    }

    private func hydrateChatFocus() {
        let project = selected
        guard hydratedChatProject != project?.id else { return }
        if let previous = hydratedChatProject {
            for (_, conversation) in tabs.assistants(in: .project(previous)) { conversation.setProjectFocus(false) }
        }
        hydratedChatProject = project?.id
        chatContextConfirmed = false
        conversationHistoryError = nil
        session.setProjectFocus(false)
        session.close()
        guard let project, !legacyEntry else { return }
        let scope = WorkspaceTabs.Scope.project(project.id)
        restoringChatFocus = true
        defer { restoringChatFocus = false }
        do {
            switch try repository.projectFocus(project.id) {
            case .conversation(let id):
                guard let entry = try repository.projectConversations(project.id, id: id).first else {
                    try repository.setProjectFocus(project.id, conversation: nil)
                    tabs.select(.main, in: scope)
                    return
                }
                if state.selection.profile == nil, let profile = entry.savedProfile {
                    state.selection = .project(project.id, profile)
                    profiles[project.id] = profile
                    preferences.set(profile.rawValue, forKey: "projects.profile")
                }
                if !showSavedConversation(entry) {
                    try repository.setProjectFocus(project.id, conversation: nil)
                    tabs.select(.main, in: scope)
                }
            case .main, .legacy:
                tabs.select(.main, in: scope)
            }
        } catch {
            conversationHistoryError = error.localizedDescription
        }
    }

    private func reconcileConnection(workflowRefreshed: Bool = false, restoreLegacyHistory: Bool = true) {
        if case .freeChat(let agent) = state.selection {
            dropConsultation()
            session.activate(agent.map(ConversationTarget.free))
            return
        }
        guard let project = selected else {
            dropConsultation()
            if !(legacyEntry && state.selection == .projects && session.target?.project == nil) { session.activate(nil) }
            return
        }
        let scope = WorkspaceTabs.Scope.project(project.id)
        let last = tabs.lastChat(in: scope)
        ensureConsultation(for: project)
        let side = consultation.map { [($0.agent, $0.conversation)] } ?? []
        let assistants = tabs.assistants(in: scope) + side
        for (_, conversation) in assistants {
            if case .assistant(_, let active) = last.content, active === conversation { continue }
            conversation.setProjectFocus(false)
        }
        if last.id != .main { session.setProjectFocus(false) }
        let item = state.progress[project.id]
        let profile = state.selection.profile
        let hasContext = item?.installed == true && profile != nil &&
            (profile != .execution || item?.journey != nil || (item?.vision == true && item?.environment == true))
        let ready = hasContext && (legacyEntry || item?.boundary?.mode != .closed)
        if let item, let profile, hasContext && (ready || item.journey != nil) {
            if decisions[project.id] == nil { decisions[project.id] = WorkflowDecision(project: project, store: repository) }
            if let agent = projectAgent, !session.showingSavedConversation || (item.journey != nil && last.id == .main) {
                let target = ConversationTarget.project(ProjectConversation(project: project, profile: profile, agent: agent,
                                                                            managed: !legacyEntry,
                                                                            construction: !legacyEntry && item.boundary?.canBuild == true,
                                                                            journey: item.journey != nil))
                if session.target != target, session.status != .waiting {
                    let fallbackToMainHistory = restoreLegacyHistory &&
                        ((try? repository.projectFocus(project.id)) == .legacy || (last.id != .main && session.target == nil))
                    if item.journey?.step == "preparation" {
                        do { try repository.promoteProjectConversation(project.id, profile: ProjectProfile.preparation.rawValue, to: target.historyKey) }
                        catch { conversationHistoryError = error.localizedDescription }
                    }
                    session.activate(target, restoreLatest: item.journey != nil || fallbackToMainHistory, startConnection: false)
                    session.saveProjectFocus()
                }
            }
            if session.target?.project?.project.id == project.id {
                if item.journey?.step == "preparation" { session.introduceJourney() }
                session.updateWorkflow(.init(phase: item.phase, stage: item.stage,
                                             revision: item.gateRevision ?? item.reviewRevision ?? item.boundary?.revision,
                                             awaitingDecision: item.gate != nil || item.unresolvedConstructionReview ||
                                                item.boundary?.mode == .ready || item.stale == true || item.journey?.issue != nil ||
                                                state.errors[project.id] != nil),
                                       refreshed: workflowRefreshed)
            }
            for (agent, conversation) in assistants where !conversation.showingSavedConversation && conversation.status != .waiting {
                let target = ConversationTarget.project(ProjectConversation(project: project, profile: profile, agent: agent,
                                                                            observer: !legacyEntry, assistant: true))
                if conversation.target != target {
                    conversation.activate(target, restoreLatest: false, startConnection: false)
                    conversation.saveProjectFocus()
                }
            }
        }

        for conversation in [session] + assistants.map(\.1) {
            guard let target = conversation.target?.project, target.project.id == project.id else { continue }
            let focused = if conversation === consultation?.conversation {
                consultationRequested
            } else {
                switch last.content {
                case .main: conversation === session
                case .assistant(_, let active): conversation === active
                default: false
                }
            }
            let compatible = target.profile == profile && (conversation === session
                ? target.construction == (!legacyEntry && item?.boundary?.canBuild == true)
                : target.assistant && conversation.usesCurrentHistoryKey)
            let installed = legacyEntry || availability[target.agent] != false
            let validated = chatContextConfirmed && state.errors[project.id] == nil
            let alreadyConnected = conversation.status == .ready || conversation.status == .waiting
            let allowed = ready && compatible && installed && item?.journey?.issue == nil && (validated || alreadyConnected)
            let reason = if state.upgrades[project.id] != nil { "Confira a atualização deste projeto para continuar." }
                else if let issue = item?.journey?.issue { issue }
                else if !validated && state.errors[project.id] != nil { "Não foi possível verificar o andamento do projeto." }
                else if !installed { "\(target.agent.name) está indisponível." }
                else if !chatContextConfirmed || item == nil { "Verificando o andamento do projeto…" }
                else if !compatible || !ready { "O andamento do AI-DLC mudou desde esta conversa." }
                else { nil as String? }
            if !legacyEntry { conversation.setProjectFocus(focused) }
            conversation.configureProjectConnection(allowed: allowed, start: focused, unavailableReason: reason)
        }
    }

}
