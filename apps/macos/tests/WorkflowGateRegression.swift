import Foundation

enum WorkflowGateRegression {
    static func verify() {
        let inception = ["reverse-engineering", "review", "stories", "plan", "design", "units"]
        let construction = ["functional-design", "nfr-requirements", "nfr-design", "infrastructure-design",
                            "construction-plan", "code", "build-and-test"]
        precondition(Set(WorkflowGateCatalog.knownKinds) == Set(inception + construction), "every stop of Reference 1 has an entry")
        for kind in inception + construction {
            guard let entry = WorkflowGateCatalog.entry(kind) else { preconditionFailure("missing \(kind)") }
            precondition(entry.phase == (construction.contains(kind) ? .construction : .inception), "\(kind) phase")
            precondition(!entry.title.isEmpty && entry.title != WorkflowGateCatalog.title("invented"), "\(kind) title")
            let text = WorkflowGateCatalog.approvalText(kind: kind, document: "docs/\(kind).md", revision: "rev-\(kind)", unit: "u1-orders")
            precondition(text?.hasPrefix("Aprovo explicitamente") == true, "\(kind) approval")
            precondition(text?.contains("rev-\(kind)") == true, "\(kind) approval names the revision")
            if kind != "design" { precondition(text?.contains("docs/\(kind).md") == true, "\(kind) approval names the document") }
            if construction.contains(kind) && kind != "construction-plan" {
                precondition(text?.contains("da unidade u1-orders") == true, "\(kind) approval names the unit")
            }
            precondition(WorkflowGateCatalog.approvalText(kind: kind, document: "doc.md", revision: "") == nil, "\(kind) needs a revision")
        }
        // Texts the fixtures and the audit already recognize keep their prefixes.
        precondition(WorkflowGateCatalog.approvalText(kind: "review", document: WorkflowGateCatalog.requirementsPath, revision: "r")!
            .hasPrefix("Aprovo explicitamente os requisitos de "))
        precondition(WorkflowGateCatalog.approvalText(kind: "review", document: WorkflowGateCatalog.requirementsPath, revision: "r",
                                                      includeStories: true)!.contains("incluir a etapa User Stories"))
        precondition(WorkflowGateCatalog.approvalText(kind: "construction-plan", document: "p.md", revision: "r")!
            .hasPrefix("Aprovo explicitamente o plano desta unidade"))
        precondition(WorkflowGateCatalog.approvalText(kind: "design", document: "", revision: "r")!
            .contains("<!-- aidlc-design-approved:r -->"))
        // An unknown stop never produces an approval, even with a document and revision.
        precondition(WorkflowGateCatalog.entry("invented-stop") == nil)
        precondition(WorkflowGateCatalog.approvalText(kind: "invented-stop", document: "doc.md", revision: "r") == nil)
        precondition(WorkflowGateCatalog.approvalText(kind: "questions", document: "doc.md", revision: "r") == nil)
        precondition(WorkflowGateCatalog.approvalText(kind: "functional-design", document: nil, revision: "r") == nil)
        precondition(WorkflowGateCatalog.title("invented-stop") == "Revisar etapa")
        precondition(WorkflowGateCatalog.title("questions") == "Responder perguntas")
        precondition(WorkflowGateCatalog.title("questions", preparingQuestions: true) == "Preparar perguntas")
        precondition(WorkflowGateCatalog.adjustmentText(document: "a.md", revision: "r", changes: "mudar") == "Solicito ajustes em a.md, revisão r: mudar")
        print("Paradas: tabela cobre as 13 aprovações do v1, textos nomeiam revisão e unidade, tipo desconhecido não aprova.")
    }
}
