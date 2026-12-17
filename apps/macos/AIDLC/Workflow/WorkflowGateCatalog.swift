import Foundation

/// Names and words each AI-DLC stop the Harness can emit. The Harness decides
/// admission. This table only presents the stop, and offers approval only for
/// kinds it knows.
enum WorkflowGateCatalog {
    enum Phase: Sendable { case inception, construction }

    struct Entry: Equatable, Sendable {
        let title: String
        let subject: String
        /// Main document used when the Harness does not name one.
        let document: String?
        let phase: Phase
        /// Approval stays blocked until the reviewed documents were presented.
        let requiresViewing: Bool
    }

    static let questions = "questions"
    static let constructionPlan = "construction-plan"

    nonisolated static let requirementsPath = "aidlc-docs/inception/requirements/requirements.md"

    private static let entries: [String: Entry] = [
        "reverse-engineering": Entry(title: "Revisar engenharia reversa", subject: "a engenharia reversa",
                                     document: "aidlc-docs/inception/reverse-engineering/business-overview.md",
                                     phase: .inception, requiresViewing: true),
        "review": Entry(title: "Revisar requisitos", subject: "os requisitos", document: requirementsPath,
                        phase: .inception, requiresViewing: false),
        "stories": Entry(title: "Revisar histórias de usuário", subject: "as histórias de usuário",
                         document: "aidlc-docs/inception/user-stories/stories.md", phase: .inception, requiresViewing: true),
        "plan": Entry(title: "Revisar plano", subject: "o plano do workflow",
                      document: "aidlc-docs/inception/plans/execution-plan.md", phase: .inception, requiresViewing: false),
        "design": Entry(title: "Revisar design", subject: "o design da aplicação",
                        document: "aidlc-docs/inception/application-design/application-design.md",
                        phase: .inception, requiresViewing: true),
        "units": Entry(title: "Revisar unidades", subject: "a divisão em unidades",
                       document: "aidlc-docs/inception/application-design/unit-of-work.md", phase: .inception, requiresViewing: false),
        "functional-design": Entry(title: "Revisar design funcional", subject: "o design funcional", document: nil,
                                   phase: .construction, requiresViewing: true),
        "nfr-requirements": Entry(title: "Revisar requisitos não funcionais", subject: "os requisitos não funcionais", document: nil,
                                  phase: .construction, requiresViewing: true),
        "nfr-design": Entry(title: "Revisar design não funcional", subject: "o design não funcional", document: nil,
                            phase: .construction, requiresViewing: true),
        "infrastructure-design": Entry(title: "Revisar design de infraestrutura", subject: "o design de infraestrutura", document: nil,
                                       phase: .construction, requiresViewing: true),
        constructionPlan: Entry(title: "Revisar plano de geração de código", subject: "o plano de geração de código", document: nil,
                                phase: .construction, requiresViewing: true),
        "code": Entry(title: "Revisar código gerado", subject: "o resumo do código gerado", document: nil,
                      phase: .construction, requiresViewing: true),
        "build-and-test": Entry(title: "Revisar build e testes", subject: "o resultado de build e testes",
                                document: "aidlc-docs/construction/build-and-test/build-and-test-summary.md",
                                phase: .construction, requiresViewing: true),
    ]

    /// Every approval kind the app can present.
    static var knownKinds: [String] { entries.keys.sorted() }

    static func entry(_ kind: String) -> Entry? { entries[kind] }

    static func title(_ kind: String, preparingQuestions: Bool = false) -> String {
        if kind == questions { return preparingQuestions ? "Preparar perguntas" : "Responder perguntas" }
        return entries[kind]?.title ?? "Revisar etapa"
    }

    /// The message that records an explicit approval, or nil when this app
    /// does not know the stop and must not offer approval.
    static func approvalText(kind: String, document: String?, revision: String, unit: String? = nil,
                             includeStories: Bool = false) -> String? {
        guard let entry = entries[kind], let document, !revision.isEmpty else { return nil }
        switch kind {
        case "design":
            return "Aprovo explicitamente o design da aplicação na revisão \(revision). " +
                "Registre a decisão em aidlc-docs/audit.md, incluindo em linha própria <!-- aidlc-design-approved:\(revision) -->. " +
                "Reaproveite a decisão se já estiver registrada. Prossiga apenas nas etapas aplicáveis de Inception e pare antes de Construction."
        case constructionPlan:
            return "Aprovo explicitamente o plano desta unidade em \(document), revisão \(revision). " +
                "Registre a aprovação em aidlc-docs/audit.md, siga apenas o plano desta unidade e pare na próxima revisão humana."
        case "review" where includeStories:
            return "Aprovo explicitamente os requisitos de \(document), revisão \(revision), e escolho incluir a etapa User Stories."
        default:
            break
        }
        switch entry.phase {
        case .inception:
            return "Aprovo explicitamente \(entry.subject) de \(document), revisão \(revision). " +
                "Registre a aprovação em aidlc-docs/audit.md e prossiga apenas nas etapas aplicáveis de Inception."
        case .construction:
            let scope = unit.map { " da unidade \($0)" } ?? ""
            return "Aprovo explicitamente \(entry.subject)\(scope) em \(document), revisão \(revision). " +
                "Registre a aprovação em aidlc-docs/audit.md e siga até a próxima revisão humana."
        }
    }

    static func adjustmentText(document: String?, revision: String, changes: String) -> String {
        let target = document.map { "\($0), revisão \(revision)" } ?? "a etapa atual, revisão \(revision)"
        return "Solicito ajustes em \(target): \(changes)"
    }
}
