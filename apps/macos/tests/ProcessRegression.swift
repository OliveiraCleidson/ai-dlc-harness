import Foundation

@main
struct ProcessRegression {
    static func main() {
        verifyPolicyTable()
        verifyRefusedActions()
        verifyPresentation()
        verifyOverviewDecoding()
        print("process: mode policy, actions, presentation, and overview decoding")
    }

    private typealias Situation = ProcessSituation

    private static func approval(_ kind: String = "review", stories: Bool = false, session: Bool = false) -> Situation.Stop {
        .approval(kind: kind, offersStories: stories, needsConstructionSession: session)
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
            ("5 inception ready", Situation(phase: .inception, inceptionReady: true), .orient, .phaseEnd, .consultation, .authorizeConstruction),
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
        precondition(end.actions.map(\.id) == [.authorizeConstruction, .exitWithArtifacts], "phase end offers both ways")
        let closed = ProcessModePolicy.decide(Situation(phase: .construction, closed: true))
        precondition(closed.actions.map(\.id) == [.openHandoff, .reopen], "closure offers reopening")
        let stories = ProcessModePolicy.decide(Situation(phase: .inception, stop: approval(stories: true), documentPresented: true))
        precondition(stories.actions.map(\.id) == [.approve, .requestAdjustments, .includeStories], "requirements offer stories")
    }

    /// Actions the bar shows but refuses, each with the reason it gives.
    private static func verifyRefusedActions() {
        func action(_ situation: Situation, _ id: ProcessAction.ID) -> ProcessAction {
            guard let found = ProcessModePolicy.decide(situation).actions.first(where: { $0.id == id }) else {
                preconditionFailure("missing \(id)")
            }
            return found
        }
        let unpresented = action(Situation(phase: .inception, stop: approval()), .approve)
        precondition(!unpresented.available && unpresented.reason?.contains("Abra o documento") == true, "approval before presenting")
        let presented = action(Situation(phase: .inception, stop: approval(), documentPresented: true), .approve)
        precondition(presented.available && presented.reason == nil, "approval after presenting")
        let missing = action(Situation(phase: .inception, stop: approval("stories"), documentReady: false, documentPresented: true), .approve)
        precondition(!missing.available && missing.reason?.contains("não está disponível") == true, "approval without document")
        let session = action(Situation(phase: .construction, stop: approval("construction-plan", session: true), documentPresented: true), .approve)
        precondition(!session.available && session.reason?.contains("Autorize a sessão") == true, "code plan without session")
        let unanswered = action(Situation(phase: .inception, stop: .questions(answered: 2, total: 3, reviewing: false)), .submitAnswers)
        precondition(!unanswered.available && unanswered.reason == "Falta 1 resposta.", "sending with an unanswered question")
        let several = action(Situation(phase: .inception, stop: .questions(answered: 0, total: 3, reviewing: false)), .submitAnswers)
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
}
