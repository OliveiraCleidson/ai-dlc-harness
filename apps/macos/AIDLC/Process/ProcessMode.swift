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
        case questions(answered: Int, total: Int, reviewing: Bool)
        case approval(kind: String, offersStories: Bool, needsConstructionSession: Bool)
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
    /// Whether the document of this revision was shown to the person.
    var documentPresented = false
    /// Whether the answer or approval for this stop was already sent.
    var decisionSent = false
    var turnRunning = false
    var vision = false
    var environment = false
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
        case resumeStage = "resume-stage"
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

enum ProcessModePolicy {
    /// Picks the mode from the first row of the policy table that applies.
    static func decide(_ situation: ProcessSituation) -> ProcessModeDecision {
        if situation.upgradePending || situation.resourceIssue {
            return orient(.recovery, "O projeto precisa de uma atualização antes de continuar.",
                          [action(.reviewUpgrade, "Revisar atualização")])
        }
        if situation.progressDiverged {
            return orient(.recovery, "O andamento do projeto mudou fora do aplicativo.",
                          [action(.acceptProgress, "Conferir e aceitar o andamento")])
        }
        if situation.progressUnreadable {
            return orient(.recovery, "O arquivo de andamento não pôde ser lido.",
                          [action(.inspectProgress, "Verificar andamento")])
        }
        if situation.closed {
            return orient(.closure, "O AI-DLC foi encerrado com os artefatos.",
                          [action(.openHandoff, "Abrir resumo da entrega"), action(.reopen, "Reabrir")])
        }
        if let stop = situation.stop, !situation.decisionSent {
            switch stop {
            case let .questions(answered, total, reviewing):
                return ProcessModeDecision(mode: .answer, reason: "O agente fez perguntas que precisam da sua resposta.",
                                           side: .consultation, actions: answerActions(situation, answered, total, reviewing))
            case let .approval(_, offersStories, needsSession):
                return ProcessModeDecision(mode: .review, reason: "Há um documento esperando a sua aprovação.",
                                           side: .consultation,
                                           actions: reviewActions(situation, offersStories: offersStories, needsSession: needsSession))
            }
        }
        if situation.inceptionReady {
            return orient(.phaseEnd, "Inception está concluída. Escolha como seguir.",
                          [action(.authorizeConstruction, "Iniciar Construction"), action(.exitWithArtifacts, "Encerrar com artefatos")])
        }
        switch situation.phase {
        case .construction, .operations:
            let primary = situation.turnRunning ? action(.stopTurn, "Interromper") : action(.resumeConstruction, "Retomar")
            return ProcessModeDecision(mode: .follow, reason: "O agente constrói as unidades aprovadas.",
                                       side: .execution, actions: [primary])
        case .preparation:
            return ProcessModeDecision(mode: .converse, reason: "A preparação acontece na conversa com o agente.",
                                       side: .consultation, actions: [preparationAction(situation)])
        case .inception where situation.turnRunning:
            return ProcessModeDecision(mode: .converse, reason: "O agente trabalha na etapa atual.",
                                       side: .consultation, actions: [action(.stopTurn, "Interromper")])
        case .inception, .unknown:
            return orient(.resume, "O trabalho está parado entre etapas.", [action(.resumeStage, "Retomar etapa")])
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

    private static func answerActions(_ situation: ProcessSituation, _ answered: Int, _ total: Int,
                                      _ reviewing: Bool) -> [ProcessAction] {
        guard situation.documentReady, total > 0 else {
            return [action(.prepareDocument, "Pedir ao agente para preparar o documento"),
                    unavailable(.submitAnswers, "Enviar respostas", "As perguntas ainda não estão disponíveis.")]
        }
        let missing = total - min(answered, total)
        let pending = missing == 1 ? "Falta 1 resposta." : "Faltam \(missing) respostas."
        if missing > 0 {
            return [action(.nextQuestion, "Próxima pergunta"), unavailable(.submitAnswers, "Enviar respostas", pending)]
        }
        if !reviewing {
            return [action(.reviewAnswers, "Revisar respostas"), action(.submitAnswers, "Enviar respostas")]
        }
        return [action(.submitAnswers, "Enviar respostas")]
    }

    private static func reviewActions(_ situation: ProcessSituation, offersStories: Bool,
                                      needsSession: Bool) -> [ProcessAction] {
        guard situation.documentReady else {
            return [action(.prepareDocument, "Pedir ao agente para preparar o documento"),
                    unavailable(.approve, "Aprovar", "O documento desta etapa ainda não está disponível.")]
        }
        var actions: [ProcessAction] = []
        if needsSession {
            actions.append(action(.authorizeSession, "Autorizar sessão"))
            actions.append(unavailable(.approve, "Aprovar", "Autorize a sessão de Construction para aprovar o plano."))
        } else if !situation.documentPresented {
            actions.append(unavailable(.approve, "Aprovar", "Abra o documento desta revisão antes de aprovar."))
        } else {
            actions.append(action(.approve, "Aprovar"))
        }
        actions.append(action(.requestAdjustments, "Pedir ajustes"))
        if offersStories {
            actions.append(action(.includeStories, "Incluir histórias"))
        }
        return actions
    }

    private static func preparationAction(_ situation: ProcessSituation) -> ProcessAction {
        let missing = [situation.vision ? nil : "vision.md", situation.environment ? nil : "tech-env.md"].compactMap { $0 }
        guard missing.isEmpty else {
            return unavailable(.confirmPreparation, "Revisar e iniciar Inception",
                               "Falta preparar " + missing.joined(separator: " e ") + ".")
        }
        return action(.confirmPreparation, "Revisar e iniciar Inception")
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
