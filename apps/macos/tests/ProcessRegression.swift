import Foundation

@main
struct ProcessRegression {
    @MainActor
    static func main() async {
        verifyPolicyTable()
        verifyRefusedActions()
        verifyDecisionBar()
        verifyAnswerBar()
        verifyReviewDocuments()
        verifyPreparation()
        verifyOrient()
        verifyTimeline()
        verifyLenses()
        verifyDependencies()
        verifyFollow()
        verifyComments()
        verifyPresentation()
        verifyOverviewDecoding()
        verifyRail()
        await verifyOverviewModel()
        print("process: mode policy, actions, decision bar, review documents, preparation outline, orientation map, timeline, review lenses, dependencies, follow board and matrix, anchored comments, presentation, overview decoding, and overview model")
    }

    private typealias Situation = ProcessSituation

    private static func approval(_ kind: String = "review", stories: Bool = false, session: Bool = false,
                                 visual: Bool = false, known: Bool = true) -> Situation.Stop {
        .approval(kind: kind, offersStories: stories, needsConstructionSession: session, visual: visual, known: known)
    }

    private static func action(_ situation: Situation, _ id: ProcessAction.ID) -> ProcessAction {
        guard let found = ProcessModePolicy.decide(situation).actions.first(where: { $0.id == id }) else {
            preconditionFailure("missing \(id)")
        }
        return found
    }

    /// Each row of Reference 3, plus the cases where an earlier row wins.
    private static func verifyPolicyTable() {
        let rows: [(String, Situation, ProcessMode, ProcessOrientation?, ProcessSide, ProcessAction.ID)] = [
            ("1 upgrade", Situation(phase: .inception, upgradePending: true, stop: approval()), .orient, .recovery, .consultation, .reviewUpgrade),
            ("1 resources", Situation(phase: .preparation, resourceIssue: true), .orient, .recovery, .consultation, .reviewUpgrade),
            ("1 diverged", Situation(phase: .construction, progressDiverged: true, closed: true), .orient, .recovery, .consultation, .acceptProgress),
            ("1 unreadable", Situation(phase: .unknown, progressUnreadable: true), .orient, .recovery, .consultation, .inspectProgress),
            ("2 closed", Situation(phase: .inception, closed: true, stop: approval()), .orient, .closure, .consultation, .openHandoff),
            ("3 questions", Situation(phase: .inception, stop: .questions(answered: 0, total: 3, reviewing: false)), .answer, nil, .consultation, .nextQuestion),
            ("3 construction questions", Situation(phase: .construction, stop: .questions(answered: 3, total: 3, reviewing: false), turnRunning: true),
             .answer, nil, .consultation, .reviewAnswers),
            ("4 approval", Situation(phase: .inception, stop: approval(), documentPresented: true), .review, nil, .consultation, .approve),
            ("4 code plan without session", Situation(phase: .construction, stop: approval("construction-plan", session: true)),
             .review, nil, .consultation, .authorizeSession),
            ("4 missing document", Situation(phase: .construction, stop: approval("nfr-design"), documentReady: false),
             .review, nil, .consultation, .prepareDocument),
            ("5 inception ready", Situation(phase: .inception, inceptionReady: true), .orient, .phaseEnd, .consultation, .exitWithArtifacts),
            ("1 pending publication", Situation(phase: .inception, stop: approval(), progressPending: true), .orient, .recovery,
             .consultation, .refreshProgress),
            ("6 construction running", Situation(phase: .construction, turnRunning: true), .follow, nil, .execution, .stopTurn),
            ("6 construction stopped", Situation(phase: .construction), .follow, nil, .execution, .resumeConstruction),
            ("6 operations", Situation(phase: .operations), .follow, nil, .execution, .resumeConstruction),
            ("6 sent approval", Situation(phase: .construction, stop: approval("code"), decisionSent: true, turnRunning: true),
             .follow, nil, .execution, .stopTurn),
            ("7 preparation", Situation(phase: .preparation, vision: true, environment: true), .converse, nil, .consultation, .confirmPreparation),
            ("7 inception turn", Situation(phase: .inception, turnRunning: true), .converse, nil, .consultation, .stopTurn),
            ("7 sent answers", Situation(phase: .inception, stop: .questions(answered: 2, total: 2, reviewing: true), decisionSent: true,
                                         turnRunning: true), .converse, nil, .consultation, .stopTurn),
            ("8 between stages", Situation(phase: .inception), .orient, .resume, .consultation, .resumeStage),
            ("8 unknown phase", Situation(phase: .unknown), .orient, .resume, .consultation, .resumeStage),
        ]
        for (name, situation, mode, orientation, side, primary) in rows {
            let decision = ProcessModePolicy.decide(situation)
            precondition(decision.mode == mode, "\(name): mode \(decision.mode)")
            precondition(decision.orientation == orientation, "\(name): orientation \(String(describing: decision.orientation))")
            precondition(decision.side == side, "\(name): side \(decision.side)")
            precondition(decision.primary?.id == primary, "\(name): primary \(String(describing: decision.primary?.id))")
            precondition(!decision.reason.isEmpty, "\(name): reason")
            precondition(decision == ProcessModePolicy.decide(situation), "\(name): the same situation gives the same mode")
        }
        let end = ProcessModePolicy.decide(Situation(phase: .inception, inceptionReady: true))
        precondition(end.actions.map(\.id) == [.exitWithArtifacts, .authorizeConstruction], "phase end offers both ways, Construction second")
        let closed = ProcessModePolicy.decide(Situation(phase: .construction, closed: true))
        precondition(closed.actions.map(\.id) == [.openHandoff, .reopen], "closure offers reopening")
        var paused = Situation(phase: .construction)
        paused.constructionSessionNeeded = true
        precondition(ProcessModePolicy.decide(paused).actions.map(\.id) == [.authorizeSession, .exitWithArtifacts],
                     "a paused Construction asks for the session first")
        var done = Situation(phase: .operations)
        done.operationsComplete = true
        precondition(ProcessModePolicy.decide(done).actions.map(\.id) == [.exitWithArtifacts, .resumeConstruction], "finished work offers closing")
        precondition(ProcessModePolicy.decide(Situation(phase: .construction, sessionReady: false)).actions.first?.reason ==
                     "A sessão do agente ainda não está pronta.", "resuming needs the session")
        var running = paused
        running.turnRunning = true
        precondition(ProcessModePolicy.decide(running).actions.map(\.id) == [.stopTurn], "a running turn can only be interrupted")
        let stories = ProcessModePolicy.decide(Situation(phase: .inception, stop: approval(stories: true), documentPresented: true))
        precondition(stories.actions.map(\.id) == [.approve, .requestAdjustments, .includeStories], "requirements offer stories")
    }

    /// Actions the bar shows but refuses, each with the reason it gives.
    private static func verifyRefusedActions() {
        let unpresented = action(Situation(phase: .inception, stop: approval()), .approve)
        precondition(!unpresented.available && unpresented.reason?.contains("Abra os documentos") == true, "approval before presenting")
        let presented = action(Situation(phase: .inception, stop: approval(), documentPresented: true), .approve)
        precondition(presented.available && presented.reason == nil, "approval after presenting")
        let missing = action(Situation(phase: .inception, stop: approval("stories"), documentReady: false, documentPresented: true), .approve)
        precondition(!missing.available && missing.reason?.contains("não está disponível") == true, "approval without document")
        let session = action(Situation(phase: .construction, stop: approval("construction-plan", session: true), documentPresented: true), .approve)
        precondition(!session.available && session.reason?.contains("Autorize a sessão") == true, "code plan without session")
        let unanswered = action(Situation(phase: .inception, stop: .questions(answered: 2, total: 3, reviewing: false)), .reviewAnswers)
        precondition(!unanswered.available && unanswered.reason == "Falta 1 resposta.", "reviewing with an unanswered question")
        let several = action(Situation(phase: .inception, stop: .questions(answered: 0, total: 3, reviewing: false)), .reviewAnswers)
        precondition(several.reason == "Faltam 3 respostas.", "plural reason")
        let empty = action(Situation(phase: .construction, stop: .questions(answered: 0, total: 0, reviewing: false)), .submitAnswers)
        precondition(!empty.available, "sending a batch without questions")
        let preparation = action(Situation(phase: .preparation, vision: true), .confirmPreparation)
        precondition(!preparation.available && preparation.reason == "Falta preparar tech-env.md.", "starting Inception without tech-env.md")
        let none = action(Situation(phase: .preparation), .confirmPreparation)
        precondition(none.reason == "Falta preparar vision.md e tech-env.md.", "starting Inception without both documents")
        for situation in [Situation(phase: .construction, upgradePending: true), Situation(phase: .inception, closed: true),
                          Situation(phase: .construction, turnRunning: true)] {
            precondition(!ProcessModePolicy.decide(situation).actions.contains { $0.id == .approve },
                         "no approval outside a stop: \(situation)")
        }
    }

    /// The approval stays blocked while anything else holds the project turn,
    /// and a sent approval offers only its confirmation.
    private static func verifyDecisionBar() {
        let ready = Situation(phase: .inception, stop: approval(stories: true), documentPresented: true)
        for (name, block, expected) in [
            ("consultation", { (situation: inout Situation) in situation.consultationRunning = true }, "consulta"),
            ("sending", { (situation: inout Situation) in situation.sending = true }, "Enviando"),
            ("session", { (situation: inout Situation) in situation.sessionReady = false }, "sessão do agente"),
        ] as [(String, (inout Situation) -> Void, String)] {
            var situation = ready
            block(&situation)
            for id in [ProcessAction.ID.approve, .requestAdjustments, .includeStories] {
                let refused = action(situation, id)
                precondition(!refused.available && refused.reason?.contains(expected) == true, "\(name) blocks \(id)")
            }
        }
        let titles = [("review", false, "Aprovar e continuar"), ("design", false, "Aprovar e continuar"),
                      ("design", true, "Aprovar design"), ("construction-plan", false, "Aprovar plano e continuar")]
        for (kind, visual, title) in titles {
            let approve = action(Situation(phase: .inception, stop: approval(kind, visual: visual), documentPresented: true), .approve)
            precondition(approve.title == title, "\(kind) approval title \(approve.title)")
        }
        let plan = ProcessModePolicy.decide(Situation(phase: .construction, stop: approval("construction-plan"), documentPresented: true))
        precondition(!plan.actions.contains { $0.id == .requestAdjustments }, "a code plan is adjusted with the reviewer")
        var pending = Situation(phase: .construction, stop: approval("construction-plan"), documentPresented: true)
        pending.planReviewPending = true
        precondition(!action(pending, .approve).available, "approval waits for the reviewer proposal")
        let boundary = ProcessModePolicy.decide(Situation(phase: .construction, inceptionReady: true,
                                                          stop: approval("construction-plan", session: true)))
        precondition(boundary.actions.map(\.id) == [.authorizeSession, .approve, .exitWithArtifacts], "plan at the boundary")
        precondition(boundary.primary?.title == "Autorizar sessão de Construction", "authorization title")
        let unknown = ProcessModePolicy.decide(Situation(phase: .inception, stop: approval("future", known: false), documentPresented: true))
        precondition(unknown.actions.first?.available == false && unknown.actions.contains { $0.id == .requestAdjustments && $0.available },
                     "an unknown stop accepts only adjustments")

        var sent = ready
        sent.approvalDelivery = .unconfirmed
        precondition(ProcessModePolicy.decide(sent).actions.map(\.id) == [.confirmDelivery], "an unconfirmed approval is confirmed, not resent")
        sent.sessionReady = false
        precondition(ProcessModePolicy.decide(sent).primary?.available == false, "confirmation waits for the session")
        sent.sessionReady = true
        for delivery in [Situation.ApprovalDelivery.started, .recorded] {
            sent.approvalDelivery = delivery
            let actions = ProcessModePolicy.decide(sent).actions
            precondition(actions.count == 1 && actions[0].id == .approve && !actions[0].available && actions[0].reason != nil,
                         "\(delivery) approval offers no second send")
        }
    }

    /// Answers move forward in the bar and are sent only from the final review.
    private static func verifyAnswerBar() {
        func ids(_ stop: Situation.Stop, _ change: (inout Situation) -> Void = { _ in }) -> [ProcessAction.ID] {
            var situation = Situation(phase: .inception, stop: stop)
            change(&situation)
            return ProcessModePolicy.decide(situation).actions.map(\.id)
        }
        precondition(ids(.questions(answered: 1, total: 3, reviewing: false)) == [.nextQuestion, .reviewAnswers], "moving on")
        precondition(ids(.questions(answered: 1, total: 3, reviewing: false, last: true)) == [.reviewAnswers], "last question with gaps")
        precondition(ids(.questions(answered: 3, total: 3, reviewing: false)) == [.reviewAnswers, .nextQuestion], "complete batch")
        precondition(!ids(.questions(answered: 3, total: 3, reviewing: false)).contains(.submitAnswers), "no send before the review")
        precondition(ids(.questions(answered: 3, total: 3, reviewing: true)) == [.submitAnswers], "final review sends")
        let fifty = ProcessModePolicy.decide(Situation(phase: .construction, stop: .questions(answered: 49, total: 50, reviewing: false)))
        precondition(fifty.mode == .answer && fifty.actions.last?.reason == "Falta 1 resposta.", "a batch of 50 questions")
        let returning = ProcessModePolicy.decide(Situation(phase: .inception,
                                                           stop: .questions(answered: 3, total: 3, reviewing: false, returning: true)))
        precondition(returning.actions.map(\.title) == ["Voltar à revisão"], "editing a reviewed answer returns to the review")
        var busy = Situation(phase: .inception, stop: .questions(answered: 3, total: 3, reviewing: true))
        busy.consultationRunning = true
        precondition(ProcessModePolicy.decide(busy).primary?.available == false, "the consultation holds the send")
        let unreadable = ProcessModePolicy.decide(Situation(phase: .inception, stop: .questions(answered: 0, total: 0, reviewing: false),
                                                            documentReady: false, documentRecoverable: false))
        precondition(unreadable.primary?.id == .reloadDocument && unreadable.primary?.title == "Reler perguntas", "reading again")
        let recoverable = ProcessModePolicy.decide(Situation(phase: .inception, stop: .questions(answered: 0, total: 0, reviewing: false),
                                                             documentReady: false))
        precondition(recoverable.primary?.title == "Pedir ao agente para preparar as perguntas", "asking for the questions")
        for (delivery, id, title) in [(Situation.AnswerDelivery.writing, ProcessAction.ID.reloadDocument, "Atualizar respostas"),
                                      (.written, .confirmDelivery, "Confirmar envio"),
                                      (.uncertain(resume: true), .confirmDelivery, "Retomar com respostas salvas"),
                                      (.uncertain(resume: false), .confirmDelivery, "Confirmar envio")] {
            var situation = Situation(phase: .inception, stop: .questions(answered: 2, total: 2, reviewing: true))
            situation.answerDelivery = delivery
            let actions = ProcessModePolicy.decide(situation).actions
            precondition(actions.count == 1 && actions[0].id == id && actions[0].title == title, "\(delivery) answers")
        }
        var submitted = Situation(phase: .inception, stop: .questions(answered: 2, total: 2, reviewing: true))
        submitted.answerDelivery = .submitted
        precondition(ProcessModePolicy.decide(submitted).actions.allSatisfy { !$0.available }, "submitted answers are not sent again")
    }

    private static func verifyReviewDocuments() {
        let items: [(path: String, title: String, digest: String?)] = [("a.md", "A", "1"), ("b.md", "B", "2"), ("a.md", "A", "1")]
        let fresh = ProcessReview.documents(items, revision: "r1", viewed: [:])
        precondition(fresh.map(\.path) == ["a.md", "b.md"] && !ProcessReview.allPresented(fresh), "documents start unpresented, once each")
        precondition(ProcessReview.selection(fresh, current: nil) == "a.md", "the center opens the first document")
        let partial = ProcessReview.documents(items, revision: "r1", viewed: ["a.md": "r1"])
        precondition(ProcessReview.selection(partial, current: nil) == "b.md", "the center opens the first document not presented")
        precondition(ProcessReview.selection(partial, current: "a.md") == "a.md", "a choice is kept")
        precondition(ProcessReview.selection(partial, current: "gone.md") == "b.md", "a missing choice falls back")
        let all = ProcessReview.documents(items, revision: "r1", viewed: ["a.md": "r1", "b.md": "r1"])
        precondition(ProcessReview.allPresented(all), "all documents presented")
        let changed = ProcessReview.documents(items, revision: "r2", viewed: ["a.md": "r1", "b.md": "r1"])
        precondition(!ProcessReview.allPresented(changed) && changed.allSatisfy { !$0.presented }, "a changed document needs presenting again")
        precondition(!ProcessReview.allPresented([]), "a stop without documents is never presented")
        precondition(ProcessReview.documents(items, revision: nil, viewed: ["a.md": "r1"]).allSatisfy { !$0.presented },
                     "no revision, nothing presented")
    }

    private static func verifyPreparation() {
        let ids = { (situation: Situation) in ProcessModePolicy.decide(situation).actions.map(\.id) }
        precondition(ids(Situation(phase: .preparation)) == [.startPreparation, .confirmPreparation], "prepare before starting Inception")
        precondition(ids(Situation(phase: .preparation, vision: true, environment: true)) == [.confirmPreparation],
                     "no preparation prompt once both documents exist")
        for situation in [Situation(phase: .preparation, turnRunning: true),
                          Situation(phase: .preparation, turnRunning: true, vision: true, environment: true)] {
            let actions = ProcessModePolicy.decide(situation).actions
            precondition(actions.allSatisfy { !$0.available }, "nothing is sent while the agent answers")
            precondition(actions.first?.reason == "O agente está respondendo. Aguarde o fim do turno.", "turn reason")
        }
        let inception = ProcessModePolicy.decide(Situation(phase: .inception, turnRunning: true))
        precondition(inception.mode == .converse && inception.actions.map(\.id) == [.stopTurn], "an Inception turn can be stopped")

        precondition(PreparationOutline.paths == ["vision.md", "tech-env.md"], "preparation documents")
        precondition(PreparationOutline.outline(path: "README.md", text: "# R") == nil, "only preparation documents")
        let absent = PreparationOutline.outline(path: "vision.md", text: nil)!
        precondition(absent.status == .absent && absent.missing == 6 && absent.summary == "Ainda não criado.", "absent vision")
        let failed = PreparationOutline.outline(path: "tech-env.md", text: nil, failure: "sem permissão")!
        precondition(failed.status == .unreadable("sem permissão") && failed.summary == "Não foi possível ler: sem permissão",
                     "unreadable document")
        let partial = PreparationOutline.outline(path: "vision.md", text: """
        # Visão do produto
        ## Público-alvo
        ## O PROBLEMA
        ```
        ## Escopo inicial
        ```
        ##Medidas de sucesso
        Texto sobre escopo e sucesso fora de títulos.
        """)!
        precondition(partial.sections.filter(\.found).map(\.title) == ["Público", "Problema"],
                     "headings count, code fences and body text do not: \(partial.sections)")
        precondition(partial.summary == "Faltam 4 de 6 seções.", "partial summary")
        let complete = PreparationOutline.outline(path: "tech-env.md", text: """
        # Ambiente técnico
        ## Stack e versões
        ## Runtime
        ## Dependências externas
        ## Restrições
        ## Como verificar
        ## Decisões pendentes
        """)!
        precondition(complete.missing == 0 && complete.summary == "Todas as seções esperadas foram encontradas.", "complete tech-env")
        let titleOnly = PreparationOutline.outline(path: "tech-env.md", text: "# Ambiente de execução\n\nGo 1.25")!
        precondition(titleOnly.sections.first { $0.title == "Ambiente de execução" }?.found == true &&
                     titleOnly.summary == "Faltam 5 de 6 seções.", "a document without subsections uses its title")
        let one = PreparationOutline.outline(path: "vision.md", text: """
        ## Público
        ## Problema
        ## Experiência proposta
        ## Escopo
        ## Métricas
        """)!
        precondition(one.summary == "Falta 1 de 6 seções.", "singular summary")
    }

    private static func verifyOrient() {
        let running = ProcessModePolicy.decide(Situation(phase: .inception, inceptionReady: true, turnRunning: true))
        precondition(running.actions.allSatisfy { !$0.available && $0.reason == "O agente está respondendo. Aguarde o fim do turno." },
                     "lifecycle waits for the agent")
        let busy = ProcessModePolicy.decide(Situation(phase: .inception, closed: true, sending: true))
        precondition(busy.actions.first { $0.id == .openHandoff }?.available == true &&
                     busy.actions.first { $0.id == .reopen }?.reason == "Atualizando o andamento do projeto.",
                     "the handoff opens while a lifecycle action runs")
        let future = action(Situation(phase: .inception, upgradePending: true, upgradeSupported: false), .reviewUpgrade)
        precondition(!future.available && future.reason?.contains("versão mais recente") == true, "a newer format is refused")
        let offline = action(Situation(phase: .inception, sessionReady: false), .resumeStage)
        precondition(!offline.available && offline.reason == "A sessão do agente ainda não está pronta.", "resume needs the session")
        let inspect = action(Situation(phase: .unknown, progressUnreadable: true, sessionReady: false), .inspectProgress)
        precondition(!inspect.available, "inspecting writes to the agent")
        let exit = action(Situation(phase: .inception, inceptionReady: true, sessionReady: false), .exitWithArtifacts)
        precondition(exit.available, "exiting does not need the agent session")
        precondition(ProcessModePolicy.decide(Situation(phase: .inception, closed: true)).actions.map(\.title)
                     == ["Abrir resumo da entrega", "Reabrir fluxo"], "closure titles")

        func stage(_ id: String, _ phase: String, _ status: String, reason: String? = nil, approval: String = "none") -> ProcessStage {
            ProcessStage(id: id, phase: phase, title: id, scope: "project", status: status, decision: nil, reason: reason,
                         approval: approval, source: "aidlc-docs/aidlc-state.md")
        }
        let stages = [stage("workspace-detection", "inception", "done"),
                      stage("reverse-engineering", "inception", "skipped", reason: "Projeto novo."),
                      stage("requirements-analysis", "inception", "done", approval: "missing"),
                      stage("workflow-planning", "inception", "current"),
                      stage("custom-stage", "inception", "planned"),
                      stage("code-generation", "construction", "planned")]
        let stopped = ProcessRail.phases(stages, stopOpen: false, turnRunning: false)
        precondition(ProcessMap.focus(stopped) == "workflow-planning", "the map opens on the current stage")
        precondition(ProcessMap.location(stopped) == "Parado em workflow-planning.", "stopped location")
        precondition(ProcessMap.location(ProcessRail.phases(stages, stopOpen: true, turnRunning: false)) == "Sua vez em workflow-planning.",
                     "the person's turn")
        precondition(ProcessMap.location(ProcessRail.phases(stages, stopOpen: false, turnRunning: true))
                     == "O agente trabalha em workflow-planning.", "the agent working")
        let between = ProcessRail.phases(stages.filter { $0.status != "current" }, stopOpen: false, turnRunning: false)
        precondition(ProcessMap.focus(between) == "custom-stage" && ProcessMap.location(between) == "Última etapa pronta: requirements-analysis.",
                     "between stages the map opens on the next one")
        precondition(ProcessMap.location([]) == "O andamento ainda não registra etapas." && ProcessMap.focus([]) == nil, "no stages")
        let finished = ProcessRail.phases([stage("workspace-detection", "inception", "done")], stopOpen: false, turnRunning: false)
        precondition(ProcessMap.focus(finished) == "workspace-detection", "a finished journey opens on its last stage")
        precondition(ProcessMap.guide("custom-stage") == nil, "an unknown stage has no guide")
        for id in ["workspace-detection", "reverse-engineering", "requirements-analysis", "user-stories", "workflow-planning",
                   "application-design", "units-generation", "functional-design", "nfr-requirements", "nfr-design",
                   "infrastructure-design", "code-generation", "build-and-test"] {
            guard let guide = ProcessMap.guide(id) else { preconditionFailure("guide for \(id)") }
            precondition(!guide.happens.isEmpty && !guide.produces.isEmpty && !guide.decides.isEmpty, "complete guide for \(id)")
        }
        let skipped = stopped[0].items[1]
        precondition(skipped.situation == .skipped && skipped.reason == "Projeto novo." && stopped[0].items[2].approvalMissing,
                     "skipped reason and missing approval reach the map")
    }

    private static func verifyTimeline() {
        typealias Event = ProcessOverview.Event
        let events = [
            Event(at: "2026-12-17T14:10:00Z", actor: "person", kind: "approve", stage: "requirements-analysis", unit: nil,
                  title: "Aprovou Análise de requisitos", source: "receipt"),
            Event(at: "2026-12-17T13:00:00Z", actor: "agent", kind: "agent", stage: "requirements-analysis", unit: nil,
                  title: "Perguntas de requisitos", source: "audit"),
            Event(at: "2026-12-16T23:30:00Z", actor: "person", kind: "answer", stage: nil, unit: "u1-pedidos",
                  title: "Respondeu às perguntas", source: "receipt"),
            Event(at: "2026-12-16T10:00:00Z", actor: "harness", kind: "accept-progress", stage: nil, unit: nil,
                  title: "Aceitou o andamento atual", source: "receipt"),
            Event(at: nil, actor: "person", kind: "input", stage: "custom", unit: nil, title: "Entrada sem data", source: "audit"),
            Event(at: "data inválida", actor: "agent", kind: "agent", stage: nil, unit: nil, title: "Data ilegível", source: "audit"),
        ]
        let titles = ["requirements-analysis": "Análise de requisitos"]
        let sp = TimeZone(identifier: "America/Sao_Paulo")!
        let groups = ProcessTimeline.groups(events, stageTitles: titles, onlyMine: false, timeZone: sp, locale: Locale(identifier: "pt_BR"))
        precondition(groups.map(\.id) == ["2026-12-17", "2026-12-16", "undated"], "days in the local zone, undated last: \(groups.map(\.id))")
        precondition(groups[0].title == "17 de dezembro de 2026", "day title: \(groups[0].title)")
        precondition(groups[0].entries.map(\.time) == ["11:10", "10:00"], "local times")
        precondition(groups[1].entries.map(\.title) == ["Respondeu às perguntas", "Aceitou o andamento atual"],
                     "20:30 local stays on the 16th, order kept")
        precondition(groups[2].entries.map(\.title) == ["Entrada sem data", "Data ilegível"] && groups[2].title == "Sem data",
                     "undated and unreadable dates share the undated group")
        precondition(groups.flatMap(\.entries).count == events.count, "the projection neither drops nor duplicates events")
        let first = groups[0].entries[0]
        precondition(first.actor == "Você" && first.mine && first.stage == "Análise de requisitos" && first.origin == .receipt,
                     "person, stage title, receipt")
        precondition(first.accessibilityLabel == "Você, Aprovou Análise de requisitos, etapa Análise de requisitos, 11:10, origem: Recibo do Harness",
                     "VoiceOver label: \(first.accessibilityLabel)")
        precondition(groups[0].entries[1].actor == "Agente" && groups[0].entries[1].origin == .audit, "agent from the audit")
        precondition(groups[1].entries[1].actor == "Harness" && !groups[1].entries[1].mine, "the Harness is not the person")
        precondition(groups[2].entries[0].stage == "custom", "an unknown stage keeps its name")
        let mine = ProcessTimeline.groups(events, stageTitles: titles, onlyMine: true, timeZone: sp, locale: Locale(identifier: "pt_BR"))
        precondition(mine.flatMap(\.entries).map(\.title) == ["Aprovou Análise de requisitos", "Respondeu às perguntas", "Entrada sem data"],
                     "only my decisions: receipts and answers by the person")
        let many = (0..<500).map { Event(at: "2026-12-17T10:00:00Z", actor: "agent", kind: "agent", stage: nil, unit: nil,
                                         title: "Evento \($0)", source: "audit") }
        precondition(ProcessTimeline.groups(many, stageTitles: [:], onlyMine: false, timeZone: sp, locale: Locale(identifier: "pt_BR"))
                     .flatMap(\.entries).count == 500, "500 events stay")
        precondition(ProcessTimeline.truncationNotice(["timeline"]) != nil && ProcessTimeline.truncationNotice(["units"]) == nil, "cut notice")
        let stages = [ProcessStage(id: "requirements-analysis", phase: "inception", title: "Análise de requisitos", scope: "project",
                                   status: "done", decision: nil, reason: nil, approval: "missing", source: nil)]
        precondition(ProcessTimeline.missingApprovals(ProcessRail.phases(stages, stopOpen: false, turnRunning: false))
                     == ["Análise de requisitos"], "missing approval listed")
    }

    private static func verifyPresentation() {
        let review = ProcessModePolicy.decide(Situation(phase: .inception, stop: approval(), documentPresented: true))
        let suggested = ProcessModePolicy.present(review, stopKey: "review@1", choice: nil, editing: nil)
        precondition(suggested.mode == .review && !suggested.isManual && !suggested.pendingDecisionNotice, "suggested mode")

        let chosen = ProcessModePolicy.present(review, stopKey: "review@1", choice: .init(mode: .orient, stopKey: "review@1"), editing: nil)
        precondition(chosen.mode == .orient && chosen.isManual && chosen.pendingDecisionNotice, "manual choice keeps the notice")
        let back = ProcessModePolicy.present(review, stopKey: "review@1", choice: .init(mode: .review, stopKey: "review@1"), editing: nil)
        precondition(back.mode == .review && !back.isManual, "returning to the suggestion")
        let expired = ProcessModePolicy.present(review, stopKey: "review@2", choice: .init(mode: .orient, stopKey: "review@1"), editing: nil)
        precondition(expired.mode == .review && !expired.isManual, "a choice ends when the stop changes")

        let held = ProcessModePolicy.present(review, stopKey: "review@2", choice: nil, editing: .converse)
        precondition(held.mode == .converse && held.heldForEditing && held.pendingDecisionNotice, "an edit holds the mode with a notice")
        let follow = ProcessModePolicy.decide(Situation(phase: .construction))
        let quiet = ProcessModePolicy.present(follow, stopKey: nil, choice: .init(mode: .orient, stopKey: nil), editing: nil)
        precondition(quiet.mode == .orient && !quiet.pendingDecisionNotice, "no notice without a pending decision")
    }

    private static func verifyLenses() {
        typealias Input = ProcessReviewLensInput
        let plan = ProcessReviewLenses.executionPlanPath
        func docs(_ paths: [String], viewed: [String] = []) -> [ProcessReviewDocument] {
            ProcessReview.documents(paths.map { ($0, $0, nil) }, revision: "r1",
                                    viewed: Dictionary(uniqueKeysWithValues: viewed.map { ($0, "r1") }))
        }
        func lenses(_ input: Input) -> [ProcessReviewLens] { ProcessReviewLenses.options(input).map(\.lens) }
        func best(_ input: Input, chosen: ProcessReviewLens? = nil) -> ProcessReviewLens {
            ProcessReviewLenses.current(ProcessReviewLenses.options(input), chosen: chosen)
        }
        let base = overview("r")
        let routed = ProcessOverview(version: 1, stateRevision: "r", work: nil,
                                     route: [.init(stage: "application-design", decision: "skip", reason: "Sem componentes novos"),
                                             .init(stage: "units-generation", decision: "execute", reason: ""),
                                             .init(stage: "custom-stage", decision: nil, reason: nil)],
                                     units: [], stories: [],
                                     codePlan: .init(unit: "u1", document: "aidlc-docs/construction/plans/u1-code-generation-plan.md",
                                                     done: 4, total: 17, sections: [.init(title: "Modelo", done: 4, total: 4)]),
                                     timeline: [], issues: [], truncated: [])

        // Each stop opens on its best lens, with Documento always last.
        let route = Input(kind: "plan", document: plan, documents: docs([plan]), overview: routed)
        precondition(lenses(route) == [.route, .document] && best(route) == .route, "the plan opens on Rota")
        let design = Input(kind: "design", document: nil, documents: docs([
            "aidlc-docs/inception/application-design/application-design.md", "aidlc-docs/inception/application-design/flow.excalidraw",
            "aidlc-docs/inception/application-design/states.mmd", "aidlc-docs/inception/application-design/prototype/index.html"]))
        precondition(lenses(design) == [.diagrams, .prototype, .document] && best(design) == .diagrams, "the design opens on Diagramas")
        precondition(ProcessReviewLenses.documents(.diagrams, in: design.documents).count == 2 &&
                     ProcessReviewLenses.documents(.prototype, in: design.documents).map(\.path) == ["aidlc-docs/inception/application-design/prototype/index.html"] &&
                     ProcessReviewLenses.documents(.document, in: design.documents).map(\.path) == ["aidlc-docs/inception/application-design/application-design.md"],
                     "each lens lists its own documents")
        let onlyDiagrams = docs(["a.excalidraw"])
        precondition(ProcessReviewLenses.documents(.document, in: onlyDiagrams) == onlyDiagrams, "Documento lists everything when no text document exists")
        let code = Input(kind: "construction-plan", document: "aidlc-docs/construction/plans/u1-code-generation-plan.md",
                         documents: docs(["aidlc-docs/construction/plans/u1-code-generation-plan.md"]), overview: routed)
        precondition(lenses(code) == [.codePlan, .document] && best(code) == .codePlan &&
                     ProcessReviewLenses.codePlan(code)?.done == 4, "the unit plan opens on Plano de código")
        let requirements = Input(kind: "review", document: "r.md", documents: docs(["r.md"]), overview: routed)
        precondition(lenses(requirements) == [.document] && best(requirements) == .document, "other stops open on Documento")
        let unknown = Input(kind: "future-stop", document: nil, documents: [])
        precondition(lenses(unknown) == [.document] && best(unknown) == .document, "an unknown stop still has Documento")

        // A choice holds while it stays available.
        precondition(best(design, chosen: .document) == .document && best(design, chosen: .route) == .diagrams, "choice and fallback")

        // Unreadable data falls back to Documento with the reason.
        let issue = ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [], units: [], stories: [], codePlan: nil, timeline: [],
                                    issues: [.init(source: plan, code: "unreadable-document", message: "O documento não pôde ser lido.")],
                                    truncated: [])
        var broken = route
        broken.overview = issue
        precondition(best(broken) == .document && ProcessReviewLenses.unavailable(ProcessReviewLenses.options(broken)).first?.reason ==
                     "O documento não pôde ser lido.", "an unreadable plan opens Documento with the reason")
        broken.overview = base
        precondition(best(broken) == .document && ProcessReviewLenses.options(broken).first?.reason?.contains("EXECUTE ou SKIP") == true,
                     "a plan without decisions opens Documento with the reason")
        broken.overview = nil
        broken.overviewError = "tempo esgotado"
        precondition(best(broken) == .document && ProcessReviewLenses.options(broken).first?.reason?.contains("tempo esgotado") == true,
                     "a failed reading opens Documento with the reason")
        broken.overviewLoading = true
        broken.overviewError = nil
        precondition(best(broken) == .route, "the first reading keeps the lens, so the center does not jump")
        var other = code
        other.document = "aidlc-docs/construction/plans/u2-code-generation-plan.md"
        precondition(best(other) == .document && ProcessReviewLenses.codePlan(other) == nil, "another unit's plan is not shown")
        other.overview = base
        precondition(ProcessReviewLenses.options(other).first?.reason?.contains("- [ ]") == true, "a plan without steps says why")

        // Rota rows and pending counts.
        let rows = ProcessReviewLenses.route(routed, stageTitles: ["application-design": "Design da aplicação"])
        precondition(rows.map(\.decision) == ["Pular", "Executar", "Sem decisão"] && rows[0].skipped && rows[1].reason == nil &&
                     rows[2].title == "custom-stage", "route rows")
        precondition(rows[0].accessibilityLabel == "Design da aplicação, Pular, Sem componentes novos", "route row label")
        var seen = design
        seen.documents = docs(design.documents.map(\.path), viewed: ["aidlc-docs/inception/application-design/flow.excalidraw"])
        let pending = Dictionary(uniqueKeysWithValues: ProcessReviewLenses.options(seen).map { ($0.lens, $0.pending) })
        precondition(pending == [.diagrams: 1, .prototype: 1, .document: 1], "each lens counts its documents not yet presented")
    }

    private static func units(_ units: [(String, [String])], stories: [ProcessOverview.Story] = [],
                              issues: [ProcessOverview.Issue] = [], truncated: [String] = []) -> ProcessOverview {
        ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [],
                        units: units.map { .init(id: $0.0, name: "Unidade \($0.0)", dependsOn: $0.1, column: "queued",
                                                 interrupted: nil, approvalMissing: nil, stages: []) },
                        stories: stories, codePlan: nil, timeline: [], issues: issues, truncated: truncated)
    }

    private static func verifyDependencies() {
        func graph(_ overview: ProcessOverview) -> ProcessDependencyGraph? { try? ProcessDependencies.graph(overview).get() }
        func reason(_ overview: ProcessOverview) -> String? {
            if case .failure(let unavailable) = ProcessDependencies.graph(overview) { return unavailable.reason }
            return nil
        }
        // catálogo → pagamentos → avisos, catálogo → painel, and an isolated unit.
        let shop = units([("u4", ["u1"]), ("u1", []), ("u2", ["u1"]), ("u3", ["u2"]), ("u5", [])],
                         stories: [.init(id: "US-01", title: "Pagar com Pix", unit: "u2", done: false),
                                   .init(id: "US-02", title: "Pagar com cartão", unit: "u2", done: false),
                                   .init(id: "US-03", title: "Sem unidade", unit: nil, done: false)])
        guard let layered = graph(shop) else { preconditionFailure("a valid graph draws") }
        precondition(layered.layers.map { $0.map(\.id) } == [["u1", "u5"], ["u4", "u2"], ["u3"]],
                     "layers follow dependencies and keep the document order inside a layer")
        precondition(layered.nodes.map(\.number) == [1, 2, 3, 4, 5] && layered.node("u4")?.title == "1. Unidade u4", "numbers follow the document")
        precondition(layered.node("u1")?.unlocks == ["u4", "u2"] && layered.node("u2")?.stories == ["Pagar com Pix", "Pagar com cartão"] &&
                     layered.node("u2")?.storyCount == "2 histórias" && layered.node("u5")?.storyCount == "Sem histórias", "unlocks and stories")
        precondition(layered.path("u2") == ["u1", "u2", "u3"], "the path of a unit has what it waits for and what it unlocks")
        precondition(layered.path("u5") == ["u5"] && layered.node("u5")?.layer == 0, "an isolated unit stands alone in the first layer")
        precondition(layered.path("missing").isEmpty, "an unknown selection has no path")
        precondition(layered.edges.count == 3 && layered.hasEdges, "edges")
        precondition(layered.accessibilityLabel(layered.node("u2")!) ==
                     "3. Unidade u2, camada 2, depende de: Unidade u1, libera: Unidade u3, 2 histórias", "VoiceOver label")
        precondition(layered.names([]) == "nenhuma" && layered.names(["u3", "u1"]) == "Unidade u1, Unidade u3", "names in document order")
        precondition(graph(shop) == layered, "the same reading gives the same graph")

        let flat = graph(units([("a", []), ("b", [])]))
        precondition(flat?.layers.count == 1 && flat?.hasEdges == false, "units without dependencies share one layer")

        // Cycles, unknown units, and unreadable documents never invent an order.
        precondition(reason(units([("a", ["b"]), ("b", ["a"]), ("c", [])])) == "As dependências formam um ciclo.", "cycle")
        precondition(reason(units([("a", ["a"])])) == "As dependências formam um ciclo.", "self dependency")
        precondition(reason(units([("a", ["z"])]))?.contains("z") == true, "unknown unit")
        let goCycle = ProcessOverview.Issue(source: ProcessDependencies.dependenciesPath, code: "dependency-cycle",
                                            message: "As dependências formam um ciclo: a → b → a.")
        precondition(reason(units([("a", []), ("b", [])], issues: [goCycle])) == goCycle.message, "the reader's reason wins")
        let unreadable = ProcessOverview.Issue(source: ProcessDependencies.unitsPath, code: "unreadable-units", message: "Nenhuma unidade.")
        precondition(reason(units([], issues: [unreadable])) == "Nenhuma unidade." &&
                     reason(units([]))?.contains("unit-of-work.md") == true, "no units")
        precondition(reason(units([("a", [])], truncated: ["units"])) != nil, "a truncated list is not drawn as complete")
        let other = ProcessOverview.Issue(source: "aidlc-docs/inception/user-stories/stories.md", code: "unreadable-stories", message: "x")
        precondition(graph(units([("a", [])], issues: [other])) != nil, "an issue in another document does not hide the graph")

        // Thirty units in a chain with branches stay ordered and readable.
        let many = (1...30).map { index in ("u\(index)", index == 1 ? [] : ["u\(index / 2)"]) }
        guard let large = graph(units(many)) else { preconditionFailure("thirty units draw") }
        precondition(large.nodes.count == 30 && large.layers.count == 5 && large.layers.allSatisfy { layer in
            zip(layer, layer.dropFirst()).allSatisfy { $0.number < $1.number }
        }, "thirty units in five ordered layers")

        // The lens follows the graph.
        let lens = ProcessReviewLensInput(kind: "units", document: ProcessDependencies.unitsPath,
                                          documents: ProcessReview.documents([(ProcessDependencies.unitsPath, "Unidades", nil)],
                                                                             revision: "r1", viewed: [:]),
                                          overview: shop)
        precondition(ProcessReviewLenses.options(lens).map(\.lens) == [.dependencies, .document] &&
                     ProcessReviewLenses.current(ProcessReviewLenses.options(lens), chosen: nil) == .dependencies, "units open on Dependências")
        var cyclic = lens
        cyclic.overview = units([("a", ["b"]), ("b", ["a"])])
        precondition(ProcessReviewLenses.current(ProcessReviewLenses.options(cyclic), chosen: nil) == .document &&
                     ProcessReviewLenses.options(cyclic).first?.reason == "As dependências formam um ciclo.",
                     "a cycle opens Documento with the reason")
    }

    private static func verifyFollow() {
        typealias Unit = ProcessOverview.Unit
        func stage(_ id: String, _ status: String, _ approval: String = "pending") -> ProcessOverview.UnitStage {
            .init(stage: id, status: status, approval: approval, source: nil)
        }
        let units: [Unit] = [
            .init(id: "u1", name: "catálogo", dependsOn: [], column: "code-ready", interrupted: nil, approvalMissing: true,
                  stages: [stage("functional-design", "done", "recorded"), stage("code-generation", "done", "missing")]),
            .init(id: "u2", name: "pagamentos", dependsOn: ["u1"], column: "generating", interrupted: nil, approvalMissing: nil,
                  stages: [stage("functional-design", "done", "recorded"), stage("nfr-design", "skipped", "not-required"),
                           stage("code-generation", "current")]),
            .init(id: "u3", name: "avisos", dependsOn: ["u2"], column: "design", interrupted: true, approvalMissing: nil,
                  stages: [stage("functional-design", "done", "recorded")]),
            .init(id: "u4", name: "painel", dependsOn: ["u1"], column: "queue", interrupted: nil, approvalMissing: nil, stages: []),
            .init(id: "u5", name: "relatórios", dependsOn: [], column: "future-column", interrupted: nil, approvalMissing: nil, stages: []),
        ]
        let stories: [ProcessOverview.Story] = [
            .init(id: "US-01", title: "Pagar com Pix", unit: "u2", done: false),
            .init(id: "US-02", title: "Cadastrar produto", unit: "u1", done: true),
            .init(id: "US-03", title: "Sem unidade", unit: nil, done: false),
            .init(id: "US-04", title: "Unidade desconhecida", unit: "u9", done: false),
        ]
        let plan = ProcessOverview.CodePlan(unit: "u2", document: "p.md", done: 7, total: 12, sections: [])
        let overview = ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [], units: units, stories: stories, codePlan: plan,
                                       timeline: [], issues: [], truncated: [])

        // Stories as cards, grouped by the column of their unit.
        let board = ProcessFollow.board(overview)
        precondition(board.lanes.map(\.id) == ["your-turn", "queue", "design", "generating", "code-ready", "future-column"],
                     "the five columns in order, then a column a newer helper sent")
        precondition(board.byStories && board.unassignedStories == 2, "stories are cards; unmapped stories are counted")
        let cards = Dictionary(uniqueKeysWithValues: board.lanes.map { ($0.id, $0.cards.map(\.id)) })
        precondition(cards["generating"] == ["US-01"] && cards["code-ready"] == ["US-02"] && cards["your-turn"] == [] &&
                     cards["design"] == [] && cards["queue"] == [], "story cards follow their unit")
        precondition(board.lanes.first { $0.id == "future-column" }?.title == "future-column", "an unknown column keeps its value")
        let ready = board.lanes.first { $0.id == "code-ready" }!.cards[0]
        precondition(ready.notes == ["Sem registro de aprovação"] &&
                     ready.accessibilityLabel("Código pronto") == "Cadastrar produto, unidade catálogo, Código pronto, Sem registro de aprovação",
                     "a missing approval is written, not colored")

        // Without a readable story map, units are the cards.
        let noStories = ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [], units: units, stories: [], codePlan: nil,
                                        timeline: [], issues: [], truncated: [])
        let unitBoard = ProcessFollow.board(noStories)
        precondition(!unitBoard.byStories && unitBoard.lanes.flatMap(\.cards).count == 5, "a project without stories shows units")
        precondition(unitBoard.lanes.first { $0.id == "design" }?.cards.first?.notes == ["Interrompida"], "an interrupted unit says so")
        precondition(unitBoard.lanes.first { $0.id == "design" }?.cards.first?.accessibilityLabel("Em design") ==
                     "avisos, Em design, Interrompida", "a unit card does not repeat its name")

        // The matrix crosses units and unit stages in text.
        let matrix = ProcessFollow.matrix(overview, stageTitles: ["code-generation": "Código"])
        precondition(matrix.map(\.id) == ["u1", "u2", "u3", "u4", "u5"] && matrix.allSatisfy { $0.cells.count == 5 }, "every unit and stage")
        let paying = matrix[1].cells.map(\.situation)
        precondition(paying == ["Pronta", "Sem registro", "Pulada", "Sem registro", "Em andamento"], "cells: \(paying)")
        precondition(matrix[0].cells[4].text == "Pronta, sem registro de aprovação" && matrix[0].cells[4].stage == "Código" &&
                     matrix[0].cells[0].stage == "Design funcional", "approval and stage titles")

        // Header, progress, and lenses.
        precondition(ProcessFollow.currentUnit(overview)?.id == "u2" && ProcessFollow.title(overview) == "Gerando o código de pagamentos" &&
                     ProcessFollow.title(nil) == "Construction" && ProcessFollow.title(noStories) == "Gerando o código de pagamentos",
                     "the title names the current unit")
        precondition(ProcessFollow.progress(plan) == "7 de 12 passos concluídos", "plan progress")
        let lenses = ProcessFollow.lenses(overview, loading: false, error: nil)
        precondition(lenses.map(\.lens) == [.board, .matrix, .dependencies, .codePlan] && lenses.allSatisfy(\.available) &&
                     ProcessFollow.current(lenses, chosen: nil) == .board, "Quadro first, every lens available")
        let noPlan = ProcessFollow.lenses(noStories, loading: false, error: nil)
        precondition(noPlan.first { $0.lens == .codePlan }?.available == false &&
                     ProcessFollow.current(noPlan, chosen: .codePlan) == .board, "a missing plan falls back to Quadro")
        let empty = ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [], units: [], stories: [], codePlan: nil, timeline: [],
                                    issues: [.init(source: ProcessDependencies.unitsPath, code: "unreadable-units", message: "Nenhuma unidade.")],
                                    truncated: [])
        precondition(ProcessFollow.lenses(empty, loading: false, error: nil).allSatisfy { !$0.available } &&
                     ProcessFollow.lenses(empty, loading: false, error: nil)[0].reason == "Nenhuma unidade.", "no units says why")
        precondition(ProcessFollow.lenses(nil, loading: true, error: nil).allSatisfy(\.available), "the first reading keeps the lenses")
        precondition(ProcessFollow.lenses(nil, loading: false, error: "tempo")[0].reason?.contains("tempo") == true, "a failed reading says why")
        var cyclic = units
        cyclic[0] = .init(id: "u1", name: "catálogo", dependsOn: ["u3"], column: "code-ready", interrupted: nil, approvalMissing: nil, stages: [])
        let loop = ProcessOverview(version: 1, stateRevision: "r", work: nil, route: [], units: cyclic, stories: [], codePlan: nil,
                                   timeline: [], issues: [], truncated: [])
        precondition(ProcessFollow.lenses(loop, loading: false, error: nil).first { $0.lens == .dependencies }?.available == false &&
                     ProcessFollow.lenses(loop, loading: false, error: nil)[0].available, "a cycle hides only Dependências")
    }

    private final class MemoryDrafts: @unchecked Sendable {
        private let lock = NSLock()
        private var rows: [String: String] = [:]
        var store: ReviewCommentsModel.Store {
            ReviewCommentsModel.Store(load: { key in self.lock.withLock { self.rows[key] } },
                                      replace: { payload, key, previous in
                self.lock.withLock {
                    guard self.rows[key] == previous else { return false }
                    self.rows[key] = payload
                    return true
                }
            })
        }
    }

    @MainActor
    private static func verifyComments() {
        let document = """
        # Requisitos

        Intro do documento
        em duas linhas.

        ## Pagamento

        - [ ] Aceitar **Pix**
        1. Cartão de crédito

        | Campo | Regra |
        | --- | --- |
        | valor | positivo |

        ```mermaid
        graph TD; A-->B
        ```
        <!-- nota -->
        """
        let blocks = ReviewComments.blocks(document)
        precondition(blocks.map(\.kind) == [.heading, .paragraph, .heading, .item, .item, .row, .row], "kinds: \(blocks.map(\.kind))")
        precondition(blocks.map(\.text) == ["Requisitos", "Intro do documento em duas linhas.", "Pagamento", "Aceitar Pix",
                                           "Cartão de crédito", "Campo · Regra", "valor · positivo"], "texts: \(blocks.map(\.text))")
        precondition(blocks[3].section == "Pagamento" && blocks[1].section == "Requisitos" && blocks[0].section == nil, "sections")

        // Limits.
        let long = String(repeating: "a", count: 3_000)
        let clipped = ReviewComments.comment(id: "x", document: "r.md", block: blocks[1], body: long, existing: [])
        precondition(clipped?.body.count == ReviewComments.bodyLimit && clipped?.excerpt == blocks[1].excerpt, "the body is clipped")
        precondition(ReviewComments.comment(id: "x", document: "r.md", block: blocks[1], body: "  ", existing: []) == nil, "empty body")
        let full = (0..<ReviewComments.maxComments).compactMap {
            ReviewComments.comment(id: "\($0)", document: "r.md", block: blocks[1], body: "c", existing: [])
        }
        precondition(ReviewComments.comment(id: "y", document: "r.md", block: blocks[1], body: "c", existing: full) == nil, "at most 30")

        // Kept, moved, and removed excerpts in a new revision.
        let kept = ReviewComments.comment(id: "k", document: "r.md", block: blocks[1], body: "Explique melhor.", existing: [])!
        let moved = ReviewComments.comment(id: "m", document: "r.md", block: blocks[3], body: "Inclua o QR.", existing: [])!
        let removed = ReviewComments.comment(id: "r", document: "r.md", block: blocks[4], body: "Parcelas?", existing: [])!
        let other = ReviewComments.comment(id: "o", document: "outro.md", block: blocks[4], body: "Outro", existing: [])!
        let revised = ReviewComments.blocks("# Requisitos\n\nIntro do documento em duas linhas.\n\n## Pagamento\n\nNovo parágrafo.\n\n- Aceitar Pix\n")
        let rebased = ReviewComments.rebase([kept, moved, removed, other], document: "r.md", blocks: revised)
        precondition(rebased.map(\.state) == [.kept, .moved, .changed, .kept] && rebased[1].position == 4 && rebased[3] == other,
                     "kept, moved, changed: \(rebased.map(\.state))")

        // One request with document, section, and excerpt, then the free text.
        let request = ReviewComments.request(ReviewCommentDraft(revision: "r2", comments: rebased, extra: "  Revise o resto.  "))
        precondition(request.hasPrefix("Comentários por trecho:\n1. r.md, seção \"Requisitos\", trecho \"Intro do documento em duas linhas.\": Explique melhor.") &&
                     request.contains("3. r.md, seção \"Pagamento\", trecho \"Cartão de crédito\" (o trecho mudou na revisão atual): Parcelas?") &&
                     request.hasSuffix("\n\nRevise o resto."), request)
        precondition(ReviewComments.request(ReviewCommentDraft(revision: "r", extra: "Só texto")) == "Só texto", "free text alone")
        precondition(ReviewComments.summary(1) == "1 comentário entra no pedido de ajustes." && ReviewComments.summary(0) == nil, "summary")

        // Two windows share the draft; sending claims it once.
        let drafts = MemoryDrafts()
        let key = ReviewComments.key(project: "p", kind: "review", unit: nil)
        let first = ReviewCommentsModel(store: drafts.store)
        let second = ReviewCommentsModel(store: drafts.store)
        first.show(key: key, revision: "r1")
        second.show(key: key, revision: "r1")
        precondition(first.add(id: "a", document: "r.md", block: blocks[1], body: "Um"), "first window adds")
        precondition(second.add(id: "b", document: "r.md", block: blocks[3], body: "Dois"), "second window adds")
        precondition(second.draft?.comments.map(\.id) == ["a", "b"], "the second window keeps the first window's comment")
        first.setExtra("Texto livre")
        precondition(first.draft?.comments.map(\.id) == ["a", "b"] && first.draft?.extra == "Texto livre", "the first window merges")
        guard let claimed = first.claim() else { preconditionFailure("the first claim takes the draft") }
        precondition(claimed.comments.count == 2 && first.draft?.isEmpty == true, "claimed draft")
        precondition(second.claim() == nil && second.error != nil && second.draft?.isEmpty == true,
                     "the other window cannot send the same comments again")
        first.restore(claimed)
        let reopened = ReviewCommentsModel(store: drafts.store)
        reopened.show(key: key, revision: "r1")
        precondition(reopened.draft == claimed, "a failed send restores the draft, and reopening reads it")
        reopened.show(key: key, revision: "r2")
        precondition(reopened.needsRebase, "a new revision waits for a rebase")
        reopened.rebase(["r.md": revised])
        precondition(!reopened.needsRebase && reopened.draft?.revision == "r2" && reopened.draft?.comments.map(\.state) == [.kept, .moved],
                     "the rebase keeps the comments")
        reopened.appendExtra("Trecho da consulta")
        precondition(reopened.draft?.extra == "Texto livre\n\nTrecho da consulta", "an excerpt of the consultation joins the free text")
        reopened.remove("a")
        precondition(reopened.draft?.comments.map(\.id) == ["b"], "remove")
    }

    private static func verifyOverviewDecoding() {
        let json = """
        {"version":1,"stateRevision":"r","route":[{"stage":"units-generation","decision":"execute","reason":"x"}],
         "units":[{"id":"u1","name":"Orders","dependsOn":[],"column":"future-column","stages":[{"stage":"code-generation","status":"done","approval":"missing"}]}],
         "stories":[{"id":"US-01","title":"Pedido","done":false}],"timeline":[{"actor":"person","kind":"approve","title":"Aprovou","source":"receipt"}],
         "issues":[],"truncated":["timeline"],"futureField":true}
        """
        guard let overview = try? JSONDecoder().decode(ProcessOverview.self, from: Data(json.utf8)) else {
            preconditionFailure("overview with unknown values must decode")
        }
        precondition(overview.units.first?.column == "future-column" && overview.work == nil && overview.codePlan == nil &&
                     overview.timeline.first?.at == nil && overview.truncated == ["timeline"], "overview fields")
    }

    private static func verifyRail() {
        func stage(_ id: String, _ phase: String, _ status: String, approval: String = "pending", reason: String? = nil) -> ProcessStage {
            ProcessStage(id: id, phase: phase, title: id.capitalized, scope: "project", status: status, decision: nil,
                         reason: reason, approval: approval, source: nil)
        }
        let stages = [stage("requirements", "inception", "done", approval: "missing"),
                      stage("stories", "inception", "skipped", approval: "not-required", reason: "Uma persona"),
                      stage("planning", "inception", "current"), stage("design", "inception", "undecided"),
                      stage("code", "construction", "planned"), stage("threat-modeling", "construction", "future-status")]
        let phases = ProcessRail.phases(stages, stopOpen: false, turnRunning: true)
        precondition(phases.map(\.id) == ["inception", "construction"] && phases[0].doneCount == 1 && phases[0].isCurrent &&
                     !phases[1].isCurrent, "phases keep their order and count finished stages")
        precondition(phases[0].items.map(\.situation) == [.done, .skipped, .agent, .undecided], "inception situations")
        precondition(phases[1].items.map(\.situation) == [.next, .unrecorded], "unknown status is unrecorded")
        precondition(phases[0].items[0].accessibilityLabel == "Requirements, Pronta, sem registro de aprovação", "missing approval is read aloud")
        precondition(phases[0].items[1].accessibilityLabel == "Stories, Pulada, Uma persona", "skip reason is read aloud")
        precondition(ProcessRail.phases(stages, stopOpen: true, turnRunning: true)[0].items[2].situation == .yourTurn, "an open stop is the person's turn")
        precondition(ProcessRail.phases(stages, stopOpen: false, turnRunning: false)[0].items[2].situation == .stopped, "nothing running")
    }

    // MARK: - Overview model

    struct ReadFailure: LocalizedError {
        var errorDescription: String? { "Falha simulada na leitura." }
    }

    /// A helper whose answers the test releases one by one.
    @MainActor
    final class FakeHelper {
        private(set) var requests: [String] = []
        private var pending: [CheckedContinuation<ProcessOverview, any Error>?] = []

        func load(_ workspace: String) async throws -> ProcessOverview {
            try await withCheckedThrowingContinuation { continuation in
                requests.append(workspace)
                pending.append(continuation)
            }
        }

        var waiting: Int { pending.compactMap { $0 }.count }

        func answer(_ index: Int, _ result: Result<ProcessOverview, any Error>) {
            pending[index]?.resume(with: result)
            pending[index] = nil
        }
    }

    /// A clock that only advances when the test ticks it.
    @MainActor
    final class FakeClock {
        private var sleepers: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var sleeping: Int { sleepers.count }

        func sleep() async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    sleepers[id] = continuation
                }
            } onCancel: {
                Task { @MainActor in self.wake(id, with: .failure(CancellationError())) }
            }
        }

        func tick() {
            for id in Array(sleepers.keys) { wake(id, with: .success(())) }
        }

        private func wake(_ id: UUID, with result: Result<Void, any Error>) {
            sleepers.removeValue(forKey: id)?.resume(with: result)
        }
    }

    @MainActor
    private static func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private static func overview(_ revision: String) -> ProcessOverview {
        ProcessOverview(version: 1, stateRevision: revision, work: nil, route: [], units: [], stories: [], codePlan: nil,
                        timeline: [], issues: [], truncated: [])
    }

    @MainActor
    private static func verifyOverviewModel() async {
        let helper = FakeHelper()
        let clock = FakeClock()
        let model = ProcessOverviewModel(loader: { try await helper.load($0) }, sleeper: { _ in try await clock.sleep() })
        let first = UUID(), second = UUID()

        // Switching projects mid-read drops the late answer of the first one.
        model.show(project: first, workspace: "/a")
        await settle()
        model.show(project: second, workspace: "/b")
        await settle()
        precondition(helper.requests == ["/a", "/b"] && model.snapshot == nil, "both projects requested")
        helper.answer(0, .success(overview("a")))
        await settle()
        precondition(model.snapshot == nil && model.loading, "late answer from another project is dropped")
        helper.answer(1, .success(overview("b")))
        await settle()
        precondition(model.snapshot?.overview.stateRevision == "b" && model.snapshot?.provisional == false && !model.loading, "current answer")

        // An older request that answers after a newer one is dropped too.
        model.reload()
        model.reload()
        await settle()
        helper.answer(3, .success(overview("b3")))
        helper.answer(2, .success(overview("b2")))
        await settle()
        precondition(model.snapshot?.overview.stateRevision == "b3", "older attempt is dropped")

        // An error after success keeps the data and explains the failure.
        model.reload()
        await settle()
        helper.answer(4, .failure(ReadFailure()))
        await settle()
        precondition(model.snapshot?.overview.stateRevision == "b3" && model.error == "Falha simulada na leitura.", "error after success")

        // A visible Construction turn reads on every tick, marked provisional.
        model.update(.init(turnRunning: true, construction: true, visible: true))
        await settle()
        precondition(clock.sleeping == 1 && helper.waiting == 0, "polling waits on the clock")
        clock.tick()
        await settle()
        precondition(helper.requests.count == 6, "one read per tick")
        helper.answer(5, .success(overview("running")))
        await settle()
        precondition(model.snapshot?.provisional == true && model.error == nil, "data read during the turn is provisional")

        // A hidden window stops reading, even when the clock advances.
        model.update(.init(turnRunning: true, construction: true, visible: false))
        await settle()
        clock.tick()
        await settle()
        precondition(clock.sleeping == 0 && helper.requests.count == 6, "hidden window does not read")

        // Inception turns never poll.
        model.update(.init(turnRunning: true, construction: false, visible: true))
        await settle()
        precondition(clock.sleeping == 0, "no polling outside Construction")
        helper.answer(6, .success(overview("shown")))
        await settle()

        // The end of the turn reads once more and confirms the data.
        model.update(.init(turnRunning: true, construction: true, visible: true))
        await settle()
        let before = helper.requests.count
        model.update(.init(turnRunning: false, construction: true, visible: true))
        await settle()
        precondition(clock.sleeping == 0 && helper.requests.count == before + 1, "turn end reads once and stops polling")
        helper.answer(before, .success(overview("confirmed")))
        await settle()
        precondition(model.snapshot == .init(overview: overview("confirmed"), provisional: false), "confirmed after the turn")
    }
}
