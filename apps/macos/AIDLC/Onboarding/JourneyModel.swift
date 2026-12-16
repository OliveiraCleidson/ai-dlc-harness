import Combine
import Foundation

@MainActor
final class JourneyModel: ObservableObject {
    @Published private(set) var state: JourneyState

    let conversation: ConversationViewModel
    let workspace: ProjectWorkspaceModel
    let discovery = AgentDiscovery()
    let voice = ElevenVoiceSettings()
    let voiceTestConversation: ConversationViewModel
    let startedAt = Date.now
    private let preferences: UserDefaults
    private var pickerTimeout: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let preferredAgent = preferences.string(forKey: "setup.preferredAgent").flatMap(SetupAgent.init(rawValue:))
        #if DEBUG
        let legacy = ProcessInfo.processInfo.environment["AIDLC_TEST_LEGACY_ENTRY"] == "1"
        let previewOnboarding = ProcessInfo.processInfo.environment["AIDLC_PREVIEW_ONBOARDING"] == "1"
        let route: JourneyState.Route = (legacy || previewOnboarding) && !(preferences.bool(forKey: "setup.completed") && preferredAgent != nil)
            ? .welcome : .workspace
        #else
        let legacy = false
        let route: JourneyState.Route = .workspace
        #endif
        state = JourneyState(route: route, previousRoute: route, preferredAgent: preferredAgent,
                             readReplies: preferences.bool(forKey: "setup.readReplies"))
        let repository = ChatHistoryStore()
        let conversation = ConversationViewModel(history: repository)
        self.conversation = conversation
        #if DEBUG
        voiceTestConversation = legacy ? conversation : ConversationViewModel()
        #else
        voiceTestConversation = ConversationViewModel()
        #endif
        workspace = ProjectWorkspaceModel(session: conversation, repository: repository, preferences: preferences,
                                          preferredAgent: preferredAgent, legacyEntry: legacy)

        discovery.$availability
            .sink { [weak self] availability in
                self?.workspace.updateAvailability(availability.mapValues { $0.state == .ready })
                if availability.values.contains(where: { $0.state == .ready }) {
                    self?.showPickerIfRequested()
                }
            }
            .store(in: &subscriptions)
        discovery.$status
            .sink { [weak self] status in
                if status == .finished || status == .failed { self?.showPickerIfRequested() }
            }
            .store(in: &subscriptions)
    }

    func start() async {
        discovery.start()
        await workspace.load()
    }

    func send(_ action: JourneyState.Action) {
        state.reduce(action)
        switch action {
        case .openFreeChat:
            workspace.openFreeChat(agent: state.preferredAgent)
        case .requestAgents:
            discovery.start()
            if discovery.canShowPicker {
                showPickerIfRequested()
            } else {
                pickerTimeout?.cancel()
                pickerTimeout = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(850))
                        self?.showPickerIfRequested()
                    } catch { return }
                }
            }
        case .confirm(let openConversation):
            guard let agent = state.preferredAgent else { return }
            preferences.set(agent.rawValue, forKey: "setup.preferredAgent")
            preferences.set(state.readReplies, forKey: "setup.readReplies")
            preferences.set(true, forKey: "setup.completed")
            workspace.updatePreferredAgent(agent)
            if openConversation && (!workspace.legacyEntry || workspace.state.selection.isFreeChat) {
                workspace.openFreeChat(agent: agent)
            }
            if voiceTestConversation !== conversation { voiceTestConversation.close() }
        case .cancel:
            pickerTimeout?.cancel()
            if voiceTestConversation !== conversation { voiceTestConversation.close() }
        case .showAgents, .chooseAgent, .review, .editReadReplies:
            break
        }
    }

    private func showPickerIfRequested() {
        guard state.waitingForAgents else { return }
        pickerTimeout?.cancel()
        state.reduce(.showAgents)
    }

    func stop() {
        pickerTimeout?.cancel()
        discovery.cancel()
        workspace.tabs.closeAll()
        voiceTestConversation.close()
        conversation.close()
    }
}
