import SwiftUI

struct ChatQuestionCard: View {
    let question: ChatQuestionRequest
    var submissionError: String?
    var agentName = "O agente"
    var expiresAt: Date?
    let submit: ([String: String], String?) -> Void

    @State private var answers: [String: String] = [:]
    @State private var customFields: Set<String> = []
    @State private var customDrafts: [String: String] = [:]
    @State private var reviewing = false
    @FocusState private var focusedCustomField: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(reviewing ? "Revise suas respostas" : "\(agentName) tem perguntas", systemImage: "questionmark.bubble")
                .font(AppTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            if let message = question.message { Text(message) }
            Group {
                if let expiresAt {
                    Text("Prazo para responder") + Text(" ") + Text(expiresAt, style: .timer).monospacedDigit()
                } else {
                    Text("Prazo de até \(question.timeout) segundos.")
                }
            }.font(AppTypography.metadata).foregroundStyle(.secondary)
            ForEach(visibleFields) { field in
                VStack(alignment: .leading, spacing: 6) {
                    Text(field.header).font(AppTypography.label).accessibilityAddTraits(.isHeader)
                    Text(field.prompt).fixedSize(horizontal: false, vertical: true)
                    if field.optional == true { Text("Opcional").foregroundStyle(.secondary) }
                    if reviewing {
                        Text(reviewValue(field)).fontWeight(.medium).textSelection(.enabled)
                    } else {
                        controls(field)
                    }
                }
            }
            if let submissionError { Label(submissionError, systemImage: "exclamationmark.circle") }
            HStack {
                if reviewing { Button("Editar") { reviewing = false } }
                if question.form == true {
                    Button("Recusar") { submit([:], "decline") }
                    Button("Cancelar") { submit([:], "cancel") }
                }
                Spacer()
                if reviewing {
                    Button("Enviar respostas") { submit(values, nil) }
                        .buttonStyle(.borderedProminent)
                        .disabled(question.response(values, turn: question.turn) == nil)
                        .accessibilityIdentifier("chat-question-submit")
                } else {
                    Button("Revisar respostas") { reviewing = true }
                        .disabled(question.response(values, turn: question.turn) == nil)
                        .accessibilityIdentifier("chat-question-review")
                }
            }
        }
        .font(AppTypography.detail)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-question")
    }

    private var visibleFields: [ChatQuestionRequest.Field] {
        question.visibleFields(otherSelections: customFields)
    }

    private var values: [String: String] {
        question.visibleAnswers(selections: answers, drafts: customDrafts, otherSelections: customFields)
    }

    private func reviewValue(_ field: ChatQuestionRequest.Field) -> String {
        guard let value = values[field.id] else { return "Sem resposta" }
        guard field.boolean == true else { return value }
        return value == "true" ? "Sim" : "Não"
    }

    private func controls(_ field: ChatQuestionRequest.Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if field.boolean == true {
                Picker(field.header, selection: Binding(get: { answers[field.id] ?? "" }, set: {
                    if $0.isEmpty { answers.removeValue(forKey: field.id) }
                    else { answers[field.id] = $0 }
                })) {
                    Text("Selecione").tag("")
                    Text("Sim").tag("true")
                    Text("Não").tag("false")
                }
            }
            let customSelected = customFields.contains(field.id)
            ForEach(field.options) { option in
                questionOption(option.label, description: option.description,
                               selected: answers[field.id] == option.label && !customSelected) {
                    customFields.remove(field.id)
                    answers[field.id] = option.label
                }
                .accessibilityIdentifier("chat-question-option-\(field.id)-\(option.id)")
            }
            if field.custom && !field.options.isEmpty {
                questionOption("Outro", selected: customSelected) {
                    customFields.insert(field.id)
                    focusedCustomField = field.id
                }
                .accessibilityIdentifier("chat-question-other-\(field.id)")
            }
            if field.custom && (field.options.isEmpty || customSelected) {
                TextField(customSelected ? "Escreva outra resposta" : "Sua resposta",
                          text: Binding(get: { customDrafts[field.id] ?? "" }, set: { value in
                    guard value.utf8.count <= 2000 else { return }
                    customDrafts[field.id] = value
                }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .focused($focusedCustomField, equals: field.id)
                .accessibilityLabel("Sua resposta: \(field.header)")
                .accessibilityIdentifier("chat-question-field-\(field.id)")
            }
            if field.optional == true && !field.options.isEmpty && (answers[field.id] != nil || customSelected) {
                Button("Limpar escolha") {
                    answers.removeValue(forKey: field.id)
                    customFields.remove(field.id)
                }
            }
        }
    }

    private func questionOption(_ label: String, description: String = "", selected: Bool,
                                choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 3) {
                Label(label, systemImage: selected ? "largecircle.fill.circle" : "circle")
                if !description.isEmpty {
                    Text(description).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(WorkspaceButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(label)
        .accessibilityHint(description)
    }
}
