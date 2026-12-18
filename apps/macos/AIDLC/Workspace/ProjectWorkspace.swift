import AppKit
import SwiftUI

struct ProjectWorkspace: View {
    @ObservedObject var model: ProjectWorkspaceModel
    @ObservedObject var session: ConversationViewModel
    @ObservedObject var tabs: WorkspaceTabs
    let availability: [SetupAgent: AgentAvailability]
    @ObservedObject var voice: ElevenVoiceSettings
    let readReplies: Bool
    let waitingForAgents: Bool
    let onVerifyAgent: () -> Void
    let onConfigure: () -> Void
    let onFreeChat: () -> Void

    @Environment(\.appearsActive) private var appearsActive
    @State private var creatingProjectSheet = false
    @State private var reviewingUpgrade = false
    @State private var renamingProject: ChatHistoryStore.Project?
    @State private var projectRemoval: ProjectRemoval?
    @AppStorage("workspace.projectSidebarWidth") private var sidebarWidth = 218.0
    @AppStorage("workspace.artifactsSidebarWidth") private var artifactsWidth = 320.0
    @State private var documentsVisible = false
    @AppStorage("workspace.inspectorTab") private var inspectorTab = WorkspaceInspectorTab.artifacts
    @State private var artifactSearchRequest: ArtifactSearchRequest?
    @State private var phasesVisible = false
    @State private var seenProjectTurn: UUID?
    /// Kept, not observed: only Situar-se redraws when the overview changes.
    @State private var overview = ProcessOverviewModel(loader: { workspace in
        try await AIDLCHelper.projectRequest(ProcessOverview.self, "overview", workspace: workspace)
    })

    private var legacyEntry: Bool { model.legacyEntry }
    private var canChangeProject: Bool { model.canChangeProject }
    private var selected: ChatHistoryStore.Project? { model.selected }
    private var selectedProfile: String { model.state.selection.profile?.rawValue ?? "" }
    private var showingFreeChat: Bool { model.state.selection.isFreeChat }
    private var projects: [ChatHistoryStore.Project] { model.projects }
    private var archivedProjects: [ChatHistoryStore.Project] { model.archivedProjects }
    private var progress: [UUID: ProjectProgress] { model.state.progress }
    private var errors: [UUID: String] { model.state.errors }
    private var loading: Set<UUID> { model.state.loading }
    private var creatingProject: Bool { model.state.creatingProject }
    private var pendingProjectFolder: URL? { model.state.pendingProjectFolder }
    private var scope: WorkspaceTabs.Scope { .init(project: selected) }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 740 {
                HStack(spacing: 0) {
                    let width = leadingWidth(in: geometry.size.width)
                    sidebar.frame(width: width)
                    WorkspaceDivider(label: "Largura da barra de projetos", width: width, direction: 1) { value in
                        sidebarWidth = leadingWidth(in: geometry.size.width, requested: value)
                    }
                    .accessibilityIdentifier("workspace-project-divider")
                    detail(width: geometry.size.width - width - WorkspacePanelLimits.divider)
                }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Menu {
                            if legacyEntry { Button("Chat livre", action: onFreeChat) }
                            ForEach(projects) { project in
                                Button { model.select(project) } label: {
                                    if selected == project {
                                        Label(project.name, systemImage: "checkmark")
                                    } else {
                                        Text(project.name)
                                    }
                                }
                            }
                            if let selected {
                                Menu("Gerenciar projeto ativo") { projectActions(selected) }
                            }
                            if !archivedProjects.isEmpty {
                                Menu("Arquivados") {
                                    ForEach(archivedProjects) { project in
                                        Menu(project.name) { projectActions(project) }
                                    }
                                }
                            }
                        } label: {
                            Label("Projetos", systemImage: "sidebar.left")
                        }
                        .disabled(!canChangeProject)
                        Spacer()
                        if !projects.isEmpty || showingFreeChat { newProject.labelStyle(.iconOnly) }
                        openFolder.labelStyle(.iconOnly)
                        if !legacyEntry { settingsMenu }
                    }
                    .padding(8)
                    Divider()
                    detail(width: geometry.size.width)
                }
            }
        }
        .sheet(isPresented: $creatingProjectSheet, onDismiss: model.clearProjectCreationError) {
            ProjectCreationSheet(model: model)
        }
        .sheet(item: $renamingProject) { project in
            ProjectRenameSheet(project: project) { try model.renameProject(project, to: $0) }
        }
        .sheet(isPresented: Binding(get: { model.importFlow != nil }, set: { if !$0 { model.closeImport() } })) {
            if let flow = model.importFlow {
                ProjectImportSheet(flow: flow, canAnalyze: model.canAnalyzeImport, openProject: model.openInspectedProject,
                                   selectMapping: { model.inspectImport(mapping: $0) }, analyze: model.analyzeImport,
                                   changeBranch: model.setImportBranchCreation, renameBranch: model.setImportBranch,
                                   confirmDirtyBranch: model.acknowledgeImportWorkingTree, recheck: model.recheckImport,
                                   revisePending: model.reviseImport, apply: model.applyImport, close: model.closeImport)
            }
        }
        .sheet(isPresented: $reviewingUpgrade) {
            if let project = selected, let plan = model.state.upgrades[project.id] {
                ProjectUpgradeSheet(plan: plan, busy: model.state.upgradeBusy.contains(project.id),
                                    status: model.state.upgradeMessages[project.id],
                                    analysis: model.state.upgradeReports[project.id],
                                    canAnalyze: availability[.codex]?.state == .ready,
                                    onPreserveSkill: { skill in Task { await model.inspectUpgrade(project, preserving: skill) } },
                                    onAnalyze: { Task { await model.analyzeUpgrade(project) } },
                                    onRefresh: { Task { await model.inspectUpgrade(project) } },
                                    onApply: { request in
                    Task {
                        await model.applyUpgrade(request, project: project)
                        if model.state.upgrades[project.id] == nil { reviewingUpgrade = false }
                    }
                }, onClose: { reviewingUpgrade = false })
            }
        }
        .alert("Não foi possível abrir o projeto", isPresented: Binding(
            get: { model.state.registrationError != nil },
            set: { if !$0 { model.clearRegistrationError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.state.registrationError ?? "")
        }
        .alert("Não foi possível atualizar o projeto", isPresented: Binding(
            get: { model.state.projectManagementError != nil },
            set: { if !$0 { model.clearProjectManagementError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.state.projectManagementError ?? "")
        }
        .alert(projectRemoval?.title ?? "", isPresented: Binding(
            get: { projectRemoval != nil },
            set: { if !$0 { projectRemoval = nil } }
        ), presenting: projectRemoval) { removal in
            Button("Cancelar", role: .cancel) {}
            Button(removal.actionTitle, role: .destructive) {
                if removal.trash {
                    Task { await model.trashProject(removal.project) }
                } else {
                    model.changeProjectVisibility(removal.project, to: .removed)
                }
            }
        } message: { removal in
            Text(removal.message)
        }
        .onChange(of: selected?.id) { _ in artifactSearchRequest = nil }
        .task(id: selected.map { "\($0.id)|\($0.path)|\(legacyEntry)" }) {
            if let selected, !legacyEntry { overview.show(project: selected.id, workspace: selected.path) }
        }
        .onChange(of: session.completedTurn?.id) { _ in overview.reload() }
        .onChange(of: selected.map { model.state.documentRevisions[$0.id, default: 0] }) { _ in overview.reload() }
        .onChange(of: overviewConditions) { overview.update($0) }
        .onChange(of: documentsVisible) { visible in
            if !visible { artifactSearchRequest = nil }
        }
    }

    private var openFolder: some View {
        Button(action: chooseFolder) {
            Label("Abrir pasta existente", systemImage: "folder")
        }
        .disabled(!canChangeProject)
        .help("Adicionar uma pasta de projeto")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.prompt = "Selecionar pasta"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["AIDLC_TEST_OPEN_PANEL_DIRECTORY"] {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            DispatchQueue.main.async { model.chooseImport(.success(folder)) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private var newProject: some View {
        Button(action: requestProject) {
            Label(createProjectTitle, systemImage: "folder.badge.plus")
        }
        .disabled(!canChangeProject)
        .help("Preparar um projeto na pasta sugerida")
    }

    private var createProjectTitle: String {
        if legacyEntry && pendingProjectFolder != nil { return "Tentar novamente" }
        return projects.isEmpty ? (legacyEntry ? "Criar meu primeiro projeto" : "Iniciar projeto") : "Novo projeto"
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("Projetos").font(AppTypography.itemTitle)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if !projects.isEmpty || showingFreeChat { newProject.labelStyle(.iconOnly) }
                openFolder.labelStyle(.iconOnly)
            }
            .controlSize(.small)
            List {
                ForEach(projects) { project in
                    HStack(spacing: 2) {
                        projectSelectionButton(project)
                        projectActionMenu(project)
                    }
                    .contextMenu { projectActions(project) }
                    .modifier(ProjectListRow())
                }
                if !archivedProjects.isEmpty {
                    DisclosureGroup("Arquivados (\(archivedProjects.count))") {
                        ForEach(archivedProjects) { project in
                            HStack {
                                Label(project.name, systemImage: "archivebox").lineLimit(1)
                                Spacer(minLength: 0)
                                projectActionMenu(project)
                            }
                            .contextMenu { projectActions(project) }
                            .help(project.path)
                        }
                    }
                    .font(AppTypography.label)
                    .modifier(ProjectListRow())
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            if model.state.movingProjectFolder {
                ProgressView("Movendo pasta para a Lixeira…").controlSize(.small)
            }
            Divider()
            if legacyEntry {
                Button(action: onFreeChat) {
                    Label("Chat livre", systemImage: "bubble.left").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .font(AppTypography.label)
                .disabled(!canChangeProject)
            } else {
                settingsMenu
            }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func projectSelectionButton(_ project: ChatHistoryStore.Project) -> some View {
        let active = selected?.id == project.id
        return Button { model.select(project) } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(project.name, systemImage: "folder")
                        .font(AppTypography.label).lineLimit(1)
                    if errors[project.id] != nil && progress[project.id] == nil {
                        Text("Pasta indisponível").font(AppTypography.metadata)
                            .foregroundStyle(AppTypography.secondaryText)
                    } else if loading.contains(project.id) && progress[project.id] == nil {
                        Text("Verificando projeto…").font(AppTypography.metadata)
                            .foregroundStyle(AppTypography.secondaryText)
                    } else if let item = progress[project.id] {
                        Text(item.title).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark").font(AppTypography.metadata)
                    .opacity(active ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WorkspaceButtonStyle(selected: active))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? "Projeto ativo" : "")
        .accessibilityIdentifier("project-\(project.id.uuidString)")
        .disabled(!canChangeProject)
        .help(project.path)
    }

    private func projectActionMenu(_ project: ChatHistoryStore.Project) -> some View {
        Menu { projectActions(project) } label: {
            Label("Opções de \(project.name)", systemImage: "ellipsis")
                .labelStyle(.iconOnly).frame(width: 18, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("Opções de \(project.name)")
        .accessibilityIdentifier("project-actions-\(project.id.uuidString)")
        .help("Opções de \(project.name)")
        .disabled(model.state.movingProjectFolder)
    }

    @ViewBuilder
    private func projectActions(_ project: ChatHistoryStore.Project) -> some View {
        Button("Renomear projeto…") { renamingProject = project }
        if project.visibility == .archived {
            Button("Restaurar projeto") { model.changeProjectVisibility(project, to: .active) }
        } else {
            Button("Arquivar projeto") { model.changeProjectVisibility(project, to: .archived) }
        }
        Divider()
        Button("Remover da lista…") { projectRemoval = ProjectRemoval(project: project, trash: false) }
        Button("Mover pasta para a Lixeira…", role: .destructive) {
            projectRemoval = ProjectRemoval(project: project, trash: true)
        }
    }

    private struct ProjectRemoval {
        let project: ChatHistoryStore.Project
        let trash: Bool

        var title: String { trash ? "Mover pasta e arquivos para a Lixeira?" : "Remover projeto da lista?" }
        var actionTitle: String { trash ? "Mover pasta para a Lixeira" : "Remover da lista" }
        var message: String {
            if trash { return "A pasta de “\(project.name)” e todo o conteúdo serão movidos para a Lixeira.\n\n\(project.path)" }
            return "Os arquivos de “\(project.name)” continuam na pasta atual. Abra a pasta novamente para voltar a ver o projeto e seu histórico."
        }
    }

    private struct ProjectListRow: ViewModifier {
        func body(content: Content) -> some View {
            content
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    private var settingsMenu: some View {
        Menu {
            Button("Ajustes de conexão e voz", action: onConfigure)
            Button("Chat livre", action: onFreeChat).disabled(!canChangeProject)
        } label: { Label("Ajustes", systemImage: "gearshape") }
        .font(AppTypography.label)
    }

    private func requestProject() {
        if legacyEntry {
            Task { await model.createProject() }
        } else {
            creatingProjectSheet = true
        }
    }

    private func leadingWidth(in width: Double, requested: Double? = nil) -> Double {
        let trailingMinimum = WorkspacePanelLimits.right.lowerBound + WorkspacePanelLimits.divider
        let minimumForBoth = WorkspacePanelLimits.left.lowerBound + WorkspacePanelLimits.divider
            + WorkspacePanelLimits.contentMinimum + trailingMinimum
        let reserve = documentsVisible && selected != nil && width >= minimumForBoth ? trailingMinimum : 0
        return WorkspacePanelLimits.width(requested ?? sidebarWidth, in: WorkspacePanelLimits.left,
                                          available: width - WorkspacePanelLimits.contentMinimum - WorkspacePanelLimits.divider - reserve)
    }

    private func rightWidth(in width: Double, requested: Double? = nil) -> Double {
        WorkspacePanelLimits.width(requested ?? artifactsWidth, in: WorkspacePanelLimits.right,
                                   available: width - WorkspacePanelLimits.contentMinimum - WorkspacePanelLimits.divider)
    }

    @ViewBuilder
    private func detail(width: Double) -> some View {
        let compact = width < WorkspacePanelLimits.contentMinimum + WorkspacePanelLimits.right.lowerBound + WorkspacePanelLimits.divider
        let active = tabs.active(in: scope)
        let showsMain = active.id == .main && (!compact || !documentsVisible || selected == nil)
        let rail = railPhases
        let panelSpace = documentsVisible && selected != nil ? rightWidth(in: width) + WorkspacePanelLimits.divider : 0
        let showsRail = !rail.isEmpty && !compact && width - panelSpace - Self.railWidth >= WorkspacePanelLimits.contentMinimum
        VStack(spacing: 0) {
            if let selected {
                projectHeader(selected, compact: compact)
                Divider()
            }
            if !compact || !documentsVisible || selected == nil {
                HStack(spacing: 0) {
                    WorkspaceTabBar(tabs: tabs, scope: scope, availability: availability,
                                    mainTitle: selected != nil ? "AI-DLC" : (showingFreeChat ? "Chat livre" : "Início"),
                                    mainSymbol: selected != nil || showingFreeChat ? "bubble.left" : "house") { agent in
                        guard availability[agent]?.state == .ready else { return }
                        model.openChat(agent: agent)
                    }
                    if let selected {
                        if !rail.isEmpty && !showsRail {
                            StageRailMenu(phases: rail)
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .padding(.horizontal, 6)
                        }
                        ProjectConversationMenu(read: model.projectConversations, select: model.showSavedConversation)
                            .disabled(session.status == .waiting)
                            .id(selected.id)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }
            HStack(spacing: 0) {
                if showsRail {
                    StageRail(phases: rail)
                        .frame(width: Self.railWidth)
                        .background(Color(nsColor: .windowBackgroundColor))
                    Divider()
                }
                if !compact || !documentsVisible || selected == nil {
                    tabContent(compact: compact)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if documentsVisible, let selected {
                    let panelWidth = rightWidth(in: width)
                    if !compact {
                        WorkspaceDivider(label: "Largura do painel de artefatos", width: panelWidth, direction: -1) {
                            artifactsWidth = rightWidth(in: width, requested: $0)
                        }
                        .accessibilityIdentifier("workspace-artifacts-divider")
                    }
                    WorkspaceInspector(tab: legacyEntry ? .constant(.artifacts) : $inspectorTab,
                                       consultation: model.consultationConversation,
                                       requested: model.consultationRequested, readReplies: readReplies, voice: voice,
                                       waitingForAgents: waitingForAgents, ask: model.askConsultation,
                                       onConfigure: onConfigure, preparing: preparing(selected),
                                       executing: follows(selected, item: progress[selected.id]),
                                       useInRequest: reviewing(selected) ? { model.reviewComments.appendExtra($0) } : nil) {
                        ProjectDocumentsPane(project: selected, artifacts: progress[selected.id]?.artifacts ?? [],
                                             revision: model.state.documentRevisions[selected.id, default: 0],
                                             activeDocumentPath: active.documentPath,
                                             treeState: model.fileTree, searchRequest: $artifactSearchRequest, openFile: { path, fixed in
                            tabs.openFile(path, in: .project(selected.id), fixed: fixed)
                            if compact { documentsVisible = false }
                        }, openReport: { path in
                            tabs.openReport(path, in: .project(selected.id))
                            if compact { documentsVisible = false }
                        }, close: { documentsVisible = false })
                        .id(selected.id)
                    } preparation: {
                        let item = progress[selected.id]
                        ProjectPreparationPanel(project: selected, vision: item?.vision == true,
                                                environment: item?.environment == true,
                                                refresh: "\(String(describing: session.completedTurn?.id))|\(model.state.documentRevisions[selected.id, default: 0])") { path in
                            tabs.openFile(path, in: .project(selected.id))
                            if compact { documentsVisible = false }
                        }
                        .id(selected.id)
                    } execution: {
                        executionPanel(selected)
                    }
                    .frame(width: compact ? nil : panelWidth)
                }
            }
        }
        .focusedSceneValue(\.workspaceMenu, workspaceMenu(compact: compact))
        .onAppear {
            if showsMain { seenProjectTurn = session.completedTurn?.id }
        }
        .onChange(of: showsMain) { visible in
            if visible { seenProjectTurn = session.completedTurn?.id }
        }
        .onChange(of: session.completedTurn?.id) { id in
            if showsMain { seenProjectTurn = id }
            else if let turn = session.completedTurn, !turn.failed, !turn.cancelled {
                announceProjectActivity("A resposta do AI-DLC está pronta.")
            }
        }
        .onChange(of: session.permissions.first?.id) { _ in
            if !showsMain, let request = session.permissions.first {
                announceProjectActivity("Permissão solicitada: \(request.toolCall.title ?? "ação do agente")", priority: .high)
            }
        }
    }

    /// The overview polls only while a Construction turn of the visible project runs.
    private var overviewConditions: ProcessOverviewModel.Conditions {
        guard let selected, !legacyEntry else { return .init() }
        return .init(turnRunning: session.status == .waiting && session.target?.project?.project.id == selected.id,
                     construction: progress[selected.id]?.phase == "construction", visible: true)
    }

    /// The values the mode policy reads for Situar-se. A pending stop is
    /// kept so the policy never orients past it.
    private func orientSituation(_ project: ChatHistoryStore.Project, item: ProjectProgress?) -> ProcessSituation {
        var situation = ProcessSituation(phase: item.flatMap { ProcessSituation.Phase(rawValue: $0.phase) } ?? .unknown)
        if let upgrade = model.state.upgrades[project.id] {
            situation.upgradePending = true
            situation.upgradeSupported = upgrade.kind != .future
        }
        let ownSession = session.target?.project?.project.id == project.id
        situation.turnRunning = ownSession && session.status == .waiting
        situation.sessionReady = ownSession && session.status == .ready
        situation.sending = loading.contains(project.id)
        guard let item else { return situation }
        let issue = item.journey?.issue != nil
        situation.progressDiverged = issue && item.journey?.reconcileRevision != nil
        situation.progressPending = issue && item.journey?.reconcileRevision == nil
        situation.progressUnreadable = item.nextAction == .inspect
        situation.closed = item.boundary?.mode == .closed
        situation.inceptionReady = item.boundary?.mode == .ready && item.phase == "inception"
        if let gate = item.decision {
            situation.stop = .approval(kind: gate.kind, offersStories: false, needsConstructionSession: false)
        }
        return situation
    }

    /// Situar-se for the visible project. Lifecycle actions go through the
    /// same model calls, confirmations, and receipts as before.
    private func orientStage<Notes: View>(_ project: ChatHistoryStore.Project, item: ProjectProgress?,
                                          @ViewBuilder notes: @escaping () -> Notes) -> some View {
        let decision = ProcessModePolicy.decide(orientSituation(project, item: item))
        return ProjectOrientStage(
            project: project, item: item, decision: decision, phases: railPhases, overview: overview, session: session,
            conversationAvailable: item?.journey != nil && session.target?.project?.project.id == project.id,
            tabs: tabs, readReplies: readReplies, voice: voice, waitingForAgents: waitingForAgents, onConfigure: onConfigure,
            continueInNewConversation: replaceConversationAction(for: session),
            perform: { performOrient($0, project: project) },
            acceptProgress: { revision in Task { await model.acceptProgress(revision: revision, project: project) } },
            notes: notes)
    }

    private func performOrient(_ id: ProcessAction.ID, project: ChatHistoryStore.Project) {
        switch id {
        case .reviewUpgrade: reviewingUpgrade = true
        case .refreshProgress: Task { await model.refresh(project, repeatIfLoading: true) }
        case .inspectProgress, .resumeStage: model.performNextAction(in: session)
        case .openHandoff: tabs.openFile("aidlc-docs/handoff.md", in: .project(project.id))
        case .reopen: Task { await model.decideLifecycle(.reopen, project: project) }
        case .exitWithArtifacts: Task { await model.decideLifecycle(.exit, project: project) }
        case .authorizeConstruction: Task { await model.decideLifecycle(.authorize, project: project) }
        default: break
        }
    }

    @ViewBuilder private func boundaryNote(_ item: ProjectProgress) -> some View {
        if let boundary = item.boundary {
            Text([item.boundary?.mode == .closed ? boundary.stage : nil, "Revisão \(boundary.revision.prefix(10))"]
                .compactMap { $0 }.joined(separator: " · "))
                .font(AppTypography.metadata)
                .foregroundStyle(.secondary)
        }
        if item.boundary?.mode == .closed {
            Text("O resumo da entrega reúne os artefatos revisados e o ponto de retomada do projeto.")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
        } else {
            Text("Revise os artefatos do projeto e escolha encerrar aqui ou autorizar a implementação.")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
        }
    }

    private func upgradeNotes(_ upgrade: ProjectUpgrade) -> some View {
        Label(upgrade.issue ?? (upgrade.kind == .future ? "Este projeto precisa de uma versão mais recente do aplicativo."
                                : upgrade.kind == .recovery ? "Há uma atualização pronta para retomar."
                                : "Confira as alterações antes de continuar o AI-DLC."),
              systemImage: "arrow.trianglehead.clockwise")
            .font(AppTypography.detail)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Conversar during Preparação: the agent works in the center, so the
    /// side panel shows the documents it prepares.
    /// A stop other than questions waits in Revisar for this project.
    private func reviewing(_ project: ChatHistoryStore.Project) -> Bool {
        guard !legacyEntry, let item = progress[project.id], let gate = item.decision, gate.kind != WorkflowGateCatalog.questions,
              !gate.isConstructionPlan, item.journey?.issue == nil, !follows(project, item: item) else { return false }
        return model.reviewComments.key == ReviewComments.key(project: project.id.uuidString, kind: gate.kind, unit: gate.unit)
    }

    /// Acompanhar applies during Construction and Operations without a stop
    /// that waits for the person. A stop sent while the agent works stays here.
    private func follows(_ project: ChatHistoryStore.Project, item: ProjectProgress?) -> Bool {
        guard !legacyEntry, let item, item.installed, item.journey?.issue == nil, !item.unresolvedConstructionReview,
              item.boundary?.mode != .closed, item.phase == "construction" || item.phase == "operations",
              model.state.upgrades[project.id] == nil, item.nextAction != .inspect else { return false }
        let ownSession = session.target?.project?.project.id == project.id
        return item.decision == nil || ownSession && session.status == .waiting
    }

    private func followDecision(_ project: ChatHistoryStore.Project, item: ProjectProgress) -> ProcessModeDecision {
        var situation = orientSituation(project, item: item)
        situation.stop = nil
        situation.constructionSessionNeeded = item.boundary?.mode == .ready
        situation.operationsComplete = item.boundary?.mode == .construction && item.phaseOutcomes?["operations"] == "complete"
        return ProcessModePolicy.decide(situation)
    }

    /// Acompanhar for the visible project.
    private func followStage(_ project: ChatHistoryStore.Project, item: ProjectProgress) -> some View {
        ProjectFollowStage(project: project, item: item, decision: followDecision(project, item: item), overview: overview,
                           session: session, tabs: tabs, showExecution: {
            inspectorTab = .agent
            documentsVisible = true
        }, perform: { action in
            switch action {
            case .stopTurn: session.cancelTurn()
            case .resumeConstruction: model.performNextAction(in: session)
            case .authorizeSession: Task { await model.decideLifecycle(.authorize, project: project) }
            case .exitWithArtifacts: Task { await model.decideLifecycle(.exit, project: project) }
            default: break
            }
        }) {
            if let error = errors[project.id] {
                Label(error, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
            }
            // The transcript lives in the side panel; with the panel elsewhere, the last answer opens here.
            LatestAgentAnswer(answer: session.target?.project?.project.id == project.id ? session.latestAnswer : nil,
                              expanded: !documentsVisible || inspectorTab != .agent)
        }
    }

    /// The execution session in the side panel during Acompanhar.
    @ViewBuilder private func executionPanel(_ project: ChatHistoryStore.Project) -> some View {
        if session.target?.project?.project.id == project.id {
            ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                  waitingForAgents: waitingForAgents,
                                  openArtifact: { tabs.openFile($0, in: .project(project.id)) },
                                  openDocumentLink: { tabs.openLinkedFile($0, in: .project(project.id)) }, showsNewConversation: false,
                                  continueInNewConversation: replaceConversationAction(for: session), onConfigure: onConfigure)
        } else {
            Text("A sessão de execução abre quando você autoriza ou retoma a Construction.")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .multilineTextAlignment(.center)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func preparing(_ project: ChatHistoryStore.Project) -> Bool {
        guard !legacyEntry, let journey = progress[project.id]?.journey else { return false }
        return journey.issue == nil && journey.step == "preparation"
    }

    private func workspaceMenu(compact: Bool) -> WorkspaceMenuActions? {
        guard !creatingProjectSheet, renamingProject == nil, projectRemoval == nil, model.importFlow == nil,
              model.state.registrationError == nil, model.state.projectManagementError == nil else { return nil }
        let canSearch = selected.map { progress[$0.id]?.artifacts?.isEmpty == false } ?? false
        return WorkspaceMenuActions(
            showMainTab: {
                showMainTab(compact: compact)
            },
            canToggleArtifacts: selected != nil,
            toggleArtifacts: { showInspector(.artifacts) },
            canShowAgent: selected != nil && !legacyEntry,
            showAgent: { showInspector(.agent) },
            canSearchArtifacts: canSearch,
            searchArtifacts: {
                guard let selected, progress[selected.id]?.artifacts?.isEmpty == false else { return }
                model.fileTree.browse(false, project: selected.id)
                inspectorTab = .artifacts
                documentsVisible = true
                artifactSearchRequest = ArtifactSearchRequest(projectID: selected.id)
            },
            canMoveTab: tabs.tabs(in: scope).count > 1,
            moveTab: { offset in
                if compact { documentsVisible = false }
                tabs.moveSelection(by: offset, in: scope)
            },
            openBrowser: {
                if compact { documentsVisible = false }
                tabs.openBrowser(in: scope)
            }
        )
    }

    private static let railWidth = 210.0

    private var railPhases: [ProcessRailPhase] {
        guard let selected, !legacyEntry, let item = progress[selected.id], let stages = item.stages else { return [] }
        let running = session.status == .waiting && session.target?.project?.project.id == selected.id
        return ProcessRail.phases(stages, stopOpen: item.gate != nil, turnRunning: running)
    }

    /// Shows the side panel at a tab, or hides it when that tab is already shown.
    private func showInspector(_ tab: WorkspaceInspectorTab) {
        guard selected != nil else { return }
        if documentsVisible && (inspectorTab == tab || legacyEntry) {
            documentsVisible = false
        } else {
            if !legacyEntry { inspectorTab = tab }
            documentsVisible = true
        }
    }

    private func showMainTab(compact: Bool) {
        if compact { documentsVisible = false }
        tabs.select(.main, in: scope)
    }

    @ViewBuilder
    private func tabContent(compact: Bool) -> some View {
        let tab = tabs.active(in: scope)
        Group {
            switch tab.content {
            case .main:
                if let selected {
                    if let upgrade = model.state.upgrades[selected.id], !legacyEntry {
                        orientStage(selected, item: progress[selected.id]) { upgradeNotes(upgrade) }
                    } else if let upgrade = model.state.upgrades[selected.id] {
                        upgradePanel(upgrade)
                    } else if let item = progress[selected.id], item.boundary?.mode == .closed, !legacyEntry, !session.showingSavedConversation {
                        orientStage(selected, item: item) { boundaryNote(item) }
                    } else if let agent = session.target?.project?.project.id == selected.id ? session.agent : model.projectAgent {
                        projectFlow(selected, agent: agent, conversation: session)
                    } else if progress[selected.id]?.installed == true {
                        ContentUnavailableAgent(title: "Escolha um agente para o AI-DLC", onConfigure: onConfigure)
                    } else {
                        projectIntro(selected)
                    }
                } else if model.state.projectsLoaded && !showingFreeChat {
                    firstProject
                } else if model.state.projectsLoaded {
                    if model.activeFreeAgent != nil {
                        ConversationWorkspace(readReplies: readReplies, session: session, voice: voice,
                                              waitingForAgents: waitingForAgents, showsNewConversation: legacyEntry,
                                              onConfigure: onConfigure)
                    } else {
                        ContentUnavailableAgent(onConfigure: onConfigure)
                    }
                } else {
                    ProgressView("Abrindo projeto…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .assistant(let agent, let conversation):
                if let selected, let upgrade = model.state.upgrades[selected.id] {
                    upgradePanel(upgrade)
                } else if let selected, let item = progress[selected.id], item.boundary?.mode == .closed, !legacyEntry, !conversation.showingSavedConversation {
                    lifecyclePanel(selected, item: item)
                } else if let selected {
                    projectFlow(selected, agent: agent, conversation: conversation)
                } else {
                    ConversationWorkspace(readReplies: readReplies, session: conversation, voice: voice,
                                          waitingForAgents: waitingForAgents, showsNewConversation: false, onConfigure: onConfigure)
                }
            case .file(let document):
                if document.path == WorkspaceDocument.workflowStatePath,
                   let selected, let item = progress[selected.id], item.awaitsFirstQuestionsDocument {
                    pendingWorkflowState(item)
                } else if let selected {
                    ProjectDocumentReader(project: selected, document: document,
                                          revision: model.state.documentRevisions[selected.id, default: 0],
                                          onMode: { mode in
                        tabs.setFileMode(mode, path: document.path, in: .project(selected.id))
                    }, onOpenReport: {
                        tabs.openReport(document.path, in: .project(selected.id))
                    }, onOpenSource: {}, onLink: {
                        tabs.openLinkedFile($0, in: .project(selected.id))
                    }, onPresented: reviewPresentation(document.path, project: selected),
                                          artifacts: reviewArtifacts(document.path, project: selected))
                    .id(reviewDocumentIdentity(document.path, project: selected))
                }
            case .website(let browser):
                WorkspaceBrowser(model: browser)
            case .report(let path):
                if let selected {
                    ProjectDocumentReader(project: selected, document: WorkspaceDocument(path: path), inBrowser: true,
                                          revision: model.state.documentRevisions[selected.id, default: 0],
                                          onMode: { _ in }, onOpenReport: {}, onOpenSource: {
                        let scope = WorkspaceTabs.Scope.project(selected.id)
                        tabs.openFile(path, in: scope)
                        tabs.setFileMode(.source, path: path, in: scope)
                    }, onLink: { tabs.openLinkedFile($0, in: .project(selected.id)) },
                                          onPresented: reviewPresentation(path, project: selected),
                                          artifacts: reviewArtifacts(path, project: selected))
                    .id(reviewDocumentIdentity(path, project: selected))
                }
            }
        }
        .id(SurfaceIdentity(scope: scope, tab: tab.id))
    }

    private func pendingWorkflowState(_ item: ProjectProgress) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Estado do AI-DLC", systemImage: "list.bullet.clipboard")
                .font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("workflow-pending-state")
            Text([item.title, item.stage, item.workspaceStatus].compactMap { $0 }.joined(separator: " · "))
                .font(AppTypography.label)
            Text("O documento de estado será publicado quando as primeiras perguntas estiverem prontas.")
                .font(AppTypography.body)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 480, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct SurfaceIdentity: Hashable {
        let scope: WorkspaceTabs.Scope
        let tab: WorkspaceTabs.ID
    }

    private func reviewPresentation(_ path: String, project: ChatHistoryStore.Project) -> (() -> Void)? {
        guard let item = progress[project.id], let gate = item.decision, gate.reviewPaths.contains(path),
              let revision = gate.revision, !gate.isConstructionPlan || item.gateDocumentDigest != nil else { return nil }
        return {
            guard selected?.id == project.id, progress[project.id]?.gateRevision == revision else { return }
            if gate.isConstructionPlan && progress[project.id]?.gateDocumentDigest != item.gateDocumentDigest { return }
            model.decision?.markReviewDocumentViewed(path, revision: revision)
        }
    }

    private func reviewDocumentIdentity(_ path: String, project: ChatHistoryStore.Project) -> String? {
        guard let item = progress[project.id] else { return nil }
        if item.decision?.isConstructionPlan == true, item.gateDocument == path { return item.gateRevision }
        return item.visualReview?.revision
    }

    private func reviewArtifacts(_ path: String, project: ChatHistoryStore.Project) -> [String: String]? {
        guard let item = progress[project.id] else { return nil }
        if item.decision?.isConstructionPlan == true, item.gateDocument == path, let digest = item.gateDocumentDigest {
            return [path: digest]
        }
        guard let review = item.visualReview, review.paths.contains(path) else { return nil }
        return review.files
    }

    @ViewBuilder private func projectFlow(_ project: ChatHistoryStore.Project, agent: SetupAgent,
                                          conversation: ConversationViewModel) -> some View {
        let replacement = replaceConversationAction(for: conversation)
        if let item = progress[project.id], item.installed, item.boundary?.mode != .closed,
           let profile = ProjectProfile(rawValue: selectedProfile),
           profile != .execution || item.journey != nil || (item.vision && item.environment) {
            let coordinator = legacyEntry || conversation === session
            if coordinator, !legacyEntry, profile == .execution, item.journey?.issue == nil, session.status != .waiting,
               let decision = model.decision, let gate = item.decision {
                if gate.kind == WorkflowGateCatalog.questions {
                    answerStage(project, item: item, gate: gate, decision: decision)
                } else {
                    reviewStage(project, item: item, gate: gate, decision: decision)
                }
            } else if coordinator, !legacyEntry, item.boundary?.mode == .ready, item.phase == "inception" {
                orientStage(project, item: item) {
                    boundaryNote(item)
                    reviewPanel(project, item: item)
                }
            } else if coordinator, !legacyEntry, item.boundary?.mode == .ready, follows(project, item: item) {
                followStage(project, item: item)
            } else if !legacyEntry, !conversation.showingSavedConversation,
                      !conversation.offersNewConversation, !conversation.isRecovering,
                      let status = availability[agent]?.state, status != .ready {
                VStack(spacing: 12) {
                    Text("\(agent.name) indisponível").font(AppTypography.sectionTitle)
                    Text("Verifique o agente para continuar o projeto. Os artefatos já estão disponíveis.")
                    Button("Verificar agente do projeto novamente", action: onVerifyAgent).buttonStyle(.borderedProminent)
                    Button("Configurar agente", action: onConfigure)
                }
                .multilineTextAlignment(.center).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if conversation.target?.agent != agent || conversation.target?.project?.project.id != project.id {
                ProgressView("Verificando projeto…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if coordinator, !legacyEntry, ProcessModePolicy.decide(orientSituation(project, item: item)).mode == .orient {
                orientStage(project, item: item) {
                    if let issue = item.journey?.issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .font(AppTypography.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Between stages, the last answer says where the agent stopped.
                    LatestAgentAnswer(answer: session.latestAnswer, expanded: item.journey?.issue == nil)
                }
            } else if coordinator, follows(project, item: item) {
                followStage(project, item: item)
            } else {
                VStack(spacing: 0) {
                    if coordinator, !legacyEntry { reviewPanel(project, item: item) }
                    if coordinator, !legacyEntry, item.unresolvedConstructionReview {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Identifique a revisão de Construction", systemImage: "doc.text.magnifyingglass")
                                .font(AppTypography.label)
                            constructionStateHelp(project, item: item)
                        }
                        .font(AppTypography.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.primary.opacity(0.055))
                    }
                    if coordinator, !legacyEntry, item.boundary?.mode == .construction, item.phaseOutcomes?["operations"] == "complete" {
                        Button("Encerrar com artefatos") { Task { await model.decideLifecycle(.exit, project: project) } }
                            .buttonStyle(.borderedProminent).padding(8)
                            .disabled(loading.contains(project.id) || session.status == .waiting)
                    }
                    ProjectWorkflowChat(conversation: conversation, item: item, profile: profile, legacy: legacyEntry,
                                    coordinator: coordinator, decision: model.decision, voice: voice, readReplies: readReplies,
                                    waitingForAgents: waitingForAgents,
                                    refreshing: loading.contains(project.id), hasError: errors[project.id] != nil,
                                    continueInNewConversation: replacement,
                                    onConfigure: onConfigure, openArtifact: { path in
                    let scope = WorkspaceTabs.Scope.project(project.id)
                    if path == WorkspaceDocument.prototypePath { tabs.openReport(path, in: scope) }
                    else { tabs.openFile(path, in: scope) }
                },
                                    openDocumentLink: { destination in
                    let scope = WorkspaceTabs.Scope.project(project.id)
                    if destination.path == WorkspaceDocument.prototypePath { tabs.openReport(destination.path, in: scope) }
                    else { tabs.openLinkedFile(destination, in: scope) }
                },
                                    openConsultation: coordinator && !legacyEntry ? {
                    if model.selected?.id == project.id { model.openChat(agent: agent) }
                } : nil,
                                    confirmPreparation: { revision in
                    Task { await model.confirmPreparation(revision: revision, in: conversation) }
                },
                                    acceptProgress: { revision in
                    Task { await model.acceptProgress(revision: revision, project: project) }
                },
                                    start: {
                    if legacyEntry { model.startProfile() } else { model.performNextAction(in: conversation) }
                    })
                }
            }
        } else if conversation.showingSavedConversation {
            VStack(spacing: 0) {
                if let item = progress[project.id], item.boundary?.mode == .closed {
                    lifecyclePanel(project, item: item, compact: true)
                }
                ConversationWorkspace(readReplies: readReplies, session: conversation, voice: voice,
                                      waitingForAgents: waitingForAgents, showsNewConversation: false,
                                      continueInNewConversation: replacement, onConfigure: onConfigure)
            }
        } else {
            projectIntro(project)
        }
    }

    private func replaceConversationAction(for conversation: ConversationViewModel) -> (() -> Void)? {
        guard model.canStartReplacement else { return nil }
        return { if !model.continueInNewConversation(conversation) { onConfigure() } }
    }

    /// The Responder mode for a question stop while the workflow session is idle.
    private func answerStage(_ project: ChatHistoryStore.Project, item: ProjectProgress, gate: WorkflowDecision.Gate,
                             decision: WorkflowDecision) -> some View {
        ProjectAnswerStage(project: project, item: item, gate: gate, decision: decision, session: session,
                           consultation: model.consultationConversation, tabs: tabs, readReplies: readReplies, voice: voice,
                           waitingForAgents: waitingForAgents, onConfigure: onConfigure,
                           continueInNewConversation: replaceConversationAction(for: session))
    }

    /// The Revisar mode for an approval stop while the workflow session is idle.
    private func reviewStage(_ project: ChatHistoryStore.Project, item: ProjectProgress, gate: WorkflowDecision.Gate,
                             decision: WorkflowDecision) -> some View {
        let codex = availability[.codex]
        return ProjectReviewStage(
            project: project, item: item, gate: gate, decision: decision, planReview: decision.planReview, overview: overview,
            comments: model.reviewComments, session: session,
            consultation: model.consultationConversation,
            documentRevision: model.state.documentRevisions[project.id, default: 0],
            reviewerReady: codex?.state == .ready && codex?.transport == "app-server",
            lifecycleBusy: loading.contains(project.id), tabs: tabs, readReplies: readReplies, voice: voice,
            waitingForAgents: waitingForAgents, onConfigure: onConfigure,
            continueInNewConversation: replaceConversationAction(for: session),
            decide: { action in Task { await model.decideLifecycle(action, project: project) } },
            refresh: { await model.refresh(project, repeatIfLoading: true) }
        ) {
            reviewPanel(project, item: item)
        }
    }

    @ViewBuilder private func lifecyclePanel(_ project: ChatHistoryStore.Project, item: ProjectProgress, compact: Bool = false) -> some View {
        let closed = item.boundary?.mode == .closed
        let planPending = item.decision?.isConstructionPlan == true
        let unresolved = item.unresolvedConstructionReview
        let continuing = item.phase == "construction"
        let symbol = if closed {
            "checkmark.seal"
        } else if planPending || unresolved {
            "doc.text.magnifyingglass"
        } else if continuing {
            "hammer"
        } else {
            "flag.checkered"
        }
        VStack(alignment: .leading, spacing: 16) {
            Label(closed ? "Encerrado com artefatos" : planPending ? "Plano de Construction aguarda revisão" :
                  unresolved ? "Identifique a revisão de Construction" : continuing ? "Construction em andamento" : "Inception concluída",
                  systemImage: symbol)
                .font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(closed
                 ? "O resumo da entrega reúne os artefatos revisados e o ponto de retomada do projeto."
                 : planPending ? (item.gateIssue ?? "Abra o plano desta unidade para revisar. A autorização abre a sessão do agente. A implementação depende da sua aprovação do plano.")
                 : unresolved ? "Abra o estado para conferir a etapa ou autorize a sessão para pedir orientação ao agente."
                 : continuing ? "Confira o andamento antes de autorizar a retomada da implementação."
                 : "Revise os artefatos do projeto e escolha encerrar aqui ou autorizar a implementação.")
                .font(AppTypography.body)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let boundary = item.boundary {
                Text([closed ? boundary.stage : nil, "Revisão \(boundary.revision.prefix(10))"].compactMap { $0 }.joined(separator: " · "))
                    .font(AppTypography.metadata)
                    .foregroundStyle(.secondary)
            }
            if !closed, unresolved {
                constructionStateHelp(project, item: item)
            } else if !closed, planPending {
                if let path = item.gateDocument {
                    Button("Abrir plano da unidade", systemImage: "doc.text") { tabs.openFile(path, in: .project(project.id)) }
                } else {
                    Button("Abrir estado do AI-DLC", systemImage: "doc.text") {
                        tabs.openFile(WorkspaceDocument.workflowStatePath, in: .project(project.id))
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { lifecycleActions(project, closed: closed, item: item) }
                VStack(alignment: .leading) { lifecycleActions(project, closed: closed, item: item) }
            }
            .disabled(loading.contains(project.id) || session.status == .waiting)
        }
        .padding(compact ? 12 : 24)
        .frame(maxWidth: 550, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
    }

    @ViewBuilder private func constructionStateHelp(_ project: ChatHistoryStore.Project, item: ProjectProgress) -> some View {
        if let issue = item.gateIssue {
            Text(issue).foregroundStyle(AppTypography.secondaryText)
        }
        Button("Abrir estado do AI-DLC", systemImage: "doc.text") {
            tabs.openFile(WorkspaceDocument.workflowStatePath, in: .project(project.id))
        }
        .accessibilityIdentifier("construction-review-state")
    }

    @ViewBuilder private func lifecycleActions(_ project: ChatHistoryStore.Project, closed: Bool, item: ProjectProgress) -> some View {
        if closed {
            Button("Abrir resumo da entrega", systemImage: "doc.text") {
                tabs.openFile("aidlc-docs/handoff.md", in: .project(project.id))
            }
            .buttonStyle(.borderedProminent)
            Button("Reabrir fluxo") { Task { await model.decideLifecycle(.reopen, project: project) } }
        } else {
            Button("Encerrar com artefatos") { Task { await model.decideLifecycle(.exit, project: project) } }
                .buttonStyle(.borderedProminent)
            Button(item.phase == "construction" ? "Autorizar sessão de Construction" : "Iniciar Construction") {
                Task { await model.decideLifecycle(.authorize, project: project) }
            }
            .disabled(item.decision?.isConstructionPlan == true && item.gateRevision == nil)
        }
    }

    @ViewBuilder private func reviewPanel(_ project: ChatHistoryStore.Project, item: ProjectProgress) -> some View {
        if item.phase == "inception", let revision = item.reviewRevision, item.boundary?.canBuild != true {
            let review = item.reviews?.first { $0.revision == revision }
            if review != nil || availability[.codex]?.state == .ready {
                DisclosureGroup("Conferência dos artefatos") {
                    VStack(alignment: .leading, spacing: 7) {
                        if let review, review.active {
                            ProgressView("Conferindo a revisão…").controlSize(.small)
                            Button("Cancelar conferência") { Task { await model.cancelReview(review, project: project) } }
                        } else if let review, review.status == "completed", let report = review.report {
                            ScrollView {
                                Text(report).font(AppTypography.body).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 140)
                        } else {
                            if let message = review?.message, !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                            Button(review == nil ? "Conferir artefatos" : "Repetir conferência") {
                                model.requestReview(project, retryOf: review?.attempt)
                            }
                            .disabled(availability[.codex]?.state != .ready)
                        }
                        if let previous = item.reviews?.first(where: { $0.revision != revision && $0.status == "completed" }),
                           let report = previous.report {
                            DisclosureGroup("Conferência da revisão \(previous.revision.prefix(10))") {
                                ScrollView {
                                    Text(report).font(AppTypography.detail).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 100)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(AppTypography.detail)
                .padding(10)
                .background(.primary.opacity(0.055))
            }
        }
    }

    private var firstProject: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.plus")
                .font(.largeTitle)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("Seu primeiro projeto").font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text("O app prepara a pasta e abre a conversa para você começar.")
                .font(AppTypography.body)
                .lineSpacing(AppTypography.readingLineSpacing)
                .foregroundStyle(AppTypography.secondaryText)
            if creatingProject {
                ProgressView("Preparando projeto…")
            } else {
                Button(createProjectTitle, action: requestProject)
                .buttonStyle(.borderedProminent)
                openFolder.buttonStyle(.borderless)
                if let pendingProjectFolder {
                    Text(pendingProjectFolder.path)
                        .font(AppTypography.metadata)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func projectHeader(_ project: ChatHistoryStore.Project, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(project.name).font(AppTypography.itemTitle).lineLimit(1).help(project.path)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path, isDirectory: true)])
                } label: {
                    Image(systemName: "folder")
                }
                .help("Mostrar no Finder")
                .accessibilityLabel("Mostrar no Finder")
                Button { Task { await model.refresh(project) } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading.contains(project.id))
                .help("Atualizar andamento")
                .accessibilityLabel("Atualizar andamento")
                if !legacyEntry {
                    Button(documentsVisible && compact ? "Voltar ao fluxo" : "Artefatos", systemImage: "sidebar.right") {
                        documentsVisible.toggle()
                    }
                    .help("Mostrar ou ocultar artefatos (⌥⌘2)")
                    .accessibilityIdentifier("project-documents-toggle")
                }
                if let item = progress[project.id], item.installed, legacyEntry {
                    Menu(ProjectProfile(rawValue: selectedProfile)?.title ?? "Perfil") {
                        Button("Preparação") { model.activate(.preparation) }
                        Button("Execução v1") { model.activate(.execution) }
                            .disabled(!item.vision || !item.environment)
                        Button("Verificar e restaurar recursos") { Task { await model.refresh(project, prepare: true) } }
                    }
                    .fixedSize()
                    .disabled(session.status == .waiting || loading.contains(project.id))
                }
            }
            if let item = progress[project.id] {
                if !legacyEntry {
                    Group {
                        if compact {
                            Button("Ver etapas") { phasesVisible.toggle() }
                                .buttonStyle(.link)
                                .popover(isPresented: $phasesVisible, arrowEdge: .top) {
                                    VStack(alignment: .leading, spacing: 9) { phaseSteps(item) }.padding(14)
                                }
                        } else {
                            HStack(spacing: 13) { phaseSteps(item) }
                        }
                    }
                    .font(AppTypography.label)
                }
                let activity = session.target?.project?.project.id == project.id ? backgroundActivity : nil
                let status = Text([item.title, item.stage, legacyEntry ? item.status : item.workspaceStatus].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(AppTypography.secondaryText)
                if !legacyEntry, item.boundary?.mode != .closed, activity != nil || item.decision != nil,
                   tabs.active(in: scope).id != .main || (compact && documentsVisible) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            status.fixedSize()
                            Spacer(minLength: 0)
                            projectReturnAction(activity: activity, gate: item.decision, compact: compact).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            status.fixedSize(horizontal: false, vertical: true)
                            projectReturnAction(activity: activity, gate: item.decision, compact: compact)
                        }
                    }
                    .font(AppTypography.detail)
                } else {
                    status.font(AppTypography.detail).fixedSize(horizontal: false, vertical: true)
                }
                if item.installed, item.visualSkillsAvailable != true, !legacyEntry {
                    Button("Atualizar skills do AI-DLC") { Task { await model.refresh(project, prepare: true) } }
                        .buttonStyle(.link)
                        .disabled(loading.contains(project.id) || session.status == .waiting ||
                                  tabs.assistants(in: .project(project.id)).contains { $0.1.status == .waiting })
                }
            }
            if let error = errors[project.id] ?? progress[project.id]?.resourceIssue {
                if progress[project.id] == nil { Text("Andamento indisponível").font(AppTypography.label) }
                Text(error).font(AppTypography.detail).textSelection(.enabled)
            }
            if let error = model.conversationHistoryError {
                Text(error).font(AppTypography.detail).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private func projectReturnAction(activity: (title: String, icon: String)?, gate: WorkflowDecision.Gate?, compact: Bool) -> some View {
        if let activity {
            Button { showMainTab(compact: compact) } label: {
                Label(activity.title, systemImage: activity.icon)
            }
            .buttonStyle(.link)
            .help("Voltar à conversa (⌘1)")
            .accessibilityIdentifier("workspace-active-session")
        } else if let gate {
            Button(gate.kind == "questions" ? "Voltar às perguntas" : "Voltar à revisão") {
                showMainTab(compact: compact)
            }
            .buttonStyle(.link)
            .help(gate.title)
            .accessibilityIdentifier("workspace-pending-decision")
        }
    }

    private var backgroundActivity: (title: String, icon: String)? {
        if session.stopping { return ("Interrompendo resposta…", "stop.circle") }
        if !session.permissions.isEmpty { return ("Permissão pendente", "shield") }
        switch session.status {
        case .opening: return ("Conectando agente…", "bolt.horizontal")
        case .waiting: return ("Resposta em andamento", "ellipsis.bubble")
        case .closed: return ("Sessão desconectada", "bolt.slash")
        case .ready:
            guard let turn = session.completedTurn, turn.id != seenProjectTurn else { return nil }
            if turn.failed { return ("Erro na resposta", "exclamationmark.bubble") }
            if turn.cancelled { return ("Resposta interrompida", "stop.circle") }
            return ("Resposta pronta", "bubble.left")
        }
    }

    private func announceProjectActivity(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        guard appearsActive, let selected, selected.id == session.target?.project?.project.id,
              NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: priority.rawValue])
    }

    private func phaseSteps(_ item: ProjectProgress) -> some View {
        ForEach(["preparation", "inception", "construction", "operations"], id: \.self) { phase in
            let title = phase == "preparation" ? "Preparação" : phase.capitalized
            let active = phase == item.phase && item.boundary?.mode != .closed
            let complete = (phase == "preparation" && item.vision && item.environment) || item.phaseOutcomes?[phase] == "complete"
            let skipped = item.phaseOutcomes?[phase] == "skipped"
            let symbol = active ? "largecircle.fill.circle" : skipped ? "minus.circle" : complete ? "checkmark.circle.fill" : "circle"
            let status = active ? "etapa atual" : skipped ? "pulada" : complete ? "concluída" : ""
            Label(title, systemImage: symbol)
                .foregroundStyle(active ? Color.accentColor : AppTypography.secondaryText)
                .accessibilityLabel(status.isEmpty ? title : "\(title), \(status)")
        }
    }

    private func upgradePanel(_ upgrade: ProjectUpgrade) -> some View {
        VStack(spacing: 12) {
            Label(upgrade.kind == .future ? "Este projeto precisa de uma versão mais recente" : "Atualização do projeto",
                  systemImage: "arrow.trianglehead.clockwise")
                .font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(upgrade.issue ?? (upgrade.kind == .recovery
                ? "Há uma atualização pronta para retomar."
                : "Confira as alterações antes de continuar o AI-DLC."))
                .font(AppTypography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if upgrade.kind != .future {
                Button("Revisar atualização") { reviewingUpgrade = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("project-upgrade-review")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func projectIntro(_ project: ChatHistoryStore.Project) -> some View {
        VStack(spacing: 10) {
            if let item = progress[project.id], item.installed {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.title)
                    .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text("Trabalhar neste projeto").font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(item.vision && item.environment
                     ? "A visão e o ambiente técnico estão disponíveis. Revise os documentos ou abra a execução."
                     : "Prepare a visão e o ambiente técnico do projeto.")
                    .foregroundStyle(AppTypography.secondaryText)
                    .font(AppTypography.body)
                    .lineSpacing(AppTypography.readingLineSpacing)
                if legacyEntry {
                    HStack {
                        Button("Abrir preparação") { model.activate(.preparation) }.buttonStyle(.borderedProminent)
                        if item.vision && item.environment { Button("Abrir execução v1") { model.activate(.execution) } }
                    }
                } else {
                    ProgressView("Verificando projeto…")
                }
            } else if loading.contains(project.id) {
                ProgressView("Verificando projeto…")
            } else {
                Text("Configurar AI-DLC").font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("O app adiciona as skills e as regras v1 em .aidlc-interface e .aidlc, preservando os arquivos existentes.")
                    .foregroundStyle(AppTypography.secondaryText)
                    .font(AppTypography.body)
                    .lineSpacing(AppTypography.readingLineSpacing)
                Button(progress[project.id]?.resourceIssue == nil ? "Preparar projeto" : "Atualizar recursos") {
                    Task { await model.refresh(project, prepare: true) }
                }
                    .buttonStyle(.borderedProminent)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

private struct ProjectWorkflowChat: View {
    @ObservedObject var conversation: ConversationViewModel
    let item: ProjectProgress
    let profile: ProjectProfile
    let legacy: Bool
    let coordinator: Bool
    let decision: WorkflowDecision?
    @ObservedObject var voice: ElevenVoiceSettings
    let readReplies: Bool
    let waitingForAgents: Bool
    let refreshing: Bool
    let hasError: Bool
    let continueInNewConversation: (() -> Void)?
    let onConfigure: () -> Void
    let openArtifact: (String) -> Void
    let openDocumentLink: (ProjectDocumentLink.Destination) -> Void
    let openConsultation: (() -> Void)?
    let confirmPreparation: (String) -> Void
    let acceptProgress: (String) -> Void
    let start: () -> Void
    private struct PreparationReview: Identifiable {
        let revision: String
        var id: String { revision }
    }

    @State private var preparationReview: PreparationReview?
    @State private var progressReview: PreparationReview?

    private var actionTitle: String? {
        guard coordinator else { return nil }
        if legacy {
            return conversation.transcript.messages.isEmpty && item.gate == nil
                ? (profile == .preparation ? "Começar preparação" : "Iniciar AI-DLC v1") : nil
        }
        return item.nextAction?.title
    }

    var body: some View {
        VStack(spacing: 0) {
            if coordinator, let issue = item.journey?.issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(AppTypography.detail)
                    Spacer()
                    if let revision = item.journey?.reconcileRevision {
                        Button("Conferir e aceitar o andamento atual") { progressReview = PreparationReview(revision: revision) }
                            .disabled(refreshing || conversation.status == .waiting)
                            .accessibilityIdentifier("workflow-accept-progress")
                    }
                }
                .padding(8)
            } else if coordinator, !legacy, item.journey?.step == "preparation" {
                EmptyView()
            } else if let actionTitle {
                Button(actionTitle, action: start)
                    .buttonStyle(.borderedProminent).padding(8)
                    .disabled(conversation.status != .ready || refreshing || hasError)
            } else if !coordinator && !legacy {
                Label("Consulta ao projeto", systemImage: "eye")
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                    .help("Use a aba AI-DLC para executar o fluxo e registrar decisões.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 5)
            }
            ConversationWorkspace(readReplies: readReplies, session: conversation, voice: voice,
                                  waitingForAgents: waitingForAgents, decision: decision,
                                  gate: nil,
                                  openArtifact: openArtifact, openDocumentLink: openDocumentLink,
                                  showsNewConversation: legacy, continueInNewConversation: continueInNewConversation,
                                  openConsultation: openConsultation,
                                  onConfigure: onConfigure)
                .id(conversation.target)
            if let converse {
                Divider()
                DecisionBar(actions: converse.actions, changes: .constant(""), perform: perform, sendChanges: { false })
                    .disabled(refreshing || hasError || (conversation.status != .ready && conversation.status != .waiting))
            }
        }
        .sheet(item: $progressReview) { review in
            VStack(alignment: .leading, spacing: 14) {
                Text("Aceitar o andamento atual?").font(AppTypography.label)
                Text("O arquivo de estado mudou fora de um turno confirmado. Confira a diferença. Aceitar não cria aprovações nem altera arquivos.")
                    .font(AppTypography.detail)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Confirmado").foregroundStyle(.secondary)
                        Text([item.title, item.stage, item.status].compactMap { $0 }.joined(separator: " · "))
                    }
                    GridRow {
                        Text("Atual").foregroundStyle(.secondary)
                        Text([item.journey?.observedPhase?.capitalized, item.journey?.observedStage, item.journey?.observedStatus]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                }
                .font(AppTypography.detail)
                HStack {
                    Button("Abrir estado do AI-DLC") { openArtifact(WorkspaceDocument.workflowStatePath) }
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
                    .disabled(item.journey?.reconcileRevision != review.revision || conversation.status == .waiting)
                    .accessibilityIdentifier("confirm-accept-progress")
                }
            }
            .padding(20)
            .frame(width: 460)
        }
        .sheet(item: $preparationReview) { review in
            VStack(alignment: .leading, spacing: 14) {
                Text("Iniciar Inception?").font(AppTypography.label)
                Text("Confirme a revisão atual da visão e do ambiente técnico. O agente vai preparar as perguntas de requisitos nesta conversa.")
                    .font(AppTypography.detail)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Agora não") { preparationReview = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Iniciar Inception") {
                        preparationReview = nil
                        confirmPreparation(review.revision)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(item.journey?.preparationRevision != review.revision || conversation.status == .waiting)
                    .accessibilityIdentifier("confirm-preparation-start")
                }
            }
            .padding(20)
            .frame(width: 410)
        }
    }

    /// Conversar: the conversation stays in the center with the actions of
    /// the mode policy below it, during Preparação and Inception turns.
    private var converse: ProcessModeDecision? {
        guard coordinator, !legacy, item.journey?.issue == nil else { return nil }
        let running = conversation.status == .waiting
        var situation: ProcessSituation
        if item.journey?.step == "preparation" {
            situation = ProcessSituation(phase: .preparation)
            situation.vision = item.vision
            situation.environment = item.environment
        } else if item.phase == "inception", running {
            situation = ProcessSituation(phase: .inception)
        } else {
            return nil
        }
        situation.turnRunning = running
        let decision = ProcessModePolicy.decide(situation)
        return decision.mode == .converse ? decision : nil
    }

    private func perform(_ id: ProcessAction.ID) {
        switch id {
        case .startPreparation: start()
        case .confirmPreparation:
            if let revision = item.journey?.preparationRevision { preparationReview = PreparationReview(revision: revision) }
        case .stopTurn: conversation.cancelTurn()
        default: break
        }
    }
}

private struct ProjectConversationMenu: View {
    private struct History: Identifiable {
        let id = UUID()
        var entries: [ChatHistoryStore.ProjectEntry] = []
        var error: String?
    }

    let read: () throws -> [ChatHistoryStore.ProjectEntry]
    let select: (ChatHistoryStore.ProjectEntry) -> Bool
    @State private var history: History?
    @State private var selectionError = false

    var body: some View {
        Button {
            selectionError = false
            do { history = History(entries: try read()) }
            catch { history = History(error: error.localizedDescription) }
        } label: {
            Label("Conversas", systemImage: "clock")
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .padding(.trailing, 12)
        .accessibilityLabel("Conversas")
        .accessibilityIdentifier("workspace-conversations")
        .popover(item: $history, arrowEdge: .bottom) { history in
            VStack(alignment: .leading, spacing: 8) {
                Text("Conversas do projeto").font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
                if let error = history.error {
                    Text(error).font(AppTypography.detail).foregroundStyle(.secondary)
                } else if history.entries.isEmpty {
                    Text("Nenhuma conversa salva.").foregroundStyle(.secondary)
                }
                if selectionError {
                    Text("Não foi possível abrir esta conversa.").font(AppTypography.detail).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(history.entries) { entry in
                            Button {
                                if select(entry) { self.history = nil }
                                else { selectionError = true }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.entry.title).font(AppTypography.label).lineLimit(2)
                                    Text("\(entry.savedAgent?.name ?? "Agente") · \(entry.entry.modified.formatted(date: .abbreviated, time: .shortened))")
                                        .font(AppTypography.metadata).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(entry.entry.title)
                            .accessibilityIdentifier("workspace-conversation-\(entry.id.uuidString)")
                        }
                    }
                }
                .frame(height: min(CGFloat(history.entries.count) * 56, 280))
            }
            .padding(14)
            .frame(width: 320)
        }
    }
}

private struct ContentUnavailableAgent: View {
    var title = "Escolha um agente para o chat livre"
    let onConfigure: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(title).font(AppTypography.sectionTitle)
            Button("Escolher agente", action: onConfigure).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
