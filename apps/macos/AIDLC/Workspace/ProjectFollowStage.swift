import SwiftUI

/// Composes Acompanhar for the visible project: the overview by unit in the
/// center, the execution session in the side panel, and the lifecycle actions
/// of the workspace.
struct ProjectFollowStage<Notes: View>: View {
    let project: ChatHistoryStore.Project
    let item: ProjectProgress
    let decision: ProcessModeDecision
    @ObservedObject var overview: ProcessOverviewModel
    @ObservedObject var session: ConversationViewModel
    let tabs: WorkspaceTabs
    let showExecution: () -> Void
    let perform: (ProcessAction.ID) -> Void
    @ViewBuilder var notes: () -> Notes

    private var current: Bool { overview.project == project.id }
    private var data: ProcessOverview? { current ? overview.snapshot?.overview : nil }

    /// Resuming keeps the title of the next action, as the previous screen did.
    private var actions: [ProcessAction] {
        decision.actions.map { action in
            guard action.id == .resumeConstruction, let title = item.nextAction?.title else { return action }
            return ProcessAction(id: action.id, title: title, available: action.available, reason: action.reason)
        }
    }

    var body: some View {
        FollowSurface(title: ProcessFollow.title(data), reason: decision.reason, overview: data,
                      provisional: current && overview.snapshot?.provisional == true,
                      loading: !current || overview.loading, error: current ? overview.error : nil,
                      stageTitles: Dictionary((item.stages ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }),
                      permissionPending: !session.permissions.isEmpty, actions: actions, perform: perform,
                      showExecution: showExecution, openSource: { tabs.openFile($0, in: .project(project.id)) }) {
            notes()
        }
    }
}
