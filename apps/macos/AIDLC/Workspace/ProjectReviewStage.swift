import AppKit
import Combine
import SwiftUI

/// Composes the Revisar mode for the workflow session. The stop comes from the
/// project status, decisions go through `WorkflowDecision`, and the documents
/// open in the artifact reader at the center.
struct ProjectReviewStage<Conference: View>: View {
    let project: ChatHistoryStore.Project
    let item: ProjectProgress
    let gate: WorkflowDecision.Gate
    @ObservedObject var decision: WorkflowDecision
    @ObservedObject var planReview: ConstructionPlanReviewModel
    @ObservedObject var session: ConversationViewModel
    let consultation: ConversationViewModel?
    let documentRevision: Int
    let reviewerReady: Bool
    let lifecycleBusy: Bool
    let tabs: WorkspaceTabs
    let readReplies: Bool
    let voice: ElevenVoiceSettings
    let waitingForAgents: Bool
    let onConfigure: () -> Void
    let continueInNewConversation: (() -> Void)?
    let decide: (ProjectWorkspaceModel.LifecycleAction) -> Void
    let refresh: () async -> Void
    @ViewBuilder var conference: () -> Conference

    @State private var selection: String?
    @State private var changes = ""
    @State private var sourceDocuments: Set<String> = []
    @State private var consultationRunning = false
    @State private var showingConversation = false
    @State private var showingAnswer = true
    @Environment(\.colorScheme) private var colorScheme

    private var scope: WorkspaceTabs.Scope { .project(project.id) }
    private var constructionSession: Bool { session.target?.project?.construction == true }

    var body: some View {
        VStack(spacing: 0) {
            sessionControls
            if showingConversation {
                ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                      waitingForAgents: waitingForAgents,
                                      openArtifact: { tabs.openFile($0, in: scope) },
                                      openDocumentLink: { tabs.openLinkedFile($0, in: scope) }, showsNewConversation: false,
                                      showsComposer: false, continueInNewConversation: continueInNewConversation,
                                      onConfigure: onConfigure)
            } else {
                ReviewSurface(title: gate.title, detail: detail, documents: documents, selection: $selection,
                              actions: ProcessModePolicy.decide(situation).actions, changes: $changes,
                              perform: perform, sendChanges: { await decision.review(session, gate: gate, changes: changes) },
                              openInTab: openInTab) {
                    notes
                } reader: { document in
                    reader(document)
                } aids: {
                    aids
                }
            }
        }
        .task(id: gate) { decision.loadReview(gate) }
        .task(id: item.planReviewScope) { if let scope = item.planReviewScope { planReview.configure(scope) } }
        .onChange(of: gate.revision) { _ in selection = nil }
        .onReceive(consultation?.statusChanges ?? Empty().eraseToAnyPublisher()) { status in
            consultationRunning = status == .waiting
        }
    }

    // MARK: Policy

    private var situation: ProcessSituation {
        let offersStories = gate.kind == "review" && (gate.offersStories
            || session.latestAnswer?.localizedCaseInsensitiveContains("Add User Stories") == true
            || session.latestAnswer?.localizedCaseInsensitiveContains("Incluir histórias") == true)
        var situation = ProcessSituation(phase: ProcessSituation.Phase(rawValue: item.phase) ?? .unknown)
        situation.inceptionReady = item.boundary?.mode == .ready
        situation.stop = .approval(kind: gate.kind, offersStories: offersStories,
                                   needsConstructionSession: gate.isConstruction && !constructionSession,
                                   visual: gate.isDesign, known: gate.isKnown)
        situation.documentReady = gate.revision != nil
        situation.documentPresented = ProcessReview.allPresented(documents)
        situation.vision = item.vision
        situation.environment = item.environment
        situation.consultationRunning = consultationRunning
        situation.sessionReady = session.workflowIdentity(for: project.id) != nil && session.permissions.isEmpty
            && session.readyAttempt != nil
        situation.sending = decision.busy || lifecycleBusy
        situation.planReviewPending = gate.isConstructionPlan
            && (planReview.applying || planReview.sending || (planReview.proposal != nil && planReview.proposal?.scope == item.planReviewScope))
        if gate.approvalStarted {
            situation.approvalDelivery = .started
        } else if decision.sentReview {
            situation.approvalDelivery = gate.visual?.approved == true ? .recorded : .unconfirmed
        }
        return situation
    }

    private func perform(_ action: ProcessAction.ID) {
        switch action {
        case .approve: Task { await decision.review(session, gate: gate) }
        case .includeStories: Task { await decision.review(session, gate: gate, includeStories: true) }
        case .confirmDelivery: Task { await decision.retryReview(session, gate: gate) }
        case .prepareDocument: decision.requestReviewDocument(gate, in: session)
        case .authorizeSession: decide(.authorize)
        case .exitWithArtifacts: decide(.exit)
        default: break
        }
    }

    // MARK: Documents

    private var documents: [ProcessReviewDocument] {
        let items: [(path: String, title: String, digest: String?)]
        if gate.isDesign, let visual = gate.visual {
            items = visual.paths.map { ($0, visualTitle($0), visual.files[$0]) }
        } else if gate.isConstructionPlan, let path = gate.document {
            items = [(path, "Plano da unidade", item.gateDocumentDigest)]
        } else if let documents = item.gateDocuments, !documents.isEmpty {
            items = documents.map { ($0.path, $0.title, $0.digest) }
        } else {
            let paths = gate.reviewPaths.isEmpty ? (gate.documentPath.map { [$0] } ?? []) : gate.reviewPaths
            items = paths.map { ($0, ($0 as NSString).lastPathComponent, nil) }
        }
        return ProcessReview.documents(items, revision: gate.revision, viewed: decision.openedReviewDocuments)
    }

    private func visualTitle(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        if path == WorkspaceDocument.prototypePath { return "Protótipo" }
        return WorkspaceDocument.isDiagram(path) ? "Diagrama · \(name)" : name
    }

    private func reader(_ document: ProcessReviewDocument) -> some View {
        let path = document.path
        let artifacts = gate.isDesign ? gate.visual?.files : document.digest.map { [path: $0] }
        return ProjectDocumentReader(
            project: project,
            document: WorkspaceDocument(path: path, mode: sourceDocuments.contains(path) ? .source : .preview),
            revision: documentRevision,
            onMode: { mode in
                if mode == .source { sourceDocuments.insert(path) } else { sourceDocuments.remove(path) }
            },
            onOpenReport: { tabs.openReport(path, in: scope) },
            onOpenSource: {},
            onLink: { tabs.openLinkedFile($0, in: scope) },
            onPresented: gate.revision.map { revision in { decision.markReviewDocumentViewed(path, revision: revision) } },
            artifacts: artifacts)
        .id("\(path)|\(gate.revision ?? "")|\(document.digest ?? "")")
    }

    private func openInTab(_ path: String) {
        if path == WorkspaceDocument.prototypePath { tabs.openReport(path, in: scope) } else { tabs.openFile(path, in: scope) }
    }

    // MARK: Notes and aids

    private var detail: String {
        [gate.unit.map { "Unidade \($0)" }, gate.revision.map { "Revisão \($0.prefix(10))" } ?? "Sem revisão legível"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var notes: some View {
        if let issue = gate.issue {
            Label(issue, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
        }
        if gate.approvalStarted {
            Text("O envio da aprovação foi iniciado. Confira a auditoria e atualize o andamento antes de decidir novamente.")
                .accessibilityIdentifier("construction-approval-started")
            HStack {
                Button("Abrir auditoria") { tabs.openFile("aidlc-docs/audit.md", in: scope) }
                if gate.isConstructionPlan, let path = gate.document { revealPlan(path) }
            }
        } else if decision.sentReview, gate.visual?.approved != true {
            Text("Aprovação registrada no app. Aguardando confirmação na auditoria do AI-DLC.")
        } else if gate.isConstructionPlan {
            if item.boundary?.mode == .ready {
                Text("Abra o plano desta unidade para revisar. A autorização abre a sessão do agente. A implementação depende da sua aprovação do plano.")
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let path = gate.document { revealPlan(path) }
        }
        if !gate.isKnown {
            Text("Esta versão do app não conhece a etapa \(gate.kind). Confira o documento e use a consulta para orientar o agente.")
                .foregroundStyle(AppTypography.secondaryText)
        }
        if documents.isEmpty {
            Button("Abrir estado do AI-DLC") { tabs.openFile(WorkspaceDocument.workflowStatePath, in: scope) }
                .buttonStyle(.link)
        }
        if let error = decision.error {
            Label(error, systemImage: "exclamationmark.circle").textSelection(.enabled)
        }
        if let answer = session.latestAnswer, !answer.isEmpty {
            DisclosureGroup("Última resposta do agente", isExpanded: $showingAnswer) {
                ScrollView {
                    ChatMarkdownView(source: answer, dark: colorScheme == .dark, hideHTMLComments: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
        }
    }

    private func revealPlan(_ path: String) -> some View {
        Button("Mostrar plano no Finder") {
            let root = URL(fileURLWithPath: project.path, isDirectory: true)
            NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(path)])
        }
        .buttonStyle(.link)
        .help("Abra o arquivo de plano para editar. Em seguida, atualize o andamento para revisar a nova versão.")
    }

    @ViewBuilder private var aids: some View {
        conference()
            .padding(.horizontal, 14)
        if let scope = item.planReviewScope {
            Divider()
            ConstructionPlanReviewPane(model: planReview, scope: scope, reviewerReady: reviewerReady,
                                       approvalStarted: gate.approvalStarted, onConfigure: onConfigure,
                                       onApplied: refresh)
                .frame(maxHeight: 300)
        }
    }

    /// Reconnection and the transcript of the workflow session. Decisions stay
    /// in the decision bar, so the transcript is shown without a composer.
    private var sessionControls: some View {
        HStack(spacing: 8) {
            Spacer()
            if !showingConversation {
                if session.isRecovering || session.status == .opening {
                    ProgressView(session.activityLabel ?? "Retomando conversa…").controlSize(.small)
                } else if session.status == .closed {
                    if session.canReconnect {
                        Button(session.transcript.resumeID == nil ? "Reconectar" : "Retomar") { session.reconnect() }
                            .buttonStyle(.link)
                    }
                    if session.offersNewConversation, let continueInNewConversation {
                        Button("Continuar em nova conversa", action: continueInNewConversation).buttonStyle(.link)
                    }
                }
            }
            Button(showingConversation ? "Voltar à revisão"
                   : constructionSession ? "Ver conversa de execução" : "Ver conversa do AI-DLC") { showingConversation.toggle() }
                .buttonStyle(.link)
                .accessibilityIdentifier("process-review-conversation")
        }
        .font(AppTypography.detail)
        .padding(.horizontal, 10)
    }
}
