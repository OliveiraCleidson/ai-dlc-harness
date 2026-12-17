import Foundation

@main
@MainActor
enum LocalRoutesRegression {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message) }
    }

    static func main() async {
        do {
            let args = CommandLine.arguments
            try require(args.count == 3, "expected contract family and disposable root")
            let root = URL(fileURLWithPath: args[2], isDirectory: true).resolvingSymlinksInPath()
            switch args[1] {
            case "discovery": try await discovery(root)
            case "files": try await files(root)
            case "stderr-warning": try await previewWithWarning(root)
            case "voice-input":
                for operation in ["speak", "transcribe"] {
                    let request = ElevenVoiceService.Request(key: "synthetic-fixture-key",
                                                             file: root.appendingPathComponent("recording.m4a").path,
                                                             text: "Síntese")
                    try JSONEncoder().encode(request).write(to: root.appendingPathComponent("voice-input-\(operation).json"))
                }
            case "media": try await media(root)
            case "project": try await project(root)
            default:
                if args[1].hasPrefix("historical-") {
                    try historical(String(args[1].dropFirst("historical-".count)), root)
                } else {
                    throw Failure("unsupported family \(args[1])")
                }
            }
        } catch {
            FileHandle.standardError.write(Data("FA34 \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func historical(_ family: String, _ root: URL) throws {
        let source = try Data(contentsOf: root.appendingPathComponent("historical.json"))
        let decoder = JSONDecoder()
        switch family {
        case "discovery":
            let agent = try decoder.decode(AgentAvailability.self, from: source)
            try require(agent.id == .codex && agent.state == .ready && agent.cliPath == nil,
                        "FA36 discovery: an older record without CLI path must project ready")
        case "files":
            let file = try decoder.decode(ProjectDocuments.File.self, from: source)
            try require(file.path == "docs/visão.md" && String(decoding: file.data, as: UTF8.self) == "# Visão histórica\n",
                        "FA36 files: older record lost file bytes")
        case "media":
            let output = try decoder.decode(ConversationMetadata.Output.self, from: source)
            try require(output.validTitle == "Roteiro sintético" && output.validSuggestions == ["Confira o roteiro"],
                        "FA36 media: older record lost metadata or suggestion filtering")
        case "project":
            let progress = try decoder.decode(ProjectProgress.self, from: source)
            try require(progress.nextAction == .prepare && progress.decision == nil,
                        "FA36 project: an older status must suggest preparation")
        case "project-stages":
            let progress = try decoder.decode(ProjectProgress.self, from: source)
            let requirements = progress.stages?.first { $0.id == "requirements-analysis" }
            try require(requirements?.status == "current" && requirements?.approval == "pending" &&
                        progress.gateDocuments?.map(\.path) == [WorkflowDecision.requirementsPath],
                        "FA36 project: a recorded stage list must keep the current stop and its document")
        default: throw Failure("FA36 missing historical family \(family)")
        }
    }

    static func folder(_ name: String, under root: URL) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    static func write(_ text: String, at path: String, under root: URL) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    static func read(_ path: String, under root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    static func expectRefused(_ scenario: String, _ action: () async throws -> Void) async throws {
        do {
            try await action()
        } catch is AIDLCHelper.ProjectRequestFailure {
            return
        }
        throw Failure("\(scenario): expected explicit helper error")
    }

    static func discovery(_ root: URL) async throws {
        let greeting = try readGreeting()
        try require(greeting == "Hello World", "Go → Swift greeting: expected standalone text")
        var entries: [AgentAvailability] = []
        try await AgentSetupService.discover { entries.append($0) }
        try require(Set(entries.map(\.id)) == Set(SetupAgent.allCases) && entries.count == 4,
                    "Go → Swift discovery: stream must complete with one record per provider")
        let codex = entries.first { $0.id == .codex }
        try require(codex?.state == .ready && codex?.cliVersion == "1.0.0" && codex?.transport == "app-server",
                    "Go → Swift discovery: fixture provider has unexpected state, version or transport")
        let kiro = entries.first { $0.id == .kiro }
        try require(kiro?.state == .ready && kiro?.cliPath?.hasSuffix("/bin/kiro-cli") == true,
                    "Go → Swift discovery: expected the fixture's native ACP")
        try await AgentSetupService.install(.codex)
        let install = try read("npm-arguments.json", under: root)
        let arguments = try JSONDecoder().decode([String].self, from: Data(install.utf8))
        let prefix = arguments.count >= 3 ? URL(fileURLWithPath: arguments[2]).resolvingSymlinksInPath().path : ""
        try require(arguments.count == 8 && Array(arguments.prefix(2)) == ["install", "--prefix"] &&
                    prefix.hasPrefix(root.standardized.path + "/") &&
                    Array(arguments.dropFirst(3).prefix(4)) == ["--engine-strict", "--save-exact", "--no-audit", "--no-fund"] &&
                    arguments.last?.hasPrefix("@agentclientprotocol/codex-acp@") == true,
                    "Swift → Go install: expected fixture-only npm invocation for Codex, received \(arguments)")
        do {
            try await AgentSetupService.install(.kiro)
            throw Failure("Go → Swift install: native agent should be rejected")
        } catch AIDLCHelper.Failure.unsuccessfulExit {}
    }

    static func previewWithWarning(_ root: URL) async throws {
        let workspace = root.appendingPathComponent("Projeto com espaços", isDirectory: true)
        let preview = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "preview", workspace: workspace.path,
                                                           ["docs/visão.md"])
        try require(preview.path == "docs/visão.md" && String(decoding: preview.data, as: UTF8.self) == "# Visão histórica\n",
                    "FA34 preview with stderr warning: expected the original file bytes")
        do {
            _ = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "preview", workspace: workspace.path,
                                                      ["docs/ausente.md"])
            throw Failure("FA34 preview with stderr warning: missing file should be refused")
        } catch let failure as AIDLCHelper.ProjectRequestFailure {
            try require(failure.message.contains("ausente.md"), "FA34 preview: the helper error on stderr was lost")
        }
    }

    static func files(_ root: URL) async throws {
        let workspace = try folder("Projeto com espaços", under: root)
        try write("# Visão histórica\n", at: "docs/visão.md", under: workspace)
        try write(#"{"type":"excalidraw","version":2,"source":"fixture","elements":[{"id":"one","type":"rectangle"}],"appState":{},"files":{}}"#,
                  at: "docs/diagrama.excalidraw", under: workspace)
        let page = try await AIDLCHelper.projectRequest(ProjectDocuments.Page.self, "files", workspace: workspace.path, ["docs", "0"])
        try require(Set(page.entries.map(\.path)) == ["docs/visão.md", "docs/diagrama.excalidraw"] && page.next == nil,
                    "Go → Swift files: wrong paths or pagination")
        for route in ["read", "preview"] {
            let file = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, route, workspace: workspace.path, ["docs/visão.md"])
            try require(file.path == "docs/visão.md" && String(decoding: file.data, as: UTF8.self) == "# Visão histórica\n",
                        "Go → Swift \(route): file bytes or path mismatch")
        }
        let matches = try await AIDLCHelper.projectRequest([ProjectDocuments.Entry].self, "search-files",
                                                          workspace: workspace.path, ["visão"])
        try require(matches.map(\.path) == ["docs/visão.md"], "Go → Swift search: expected the matching unicode path")
        let diagram = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "render-diagram",
                                                          workspace: workspace.path, ["docs/diagrama.excalidraw"])
        try require(diagram.mimeType == "image/png" && diagram.data.starts(with: [137, 80, 78, 71]),
                    "Go → Swift render: expected PNG bytes decoded through base64")
        try await expectRefused("read missing file") {
            _ = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "read", workspace: workspace.path, ["docs/ausente.md"])
        }
        try await expectRefused("stale diagram digest") {
            _ = try await AIDLCHelper.projectRequest(ProjectDocuments.File.self, "render-diagram",
                                                      workspace: workspace.path, ["docs/diagrama.excalidraw", "stale"])
        }
    }

    static func media(_ root: URL) async throws {
        var transcript = ChatTranscript()
        _ = transcript.begin("Resuma o roteiro sintético")
        _ = transcript.finish()
        let input = ConversationMetadata.Input(transcript: transcript, workflow: nil, title: true, suggestions: true)
        let metadata = try await ConversationMetadataService.generateWithCodex(input)
        try require(metadata.validTitle == "Roteiro sintético" && metadata.validSuggestions == ["Confira o roteiro"],
                    "Go → Swift metadata: expected title and filtered suggestion")
        let imageURL = root.appendingPathComponent("fixture image.png")
        let image = try await AIDLCHelper.request(ComposerImage.self, arguments: ["agents", "stage-image", imageURL.path])
        try require(image.name == "fixture image.png" && image.bytes > 0 && image.id.hasSuffix(".png"), "Go → Swift stage-image: wrong image metadata")
        try await expectRefused("stage missing image") {
            _ = try await AIDLCHelper.request(ComposerImage.self, arguments: ["agents", "stage-image", root.path + "/missing.png"])
        }
        // Repeated immediate exits exercise the race between launch and reaping.
        for _ in 0..<5 {
            for operation in [ElevenVoiceService.Operation.speak, .transcribe] {
                do {
                    _ = try await ElevenVoiceService.convert(operation, request: .init(key: "", text: "Síntese"))
                    throw Failure("Go → Swift voice: expected explicit missing-key error")
                } catch let error as VoiceError {
                    try require(error.message.contains("chave"), "Go → Swift voice: JSON error was lost")
                }
            }
        }
        for operation in ["speak", "transcribe"] {
            let data = try Data(contentsOf: root.appendingPathComponent("voice-\(operation).json"))
            let output = try JSONDecoder().decode(ElevenVoiceService.Response.self, from: data)
            try require(output.error == nil, "Go → Swift voice: fake service returned an error")
            if operation == "speak" {
                try require(output.audio == Data([1, 2, 3]), "Go → Swift voice: decoded audio differs")
            } else {
                try require(output.text == "Texto sintético", "Go → Swift voice: decoded transcript differs")
            }
        }
    }

    static func project(_ root: URL) async throws {
        let workspace = try folder("Projeto com espaços", under: root)
        _ = try ProjectWorkspaceService.load(path: workspace.path, operation: .initialize)
        let prepared = try ProjectWorkspaceService.load(path: workspace.path, operation: .prepare)
        let status = try ProjectWorkspaceService.load(path: workspace.path, operation: .status)
        try require(prepared.installed && status.installed && status.phase == "preparation" && status.nextAction == .prepare,
                    "Go → Swift project status: initialization should expose the prepare action")
        let durable = try folder("Jornada durável", under: root)
        _ = try ProjectWorkspaceService.load(path: durable.path, operation: .initialize)
        try await preparationJourney(durable)
        try await projectImport(root)
        try await projectUpgrade(root)
        try await workflowQuestions(root)
        try await inceptionReview(root)
        try await constructionReview(root)
        try await processOverview(root)
    }

    static func processOverview(_ root: URL) async throws {
        let workspace = try folder("Projeto com unidades", under: root)
        try seedState("- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: u2-billing\n- **Current Stage**: Functional Design\n- **Status**: In progress\n",
                      workspace: workspace)
        let design = "aidlc-docs/inception/application-design/"
        try write("# Units\n\n## Unit 1: Orders (`u1-orders`)\n\n## Unit 2: Billing (`u2-billing`)\n", at: design + "unit-of-work.md", under: workspace)
        try write("| Unit | Depends on |\n|---|---|\n| u2-billing | u1-orders |\n", at: design + "unit-of-work-dependency.md", under: workspace)
        try write("# Stories\n\n### US-01: Fazer pedido\n\n### US-02: Pagar pedido\n", at: "aidlc-docs/inception/user-stories/stories.md", under: workspace)
        try write("| Story | Unit |\n|---|---|\n| US-01 | u1-orders |\n| US-02 | u2-billing |\n", at: design + "unit-of-work-story-map.md", under: workspace)
        try write("# Plano\n## Domínio\n- [x] Entidades\n- [x] Serviços\n", at: "aidlc-docs/construction/plans/u1-orders-code-generation-plan.md", under: workspace)
        try write("# Código\n", at: "aidlc-docs/construction/u1-orders/code/summary.md", under: workspace)
        try write("## Workflow Planning\n**Timestamp**: 2026-12-01T10:00:00Z\n**User Input**: \"Aprovo\"\n", at: "aidlc-docs/audit.md", under: workspace)
        let overview = try await AIDLCHelper.projectRequest(ProcessOverview.self, "overview", workspace: workspace.path)
        let columns = Dictionary(uniqueKeysWithValues: overview.units.map { ($0.id, $0.column) })
        try require(overview.version == 1 && !overview.stateRevision.isEmpty && overview.work?.title == "Visão" &&
                    columns == ["u1-orders": "code-ready", "u2-billing": "design"] &&
                    overview.units.first { $0.id == "u2-billing" }?.dependsOn == ["u1-orders"] &&
                    overview.stories.map(\.done) == [true, false] && overview.codePlan == nil &&
                    overview.timeline.first?.kind == "approve" && overview.timeline.first?.stage == "workflow-planning",
                    "Go → Swift project overview: units, stories, and timeline must reach the process model")
    }

    static func projectUpgrade(_ root: URL) async throws {
        let workspace = try folder("Projeto anterior à jornada durável", under: root)
        try seedState("- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis - Formal Review\n- **Status**: Review required\n",
                      workspace: workspace)
        try FileManager.default.removeItem(at: workspace.appendingPathComponent(".aidlc-interface/project.json"))
        try write("# Requisitos anteriores\n", at: WorkflowDecision.requirementsPath, under: workspace)
        let plan = try await AIDLCHelper.projectRequest(ProjectUpgrade.self, "inspect-upgrade", workspace: workspace.path)
        try require(plan.kind == .format && plan.steps.count == 1 && plan.state.phase == "inception",
                    "The upgrade should preserve the original requirements stage")
        guard let request = plan.request(createBranch: false) else { throw Failure("missing typed upgrade request") }
        try write("# Requisitos da revisão atual\n", at: WorkflowDecision.requirementsPath, under: workspace)
        try await expectRefused("stale upgrade preview") {
            _ = try await AIDLCHelper.projectRequest(ProjectUpgrade.Receipt.self, "apply-upgrade", workspace: workspace.path,
                                                     payload: JSONEncoder().encode(request))
        }
        let current = try await AIDLCHelper.projectRequest(ProjectUpgrade.self, "inspect-upgrade", workspace: workspace.path)
        guard let confirmed = current.request(createBranch: false) else { throw Failure("missing refreshed upgrade") }
        let receipt = try await AIDLCHelper.projectRequest(ProjectUpgrade.Receipt.self, "apply-upgrade", workspace: workspace.path,
                                                          payload: JSONEncoder().encode(confirmed))
        let status = try await AIDLCHelper.projectRequest(ProjectProgress.self, "status", workspace: workspace.path)
        try require(receipt.to == plan.targetFormat && status.journey?.step == "inception" &&
                    status.decision?.kind == "review" && status.stage == plan.state.stage,
                    "The completed upgrade must reopen at the same review")
        let stage = status.stages?.first { $0.id == "requirements-analysis" }
        try require(stage?.status == "current" && stage?.approval == "pending" && stage?.title == "Análise de requisitos" &&
                    status.gateDocuments?.map(\.path) == [WorkflowDecision.requirementsPath],
                    "Go → Swift project status: the stage list must show the current stop and its document")
        let skill = ".aidlc-interface/skills/tech-env/SKILL.md"
        let original = "# Padrões internos da fixture\n"
        try write(original, at: skill, under: workspace)
        let report = try await AIDLCHelper.projectRequest(ProjectUpgrade.Analysis.self, "analyze-upgrade",
                                                          workspace: workspace.path)
        let unchanged = try read(skill, under: workspace)
        try require(report.report.contains("padrões internos") && unchanged == original,
                    "Assisted diagnosis should read the isolated copy and preserve the original")
    }

    static func preparationJourney(_ workspace: URL) async throws {
        func decide(_ action: String, id: String, revision: String) async throws -> ProjectProgress {
            let request = ProjectWorkspaceModel.LifecycleRequest(id: id, action: action, revision: revision)
            return try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: workspace.path,
                                                       payload: JSONEncoder().encode(request))
        }
        let first = try await decide("start-preparation", id: "contract-start", revision: "initial")
        try require(first.journey?.action == "prepare" && first.nextAction == .prepare,
                    "managed preparation should accept incremental drafts")
        try write("# Visão\n", at: "vision.md", under: workspace)
        try write("# Ambiente\n", at: "tech-env.md", under: workspace)
        let edited = try await AIDLCHelper.projectRequest(ProjectProgress.self, "status", workspace: workspace.path)
        guard let review = edited.journey?.preparationRevision, edited.nextAction == .confirmPreparation else {
            throw Failure("current preparation revision should offer confirmation")
        }
        try await expectRefused("stale preparation confirmation") {
            _ = try await decide("confirm-preparation", id: "obsolete", revision: "obsolete")
        }
        let confirmed = try await decide("confirm-preparation", id: "contract-confirm", revision: review)
        try require(confirmed.journey?.action == "prepare-questions" && confirmed.journey?.preparationConfirmed == review &&
                    confirmed.decision?.questionRecoveryRevision != nil && confirmed.decision?.document == WorkflowDecision.questionsPath,
                    "confirmed inputs should project the pending requirements card")
        let restored = try await AIDLCHelper.projectRequest(ProjectProgress.self, "status", workspace: workspace.path)
        try require(restored.decision == confirmed.decision, "first questions must restore the pending revision")
    }

    static func wait(_ step: String, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !condition() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(condition(), step)
    }

    static func seedState(_ state: String, workspace: URL) throws {
        _ = try ProjectWorkspaceService.load(path: workspace.path, operation: .initialize)
        try write("# Visão\n", at: "vision.md", under: workspace)
        try write("# Ambiente\n", at: "tech-env.md", under: workspace)
        try write("# AI-DLC State Tracking\n\n## Current Status\n" + state,
                  at: "aidlc-docs/aidlc-state.md", under: workspace)
        _ = try ProjectWorkspaceService.load(path: workspace.path, operation: .prepare)
    }

    static func workflowQuestions(_ root: URL) async throws {
        let workspace = try folder("Etapa de perguntas", under: root)
        try seedState("- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Requirements Analysis - Questions\n- **Status**: Waiting for user answers\n",
                      workspace: workspace)
        try write("# Perguntas\n\n## Question 1\nQual formato?\n\nA) Curto\nB) Completo\n\n[Answer]: \n",
                  at: WorkflowDecision.questionsPath, under: workspace)
        let store = ChatHistoryStore(databaseURL: root.appendingPathComponent("workflow.sqlite"))
        let item = try store.registerProject(path: workspace.path)
        let sessionTransport = TransportFixture()
        let session = ConversationViewModel(history: store, transport: sessionTransport,
                                            recoveryDelays: [], metadataGenerator: { _ in nil })
        defer { session.close() }
        session.activate(.project(ProjectConversation(project: item, profile: .execution, agent: .kiro)), restoreLatest: false)
        sessionTransport.emit(#"{"kind":"ready","provider":"kiro","transport":"acp","resumeId":"fixture"}"#, from: 0)
        let decision = WorkflowDecision(project: item, store: store)
        await decision.load(document: WorkflowDecision.questionsPath)
        guard let question = decision.pending.first, question.options.map(\.label) == ["Curto", "Completo"] else {
            throw Failure("Go → Swift workflow questions: expected choices on the current revision")
        }
        decision.choose(question.options[0], for: question)
        await decision.submit(session)
        let saved = try read(WorkflowDecision.questionsPath, under: workspace)
        try require(saved.contains("[Answer]: A") && sessionTransport.sent.count == 1 &&
                    decision.batch?.questions.first?.answer == "A", "Swift → Go workflow answers: expected one saved answer and delivery intent")
    }

    static func inceptionReview(_ root: URL) async throws {
        let workspace = try folder("Revisão Inception", under: root)
        try seedState("- **Lifecycle Phase**: INCEPTION\n- **Current Stage**: Workflow Planning\n- **Status**: Ready to proceed\n",
                      workspace: workspace)
        let project = ChatHistoryStore.Project(id: UUID(), path: workspace.path)
        for (managed, observer, expected) in [(false, false, "workflow"), (true, false, "coordinate"), (false, true, "consult")] {
            let session = ConversationViewModel(recoveryDelays: [], metadataGenerator: { _ in nil })
            defer { session.close() }
            let target = ConversationTarget.project(ProjectConversation(project: project, profile: .execution,
                                                                         agent: .kiro, managed: managed, observer: observer))
            try require(target.arguments == ["project", expected, workspace.path, "aidlc-execucao-v1", "kiro"],
                        "Swift → Go \(expected): route, path, profile or agent differs")
            session.activate(target, restoreLatest: false)
            try await wait("Go → Swift \(expected): process did not enter ready") { session.status == .ready }
            let reported = session.diagnostics.workspace.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardized.path }
            try require(reported == workspace.standardized.path,
                        "Go → Swift \(expected): expected \(workspace.standardized.path), received \(reported ?? "absent")")
            if expected == "coordinate" {
                try require(session.send("Confira o andamento atual", userInitiated: true) != nil, "could not start fixture turn")
                try await wait("coordinate did not complete the fixture turn") { session.status == .ready }
            }
        }
        let status = try ProjectWorkspaceService.load(path: workspace.path, operation: .status)
        guard let revision = status.reviewRevision else { throw Failure("Go → Swift status: missing review revision") }
        let request = ProjectWorkspaceModel.ReviewRequest(revision: revision, retryOf: nil)
        let review = try await AIDLCHelper.projectRequest(InceptionReview.self, "review-inception", workspace: workspace.path,
                                                         payload: JSONEncoder().encode(request))
        try require(review.status == "completed" && review.id == request.id.uuidString && review.report?.contains("RF-01") == true,
                    "Go → Swift Inception review: missing synthetic report")
        let completed = try await AIDLCHelper.projectRequest(InceptionReview.self, "cancel-review", workspace: workspace.path,
                                                            [review.id, review.attempt])
        try require(completed.status == "completed", "Go → Swift cancel-review: preserve a completed review")
    }

    static func constructionReview(_ root: URL) async throws {
        let workspace = try folder("Revisão Construction", under: root)
        let state = "- **Lifecycle Phase**: CONSTRUCTION\n- **Current Unit**: U3 Pedidos\n- **Current Stage**: Code Generation (Part 1: Planning)\n- **Status**: Awaiting approval\n"
        try seedState(state, workspace: workspace)
        let plan = "aidlc-docs/construction/plans/u3-pedidos-code-generation-plan.md"
        let original = "# Plano original da U3\n\n1. Validar pedidos.\n"
        try write(original, at: plan, under: workspace)
        try write("# Auditoria original\n", at: "aidlc-docs/audit.md", under: workspace)
        let status = try ProjectWorkspaceService.load(path: workspace.path, operation: .status)
        guard let scope = status.planReviewScope, let boundary = status.boundary, boundary.mode == .ready else {
            throw Failure("Go → Swift status: expected a plan review before authorization")
        }
        let stale = ProjectWorkspaceModel.LifecycleRequest(action: "authorize", revision: "obsolete")
        try await expectRefused("stale Construction authorization") {
            _ = try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: workspace.path,
                                                      payload: JSONEncoder().encode(stale))
        }
        let review = ConstructionPlanReviewModel(project: .init(id: UUID(), path: workspace.path))
        review.configure(scope)
        review.draft = "O que cobre esta unidade?"
        review.send(in: scope)
        try await wait("Go → Swift plan review question did not finish") { !review.sending }
        try require(review.turns.first?.answer == "A revisão atual trata a unidade de pedidos.", "plan review: answer mismatch")
        review.operation = .propose
        review.draft = "Acrescente uma conferência de devoluções."
        review.send(in: scope)
        try await wait("Go → Swift plan proposal did not finish") { !review.sending }
        guard let proposal = review.proposal else { throw Failure("plan review: missing proposal for current revision") }
        let before = try read(plan, under: workspace)
        try require(before == original && proposal.content.contains("Conferir devoluções"), "proposal changed the workspace prematurely")
        await review.apply(in: scope, refresh: {})
        let after = try read(plan, under: workspace)
        try require(after == proposal.content && review.appliedRevision != nil && review.appliedRevision != scope.revision,
                    "Swift → Go apply-plan: expected the exact proposal and a new revision")
        let afterProgress = try ProjectWorkspaceService.load(path: workspace.path, operation: .status)
        try require(afterProgress.boundary?.mode == .ready && afterProgress.boundary?.revision == boundary.revision,
                    "FA46 applying a proposal must not authorize Construction")
        let authorize = ProjectWorkspaceModel.LifecycleRequest(action: "authorize", revision: boundary.revision)
        let payload = try JSONEncoder().encode(authorize)
        for _ in 0..<2 {
            let result = try await AIDLCHelper.projectRequest(ProjectProgress.self, "decide", workspace: workspace.path, payload: payload)
            try require(result.boundary?.mode == .authorized && result.boundary?.canBuild == true,
                        "FA46 only the explicit decision for the current revision should authorize Construction")
        }
    }

    static func projectImport(_ root: URL) async throws {
        let workspace = try folder("Projeto importado", under: root)
        let state = """
        # AI-DLC State Tracking

        ## Current Status
        - **Lifecycle Phase**: CONSTRUCTION
        - **Current Stage**: Build and Test
        - **Status**: Ready to proceed

        """
        try write(state, at: "aidlc-state.md", under: workspace)
        try write("# Visão\n", at: "vision.md", under: workspace)
        try write("# Ambiente\n", at: "tech-env.md", under: workspace)
        try write("# Auditoria\n", at: "aidlc-docs/audit.md", under: workspace)
        let preview = try await AIDLCHelper.projectRequest(ProjectImport.Preview.self, "inspect-import", workspace: workspace.path)
        try require(preview.kind == .ambiguous, "Go → Swift import: ambiguous location should require analysis")
        let analysis = try await AIDLCHelper.projectRequest(ProjectImport.Analysis.self, "analyze-import",
                                                           workspace: workspace.path, [preview.fingerprint])
        guard let plan = analysis.plan, plan.kind == .adopt, plan.mapping == "aidlc-state.md" else {
            throw Failure("Go → Swift import: expected compatible plan and confirmed state source")
        }
        let stale = ProjectImport.Request(id: "stale", fingerprint: "different", mapping: plan.mapping, strategy: "local")
        try await expectRefused("stale import fingerprint") {
            _ = try await AIDLCHelper.projectRequest(ProjectImport.Receipt.self, "apply-import", workspace: workspace.path,
                                                      payload: JSONEncoder().encode(stale))
        }
        try require(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent("aidlc-docs/aidlc-state.md").path),
                    "FA34 stale import must leave the destination unchanged")
        var proposed = ProjectImport(folder: workspace)
        proposed.setPreview(plan)
        proposed.operation = nil
        guard let request = proposed.request() else { throw Failure("Swift → Go import: expected a valid local import request") }
        let payload = try JSONEncoder().encode(request)
        for _ in 0..<2 {
            let receipt = try await AIDLCHelper.projectRequest(ProjectImport.Receipt.self, "apply-import",
                                                               workspace: workspace.path, payload: payload)
            try require(receipt.complete && receipt.request.id == request.id, "Go → Swift import: receipt or replay mismatch")
        }
        let adopted = try read("aidlc-docs/aidlc-state.md", under: workspace)
        try require(adopted == state, "import changed the historical workflow state")
    }
}
