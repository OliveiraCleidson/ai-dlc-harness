import Foundation

/// The five ways the process surface presents the project.
enum ProcessMode: String, Sendable, Equatable, CaseIterable {
    case orient, answer, review, converse, follow

    var title: String {
        switch self {
        case .orient: "Situar-se"
        case .answer: "Responder"
        case .review: "Revisar"
        case .converse: "Conversar"
        case .follow: "Acompanhar"
        }
    }
}

/// What the Situar-se mode explains when it is suggested.
enum ProcessOrientation: String, Sendable, Equatable {
    case recovery, closure, phaseEnd, resume
}

/// Which agent session the side panel uses.
enum ProcessSide: String, Sendable, Equatable {
    /// A read-only consultation that records no decisions.
    case consultation
    /// The execution session of the current turn.
    case execution
}

/// The values the mode policy reads. The workspace derives them from the
/// helper status and the local session; the policy never reads them itself.
struct ProcessSituation: Sendable, Equatable {
    enum Phase: String, Sendable, Equatable {
        case preparation, inception, construction, operations, unknown
    }

    enum Stop: Sendable, Equatable {
        /// `last` marks the last question on screen; `returning` marks an
        /// answer edited from the final review.
        case questions(answered: Int, total: Int, reviewing: Bool, last: Bool = false, returning: Bool = false)
        /// `visual` marks a design stop with its own visual package; `known`
        /// is false for a kind this app cannot approve.
        case approval(kind: String, offersStories: Bool, needsConstructionSession: Bool, visual: Bool = false, known: Bool = true)
    }

    /// Where the written answers of a question stop are.
    enum AnswerDelivery: Sendable, Equatable {
        /// The answers file is being written, or its state is unknown.
        case writing
        /// Written, but the agent was not told yet.
        case written
        /// The agent was told, without confirmation. A managed journey resumes
        /// with the saved answers instead of repeating the notice.
        case uncertain(resume: Bool)
        /// The agent confirmed; the next state of the method is pending.
        case submitted
    }

    /// What happened to an approval the person already sent at this stop.
    enum ApprovalDelivery: Sendable, Equatable {
        /// Stored locally, but the agent never confirmed it.
        case unconfirmed
        /// The Harness saw the approval begin; only the audit can settle it.
        case started
        /// Recorded; the next state of the method is pending.
        case recorded
    }

    var phase: Phase
    var upgradePending = false
    var resourceIssue = false
    var progressUnreadable = false
    var progressDiverged = false
    var closed = false
    var inceptionReady = false
    var stop: Stop?
    /// Whether the stop has a readable document at its current revision.
    var documentReady = true
    /// Whether the agent can be asked to prepare a missing document. When it
    /// cannot, the document is read again instead.
    var documentRecoverable = true
    /// Whether the document of this revision was shown to the person.
    var documentPresented = false
    /// Whether the answer or approval for this stop was already sent.
    var decisionSent = false
    var turnRunning = false
    var vision = false
    var environment = false
    /// The side panel consultation holds the project turn.
    var consultationRunning = false
    /// The workflow session can receive a decision.
    var sessionReady = true
    /// A decision of this stop is being verified or sent.
    var sending = false
    /// A code plan adjustment from the reviewer is pending or being applied.
    var planReviewPending = false
    var approvalDelivery: ApprovalDelivery?
    var answerDelivery: AnswerDelivery?
    /// False when the project needs a newer version of the app.
    var upgradeSupported = true
    /// A publication of the Harness awaits recovery; reading the progress again resumes it.
    var progressPending = false
    /// Construction is under way but its session is not authorized, as after
    /// reopening the project.
    var constructionSessionNeeded = false
    var operationsComplete = false
}

struct ProcessAction: Sendable, Equatable, Identifiable {
    enum ID: String, Sendable, Equatable {
        case reviewUpgrade = "review-upgrade"
        case acceptProgress = "accept-progress"
        case inspectProgress = "inspect-progress"
        case openHandoff = "open-handoff"
        case reopen
        case nextQuestion = "next-question"
        case reviewAnswers = "review-answers"
        case submitAnswers = "submit-answers"
        case prepareDocument = "prepare-document"
        case approve
        case requestAdjustments = "request-adjustments"
        case includeStories = "include-stories"
        case authorizeSession = "authorize-session"
        case authorizeConstruction = "authorize-construction"
        case exitWithArtifacts = "exit-with-artifacts"
        case stopTurn = "stop-turn"
        case resumeConstruction = "resume-construction"
        case confirmPreparation = "confirm-preparation"
        case startPreparation = "start-preparation"
        case resumeStage = "resume-stage"
        case confirmDelivery = "confirm-delivery"
        case reloadDocument = "reload-document"
        case refreshProgress = "refresh-progress"
    }

    let id: ID
    let title: String
    var available = true
    /// Why the action is unavailable, shown next to it.
    var reason: String?
}

/// The suggested mode with its reason, side panel, and actions. The first
/// action is the primary one.
struct ProcessModeDecision: Sendable, Equatable {
    let mode: ProcessMode
    var orientation: ProcessOrientation?
    let reason: String
    let side: ProcessSide
    let actions: [ProcessAction]

    var primary: ProcessAction? { actions.first }
    var awaitsDecision: Bool { mode == .answer || mode == .review }
}

/// A mode the person chose. It lasts while the stop it was chosen at lasts.
struct ProcessModeChoice: Sendable, Equatable {
    let mode: ProcessMode
    let stopKey: String?
}

/// The mode on screen and whether a pending decision needs a notice.
struct ProcessPresentation: Sendable, Equatable {
    let mode: ProcessMode
    let suggestion: ProcessModeDecision
    let isManual: Bool
    /// A new stop arrived while the person was editing in another mode.
    let heldForEditing: Bool
    let pendingDecisionNotice: Bool
}

/// A document the current stop covers.
struct ProcessReviewDocument: Sendable, Equatable, Identifiable {
    let path: String
    let title: String
    /// The digest of the reviewed bytes, when the Harness supplied one.
    let digest: String?
    /// Whether the document was presented at the revision under review.
    var presented = false
    var id: String { path }
}

enum ProcessReview {
    /// The documents of a stop, each marked presented only at the revision it
    /// was shown. A new revision starts unpresented.
    static func documents(_ items: [(path: String, title: String, digest: String?)], revision: String?,
                          viewed: [String: String]) -> [ProcessReviewDocument] {
        var seen: Set<String> = []
        return items.compactMap { item in
            guard seen.insert(item.path).inserted else { return nil }
            return ProcessReviewDocument(path: item.path, title: item.title, digest: item.digest,
                                         presented: revision != nil && viewed[item.path] == revision)
        }
    }

    /// Approval needs every document presented. A stop without documents never is.
    static func allPresented(_ documents: [ProcessReviewDocument]) -> Bool {
        !documents.isEmpty && documents.allSatisfy(\.presented)
    }

    /// The document the center shows: the kept choice, or the first not yet presented.
    static func selection(_ documents: [ProcessReviewDocument], current: String?) -> String? {
        if let current, documents.contains(where: { $0.path == current }) { return current }
        return (documents.first { !$0.presented } ?? documents.first)?.path
    }
}

enum ProcessModePolicy {
    /// Picks the mode from the first row of the policy table that applies.
    static func decide(_ situation: ProcessSituation) -> ProcessModeDecision {
        let wait = orientWait(situation)
        if situation.upgradePending || situation.resourceIssue {
            let review = situation.upgradeSupported ? gated(.reviewUpgrade, "Revisar atualização", wait)
                : unavailable(.reviewUpgrade, "Revisar atualização", "Abra este projeto com uma versão mais recente do aplicativo.")
            return orient(.recovery, "O projeto precisa de uma atualização antes de continuar.", [review])
        }
        if situation.progressPending {
            return orient(.recovery, "Uma publicação do AI-DLC aguarda recuperação.",
                          [gated(.refreshProgress, "Atualizar andamento", wait)])
        }
        if situation.progressDiverged {
            return orient(.recovery, "O andamento do projeto mudou fora do aplicativo.",
                          [gated(.acceptProgress, "Conferir e aceitar o andamento", wait)])
        }
        if situation.progressUnreadable {
            return orient(.recovery, "O arquivo de andamento não pôde ser lido.",
                          [gated(.inspectProgress, "Verificar andamento", wait ?? sessionWait(situation))])
        }
        if situation.closed {
            return orient(.closure, "O AI-DLC foi encerrado com os artefatos.",
                          [action(.openHandoff, "Abrir resumo da entrega"), gated(.reopen, "Reabrir fluxo", wait)])
        }
        if let stop = situation.stop, !situation.decisionSent {
            switch stop {
            case let .questions(answered, total, reviewing, last, returning):
                let stop = QuestionStop(answered: answered, total: total, reviewing: reviewing, last: last, returning: returning)
                return ProcessModeDecision(mode: .answer, reason: "O agente fez perguntas que precisam da sua resposta.",
                                           side: .consultation, actions: answerActions(situation, stop))
            case let .approval(kind, offersStories, needsSession, visual, known):
                let stop = ReviewStop(kind: kind, offersStories: offersStories, needsSession: needsSession, visual: visual, known: known)
                return ProcessModeDecision(mode: .review, reason: "Há um documento esperando a sua aprovação.",
                                           side: .consultation, actions: reviewActions(situation, stop))
            }
        }
        if situation.inceptionReady {
            // Construction is never the default: it needs a deliberate click.
            return orient(.phaseEnd, "Inception está concluída. Escolha como seguir.",
                          [gated(.exitWithArtifacts, "Encerrar com artefatos", wait),
                           gated(.authorizeConstruction, "Iniciar Construction", wait)])
        }
        switch situation.phase {
        case .construction, .operations:
            return ProcessModeDecision(mode: .follow, reason: "O agente constrói as unidades aprovadas.",
                                       side: .execution, actions: followActions(situation, wait))
        case .preparation:
            return ProcessModeDecision(mode: .converse, reason: "A preparação acontece na conversa com o agente.",
                                       side: .consultation, actions: preparationActions(situation))
        case .inception where situation.turnRunning:
            return ProcessModeDecision(mode: .converse, reason: "O agente trabalha na etapa atual.",
                                       side: .consultation, actions: [action(.stopTurn, "Interromper")])
        case .inception, .unknown:
            return orient(.resume, "O trabalho está parado entre etapas.", [gated(.resumeStage, "Retomar etapa", wait ?? sessionWait(situation))])
        }
    }

    /// Applies the person's choice and an edit in progress to the suggestion.
    /// A choice ends when the stop changes; a pending decision is never hidden.
    static func present(_ suggestion: ProcessModeDecision, stopKey: String?, choice: ProcessModeChoice?,
                        editing: ProcessMode?) -> ProcessPresentation {
        var mode = suggestion.mode
        var isManual = false
        var held = false
        if let choice, choice.stopKey == stopKey {
            mode = choice.mode
            isManual = choice.mode != suggestion.mode
        } else if let editing, editing != suggestion.mode {
            mode = editing
            held = true
        }
        return ProcessPresentation(mode: mode, suggestion: suggestion, isManual: isManual, heldForEditing: held,
                                   pendingDecisionNotice: suggestion.awaitsDecision && mode != suggestion.mode)
    }

    private struct QuestionStop {
        let answered: Int
        let total: Int
        let reviewing: Bool
        let last: Bool
        let returning: Bool
    }

    /// Every send holds the project turn, so these reasons block all of them.
    private static func sendBlock(_ situation: ProcessSituation) -> String? {
        if !situation.sessionReady { return "A sessão do agente ainda não está pronta para receber a decisão." }
        if situation.consultationRunning { return "A consulta ao agente está respondendo. Aguarde o fim da resposta." }
        if situation.sending { return "Enviando a decisão." }
        return nil
    }

    /// Lifecycle actions wait for the agent and for the previous action.
    private static func orientWait(_ situation: ProcessSituation) -> String? {
        if situation.turnRunning { return "O agente está respondendo. Aguarde o fim do turno." }
        if situation.sending { return "Atualizando o andamento do projeto." }
        return nil
    }

    /// Resuming and inspecting write to the agent, so they need its session.
    private static func sessionWait(_ situation: ProcessSituation) -> String? {
        situation.sessionReady ? nil : "A sessão do agente ainda não está pronta."
    }

    /// Acompanhar: interrupt a turn, authorize the session first when it is
    /// missing, and offer closing only once Operations is complete.
    private static func followActions(_ situation: ProcessSituation, _ wait: String?) -> [ProcessAction] {
        if situation.turnRunning { return [action(.stopTurn, "Interromper")] }
        let resume = gated(.resumeConstruction, "Retomar etapa", wait ?? sessionWait(situation))
        let exit = gated(.exitWithArtifacts, "Encerrar com artefatos", wait)
        if situation.constructionSessionNeeded {
            return [gated(.authorizeSession, "Autorizar sessão de Construction", wait), exit]
        }
        return situation.operationsComplete ? [exit, resume] : [resume]
    }

    private static func gated(_ id: ProcessAction.ID, _ title: String, _ wait: String?) -> ProcessAction {
        wait.map { unavailable(id, title, $0) } ?? action(id, title)
    }

    private static func answerActions(_ situation: ProcessSituation, _ stop: QuestionStop) -> [ProcessAction] {
        let wait = sendBlock(situation)
        switch situation.answerDelivery {
        case .writing:
            return [action(.reloadDocument, "Atualizar respostas")]
        case .written:
            return [gated(.confirmDelivery, "Confirmar envio", wait)]
        case let .uncertain(resume):
            return [gated(.confirmDelivery, resume ? "Retomar com respostas salvas" : "Confirmar envio", wait)]
        case .submitted:
            return [unavailable(.submitAnswers, "Enviar respostas", "Respostas gravadas. Aguarde a revisão da etapa.")]
        case nil:
            break
        }
        guard situation.documentReady, stop.total > 0 else {
            let first = situation.documentRecoverable
                ? gated(.prepareDocument, "Pedir ao agente para preparar as perguntas", wait)
                : action(.reloadDocument, "Reler perguntas")
            return [first, unavailable(.submitAnswers, "Enviar respostas", "As perguntas ainda não estão disponíveis.")]
        }
        // The final review is the only place answers are sent from.
        if stop.reviewing {
            return [gated(.submitAnswers, "Enviar respostas", wait)]
        }
        let missing = stop.total - min(stop.answered, stop.total)
        let review = stop.returning ? "Voltar à revisão" : "Revisar respostas"
        let next = stop.last || stop.returning ? nil : action(.nextQuestion, "Próxima")
        if missing > 0 {
            let pending = missing == 1 ? "Falta 1 resposta." : "Faltam \(missing) respostas."
            return [next, unavailable(.reviewAnswers, review, pending)].compactMap { $0 }
        }
        return [action(.reviewAnswers, review), next].compactMap { $0 }
    }

    private struct ReviewStop {
        let kind: String
        let offersStories: Bool
        let needsSession: Bool
        let visual: Bool
        let known: Bool

        var approveTitle: String {
            if kind == "construction-plan" { return "Aprovar plano e continuar" }
            return kind == "design" && visual ? "Aprovar design" : "Aprovar e continuar"
        }
    }

    private static func reviewActions(_ situation: ProcessSituation, _ stop: ReviewStop) -> [ProcessAction] {
        let approve = stop.approveTitle
        let wait = sendBlock(situation)
        switch situation.approvalDelivery {
        case .unconfirmed:
            return [gated(.confirmDelivery, "Confirmar envio da aprovação", wait)]
        case .started:
            return [unavailable(.approve, approve, "O envio da aprovação foi iniciado. Confira a auditoria e atualize o andamento.")]
        case .recorded:
            return [unavailable(.approve, approve, "Decisão enviada. Aguardando o próximo estado do AI-DLC.")]
        case nil:
            break
        }
        guard situation.documentReady else {
            return [gated(.prepareDocument, "Pedir ao agente para preparar o documento", wait),
                    unavailable(.approve, approve, "O documento desta etapa ainda não está disponível.")]
        }
        var actions: [ProcessAction] = []
        if stop.needsSession {
            actions.append(action(.authorizeSession, "Autorizar sessão de Construction"))
            actions.append(unavailable(.approve, approve, "Autorize a sessão de Construction para aprovar."))
        } else if !stop.known {
            actions.append(unavailable(.approve, approve, "Esta versão do app não conhece esta etapa. Use a consulta para orientar o agente."))
        } else if !situation.documentPresented {
            actions.append(unavailable(.approve, approve, "Abra os documentos desta revisão antes de aprovar."))
        } else if situation.planReviewPending {
            actions.append(unavailable(.approve, approve, "Aplique ou descarte a proposta do revisor antes de aprovar."))
        } else if let wait {
            actions.append(unavailable(.approve, approve, wait))
        } else {
            actions.append(action(.approve, approve))
        }
        // A code plan is adjusted with the reviewer or in the file, never by the agent that may write code.
        if stop.kind != "construction-plan" {
            actions.append(gated(.requestAdjustments, "Pedir ajustes", wait))
        }
        if stop.offersStories && stop.known {
            actions.append(stop.needsSession || !situation.documentPresented
                           ? unavailable(.includeStories, "Incluir histórias", "Abra os documentos desta revisão antes de decidir.")
                           : gated(.includeStories, "Incluir histórias", wait))
        }
        if stop.needsSession && situation.inceptionReady {
            actions.append(action(.exitWithArtifacts, "Encerrar com artefatos"))
        }
        return actions
    }

    /// Preparing comes first while a document is missing; starting Inception
    /// needs both. Nothing is sent while the agent is answering.
    private static func preparationActions(_ situation: ProcessSituation) -> [ProcessAction] {
        let wait = situation.turnRunning ? "O agente está respondendo. Aguarde o fim do turno." : nil
        let missing = [situation.vision ? nil : "vision.md", situation.environment ? nil : "tech-env.md"].compactMap { $0 }
        guard missing.isEmpty else {
            return [gated(.startPreparation, "Preparar projeto", wait),
                    unavailable(.confirmPreparation, "Revisar e iniciar Inception",
                                "Falta preparar " + missing.joined(separator: " e ") + ".")]
        }
        return [gated(.confirmPreparation, "Revisar e iniciar Inception", wait)]
    }

    private static func orient(_ orientation: ProcessOrientation, _ reason: String,
                               _ actions: [ProcessAction]) -> ProcessModeDecision {
        ProcessModeDecision(mode: .orient, orientation: orientation, reason: reason, side: .consultation, actions: actions)
    }

    private static func action(_ id: ProcessAction.ID, _ title: String) -> ProcessAction {
        ProcessAction(id: id, title: title)
    }

    private static func unavailable(_ id: ProcessAction.ID, _ title: String, _ reason: String) -> ProcessAction {
        ProcessAction(id: id, title: title, available: false, reason: reason)
    }
}
