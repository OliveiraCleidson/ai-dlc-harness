import Foundation

struct ChatQuestionRequest: Codable, Equatable, Identifiable {
    struct Option: Codable, Equatable, Identifiable {
        let label: String
        let description: String
        var id: String { label }
    }

    struct Field: Codable, Equatable, Identifiable {
        let id: String
        let header: String
        let prompt: String
        let options: [Option]
        let custom: Bool
        var optional: Bool? = nil
        var boolean: Bool? = nil
        var hideWhenOtherSelectedFor: String? = nil

        func accepts(_ value: String) -> Bool {
            if boolean == true { return value == "true" || value == "false" }
            return boundedQuestionText(value, max: 2000) && (custom || options.contains { $0.label == value })
        }
    }

    let version: Int
    let id: String
    let turn: String
    let fields: [Field]
    let timeout: Int
    var form: Bool? = nil
    var message: String? = nil

    func visibleFields(otherSelections: Set<String>) -> [Field] {
        fields.filter { field in
            guard field.optional == true, let choice = field.hideWhenOtherSelectedFor else { return true }
            return !otherSelections.contains(choice)
        }
    }

    func visibleAnswers(selections: [String: String], drafts: [String: String],
                        otherSelections: Set<String>) -> [String: String] {
        visibleFields(otherSelections: otherSelections).reduce(into: [:]) { answers, field in
            let usesDraft = field.custom && (field.options.isEmpty || otherSelections.contains(field.id))
            guard let value = (usesDraft ? drafts : selections)[field.id] else { return }
            if field.optional == true && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            answers[field.id] = value
        }
    }

    var isValid: Bool {
        version == 1 && boundedQuestionText(id, max: 128) && !id.contains("\0") &&
        boundedQuestionText(turn, max: 128) && (1...120).contains(timeout) &&
        (1...5).contains(fields.count) && Set(fields.map(\.id)).count == fields.count && fields.allSatisfy { field in
            boundedQuestionText(field.id, max: 128) && !field.id.contains("\0") &&
            boundedQuestionText(field.header, max: 160) && boundedQuestionText(field.prompt, max: 2000) &&
            field.options.count <= 8 && (!field.options.isEmpty || field.custom || field.boolean == true) &&
            Set(field.options.map(\.label)).count == field.options.count &&
            field.options.allSatisfy { boundedQuestionText($0.label, max: 160) && $0.description.utf8.count <= 800 }
        }
    }

    func response(_ values: [String: String], turn current: String?, action: String? = nil) -> ChatQuestionResponse? {
        guard turn == current, isValid else { return nil }
        if action == "decline" || action == "cancel" {
            guard form == true, values.isEmpty else { return nil }
            return .init(version: version, id: id, turn: turn, values: [:], action: action)
        }
        let ids = Set(fields.map(\.id))
        guard action == nil, Set(values.keys).isSubset(of: ids),
              fields.allSatisfy({ field in
                  values[field.id].map(field.accepts) ?? (field.optional == true)
              }) else { return nil }
        return .init(version: version, id: id, turn: turn, values: values)
    }
}

private func boundedQuestionText(_ value: String, max: Int) -> Bool {
    value.utf8.count <= max && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

struct ChatQuestionResponse: Codable, Equatable {
    let version: Int
    let id: String
    let turn: String
    let values: [String: String]
    var action: String? = nil
}

struct ChatQuestionReceipt: Equatable, Identifiable {
    enum Persistence {
        case notApplicable, saving, saved, failed
    }

    enum State: String {
        case reserved, written, withdrawn, expired, uncertain, decline, cancel

        var title: String {
            switch self {
            case .reserved: "Enviando respostas…"
            case .written: "Respostas entregues à conexão do agente."
            case .withdrawn: "O agente encerrou a pergunta."
            case .expired: "O prazo da pergunta terminou."
            case .uncertain: "Entrega das respostas sem confirmação."
            case .decline: "Formulário recusado."
            case .cancel: "Formulário cancelado."
            }
        }
    }

    let id: String
    let state: State
    let messageID: UUID
    var persistence: Persistence = .notApplicable
}
