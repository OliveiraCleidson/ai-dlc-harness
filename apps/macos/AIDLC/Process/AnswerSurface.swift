import AppKit
import SwiftUI

/// The Responder mode: the question list, the current question with the
/// height it needs, the final review, and the decision bar. Drafts and
/// sending stay in `WorkflowDecision`; the workspace supplies the actions.
struct AnswerSurface<Notes: View>: View {
    let title: String
    let detail: String
    /// The batch on screen belongs to this stop and is open for editing.
    let editing: Bool
    /// The batch of this stop is being read.
    let reading: Bool
    @ObservedObject var decision: WorkflowDecision
    let actions: [ProcessAction]
    let perform: (ProcessAction.ID) -> Void
    @ViewBuilder var notes: () -> Notes

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var detailFocused: Bool
    @State private var unusedChanges = ""

    private var index: Int { min(decision.questionNavigation.index, max(decision.pending.count - 1, 0)) }
    private var question: WorkflowDecision.Question? { decision.pending.dropFirst(index).first }
    private var firstMissing: Int? { decision.pending.firstIndex { !decision.isAnswered($0) } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(AppTypography.metadata)
                    .foregroundStyle(.secondary)
                if editing { progress }
                notes()
                    .font(AppTypography.detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if editing, let question {
                GeometryReader { geometry in
                    if geometry.size.width >= 640 {
                        HStack(spacing: 0) {
                            questionList.frame(width: 230)
                            Divider()
                            content(question)
                        }
                    } else {
                        content(question)
                    }
                }
                .background(AnswerKeys(handle: handleKey))
            } else {
                Spacer(minLength: 0)
            }
            DecisionBar(actions: actions, changes: $unusedChanges, perform: perform, sendChanges: { false })
                .disabled(reading)
        }
    }

    // MARK: Parts

    private var progress: some View {
        let total = decision.pending.count
        let answered = decision.answeredCount
        return HStack(spacing: 8) {
            Label("\(answered) de \(total) respondidas", systemImage: "list.bullet.clipboard")
                .font(AppTypography.detail)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("workflow-answer-progress")
            ProgressView(value: Double(answered), total: Double(max(total, 1)))
                .frame(maxWidth: 220)
                .accessibilityHidden(true)
        }
    }

    private var questionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(decision.pending.enumerated()), id: \.element.id) { position, item in
                    let answered = decision.isAnswered(item)
                    let current = position == index && !decision.questionNavigation.reviewing
                    Button { decision.showQuestion(position) } label: {
                        Label {
                            Text("\(position + 1). \(Self.summary(item.text))")
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        } icon: {
                            Image(systemName: answered ? "checkmark.circle.fill" : "circle")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(WorkspaceButtonStyle(selected: current))
                    .disabled(decision.busy)
                    .accessibilityLabel("Pergunta \(position + 1)")
                    .accessibilityValue(answered ? "Respondida" : "Pendente")
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("workflow-question-\(item.id)")
                }
            }
            .font(AppTypography.detail)
            .padding(10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Perguntas")
    }

    @ViewBuilder private func content(_ question: WorkflowDecision.Question) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let context = decision.batch?.context, !context.isEmpty {
                    DisclosureGroup("Contexto do documento") { markdown(context) }
                        .id(decision.batch?.document)
                }
                if decision.questionNavigation.reviewing {
                    review
                } else {
                    form(question)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .id(decision.questionNavigation.reviewing ? "review" : question.id)
    }

    @ViewBuilder private func form(_ question: WorkflowDecision.Question) -> some View {
        Text("Pergunta \(index + 1) de \(decision.pending.count)").foregroundStyle(.secondary)
        markdown(question.text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(question.options) { option in
                let selected = decision.choice(for: question.id)?.option == option.id
                Button { choose(option, for: question) } label: {
                    Label {
                        Text(ChatMarkdown.inlineLabel(option.label))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: selected))
                .help("Tecla \(option.id)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("workflow-option-\(option.id)")
            }
        }
        .disabled(decision.busy)
        if let answer = decision.choice(for: question.id),
           question.options.first(where: { $0.id == answer.option })?.other == true {
            VStack(alignment: .leading, spacing: 4) {
                Text("Detalhe da resposta").font(AppTypography.label)
                TextField("Descreva a resposta", text: Binding(get: { answer.detail },
                                                              set: { decision.detail($0, for: question) }),
                          axis: .vertical)
                    .lineLimit(1...6)
                    .focused($detailFocused)
                    .disabled(decision.busy)
                    .accessibilityLabel("Detalhe da resposta")
                    .accessibilityIdentifier("workflow-other")
            }
        }
        HStack {
            if decision.questionNavigation.editingReview {
                Spacer()
            } else if index > 0 {
                Button("Voltar") { decision.showQuestion(index - 1) }
                Spacer()
            } else {
                Spacer()
            }
            if let firstMissing, firstMissing != index {
                Button("Responder pendências") { decision.showQuestion(firstMissing) }
                    .accessibilityIdentifier("workflow-remaining")
            }
        }
        .disabled(decision.busy)
        Text("Use as letras das alternativas para responder e as setas para trocar de pergunta.")
            .font(AppTypography.metadata)
            .foregroundStyle(AppTypography.secondaryText)
    }

    @ViewBuilder private var review: some View {
        Text("Revise suas respostas").font(AppTypography.label).accessibilityAddTraits(.isHeader)
        ForEach(Array(decision.pending.enumerated()), id: \.element.id) { position, item in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    markdown(item.text)
                    if let answer = decision.choice(for: item.id) {
                        if answer.detail.isEmpty {
                            let label = item.options.first { $0.id == answer.option }?.label ?? answer.option
                            Text(ChatMarkdown.inlineLabel(label)).font(AppTypography.label)
                        } else {
                            Text(verbatim: answer.detail).font(AppTypography.label)
                        }
                    }
                }
                Spacer()
                Button("Editar") { decision.editReviewedAnswer(position) }
                    .buttonStyle(.link)
                    .disabled(decision.busy)
                    .accessibilityLabel("Editar resposta da pergunta \(item.id)")
                    .accessibilityIdentifier("workflow-review-edit-\(item.id)")
            }
            .accessibilityElement(children: .contain)
            Divider()
        }
        HStack {
            Button("Voltar") { decision.showQuestion(index) }
            Spacer()
        }
        .disabled(decision.busy)
    }

    private func markdown(_ source: String) -> some View {
        ChatMarkdownView(source: source, dark: colorScheme == .dark, hideHTMLComments: true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Keyboard

    private func choose(_ option: WorkflowDecision.Option, for question: WorkflowDecision.Question) {
        decision.choose(option, for: question)
        if option.other == true { detailFocused = true }
    }

    /// Letters pick an option and arrows change the question. Text fields keep
    /// their keys, so typing in "Outro" never picks an option.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard editing, !decision.busy, !decision.questionNavigation.reviewing, let question else { return false }
        switch event.keyCode {
        case 123:
            guard index > 0, !decision.questionNavigation.editingReview else { return false }
            decision.showQuestion(index - 1)
            return true
        case 124:
            guard index + 1 < decision.pending.count, !decision.questionNavigation.editingReview else { return false }
            decision.showQuestion(index + 1)
            return true
        default:
            guard let key = event.charactersIgnoringModifiers?.uppercased(), key.count == 1,
                  let option = question.options.first(where: { $0.id.uppercased() == key }) else { return false }
            choose(option, for: question)
            return true
        }
    }

    /// The first line of a question as plain text, for the list.
    static func summary(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Delivers plain key presses of its window to the handler while no text view
/// has the keyboard focus and no modifier is held.
private struct AnswerKeys: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.handle = handle
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }

    final class KeyView: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window,
                          event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                          !(window.firstResponder is NSText) else { return false }
                    return self.handle?(event) == true
                }
                return consumed ? nil : event
            }
        }
    }
}
