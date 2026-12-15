struct JourneyState: Equatable {
    enum Route: Equatable {
        case welcome
        case workspace
        case agents
        case review(SetupAgent)
    }

    enum Action {
        case openFreeChat
        case requestAgents
        case showAgents
        case chooseAgent(SetupAgent)
        case review(SetupAgent)
        case editReadReplies(Bool)
        case cancel
        case confirm(openConversation: Bool)
    }

    var route: Route
    var previousRoute: Route
    var preferredAgent: SetupAgent?
    var readReplies: Bool
    var candidate: SetupAgent?
    var readRepliesDraft = false
    var waitingForAgents = false

    mutating func reduce(_ action: Action) {
        switch action {
        case .openFreeChat:
            route = .workspace
        case .requestAgents:
            previousRoute = route
            candidate = preferredAgent
            waitingForAgents = true
        case .showAgents:
            waitingForAgents = false
            route = .agents
        case .chooseAgent(let agent):
            candidate = agent
        case .review(let agent):
            candidate = agent
            readRepliesDraft = readReplies
            route = .review(agent)
        case .editReadReplies(let value):
            readRepliesDraft = value
        case .cancel:
            waitingForAgents = false
            if case .review = route {
                route = .agents
            } else {
                route = previousRoute
            }
        case .confirm:
            guard case .review(let agent) = route else { return }
            preferredAgent = agent
            readReplies = readRepliesDraft
            route = .workspace
        }
    }
}
