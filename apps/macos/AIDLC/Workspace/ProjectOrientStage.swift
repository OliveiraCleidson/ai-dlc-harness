import SwiftUI

/// Composes Situar-se for the visible project: the map, the notes of the
/// orientation, and the workflow conversation one click away. Lifecycle
/// actions run in the workspace; accepting the progress asks first.
struct ProjectOrientStage<Notes: View>: View {
    private struct ProgressReview: Identifiable {
        let revision: String
        var id: String { revision }
    }

    let project: ChatHistoryStore.Project
    let item: ProjectProgress?
    let decision: ProcessModeDecision
    let phases: [ProcessRailPhase]
    @ObservedObject var overview: ProcessOverviewModel
    @ObservedObject var session: ConversationViewModel
    /// Whether the workflow session belongs to this project and can be shown.
    let conversationAvailable: Bool
    let tabs: WorkspaceTabs
    let readReplies: Bool
    let voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    let onConfigure: () -> Void
    let continueInNewConversation: (() -> Void)?
    let perform: (ProcessAction.ID) -> Void
    let acceptProgress: (String) -> Void
    @ViewBuilder var notes: () -> Notes

    @State private var showingConversation = false
    @State private var progressReview: ProgressReview?

    private var scope: WorkspaceTabs.Scope { .project(project.id) }

    private var timeline: ProcessTimelineState {
        guard overview.project == project.id else { return ProcessTimelineState(loading: true) }
        return ProcessTimelineState(events: overview.snapshot?.overview.timeline, truncated: overview.snapshot?.overview.truncated ?? [],
                                    error: overview.error, loading: overview.loading)
    }

    var body: some View {
        VStack(spacing: 0) {
            if conversationAvailable {
                WorkflowSessionBar(session: session, showingConversation: $showingConversation,
                                   continueInNewConversation: continueInNewConversation, returnTitle: "Voltar ao mapa")
            }
            if showingConversation && conversationAvailable {
                // Between stages no decision is pending, so the person can still write to the agent.
                ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                      waitingForAgents: waitingForAgents,
                                      openArtifact: { tabs.openFile($0, in: scope) },
                                      openDocumentLink: { tabs.openLinkedFile($0, in: scope) }, showsNewConversation: false,
                                      showsComposer: decision.orientation == .resume,
                                      continueInNewConversation: continueInNewConversation, onConfigure: onConfigure)
            } else {
                OrientSurface(orientation: decision.orientation ?? .resume, reason: decision.reason, phases: phases,
                              actions: decision.actions, perform: handle,
                              openSource: { tabs.openFile($0, in: scope) }, timeline: timeline) {
                    notes()
                }
            }
        }
        .sheet(item: $progressReview) { review in
            acceptSheet(review)
        }
    }

    private func handle(_ id: ProcessAction.ID) {
        if id == .acceptProgress {
            if let revision = item?.journey?.reconcileRevision { progressReview = ProgressReview(revision: revision) }
        } else {
            perform(id)
        }
    }

    private func acceptSheet(_ review: ProgressReview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Aceitar o andamento atual?").font(AppTypography.label)
            Text("O arquivo de estado mudou fora de um turno confirmado. Confira a diferença. Aceitar não cria aprovações nem altera arquivos.")
                .font(AppTypography.detail)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Confirmado").foregroundStyle(.secondary)
                    Text([item?.title, item?.stage, item?.status].compactMap { $0 }.joined(separator: " · "))
                }
                GridRow {
                    Text("Atual").foregroundStyle(.secondary)
                    Text([item?.journey?.observedPhase?.capitalized, item?.journey?.observedStage, item?.journey?.observedStatus]
                        .compactMap { $0 }.joined(separator: " · "))
                }
            }
            .font(AppTypography.detail)
            HStack {
                Button("Abrir estado do AI-DLC") { tabs.openFile(WorkspaceDocument.workflowStatePath, in: scope) }
                    .buttonStyle(.link)
                Spacer()
                Button("Agora não") { progressReview = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Aceitar andamento") {
                    progressReview = nil
                    acceptProgress(review.revision)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(item?.journey?.reconcileRevision != review.revision || session.status == .waiting)
                .accessibilityIdentifier("confirm-accept-progress")
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
