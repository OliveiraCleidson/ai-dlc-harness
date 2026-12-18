import SwiftUI

/// The footer of the process surface. It shows the actions of the mode policy
/// in a fixed place, the primary one last, with the reason when an action is
/// unavailable. Asking for adjustments opens a field in the bar itself.
struct DecisionBar: View {
    let actions: [ProcessAction]
    @Binding var changes: String
    let perform: (ProcessAction.ID) -> Void
    let sendChanges: () async -> Bool
    /// Comments that join the request of adjustments.
    var pendingComments = 0
    @State private var adjusting = false
    @FocusState private var changesFocused: Bool

    private var primary: ProcessAction? { actions.first }
    private var secondary: [ProcessAction] {
        actions.dropFirst().filter { !(adjusting && $0.id == .requestAdjustments) }
    }
    private var reason: String? { actions.first { !$0.available && $0.reason != nil }?.reason }
    private var hasRequest: Bool { pendingComments > 0 || !changes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var adjustment: ProcessAction? { actions.first { $0.id == .requestAdjustments } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if adjusting, let adjustment {
                HStack(alignment: .firstTextBaseline) {
                    TextField("Quais ajustes são necessários?", text: $changes, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($changesFocused)
                        .accessibilityIdentifier("workflow-review-changes")
                    Button("Cancelar") { adjusting = false }
                    Button("Enviar pedido de ajustes") {
                        Task { if await sendChanges() { adjusting = false; changes = "" } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!adjustment.available || !hasRequest)
                    .help(adjustment.reason ?? "")
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    reasonLabel
                    Spacer(minLength: 8)
                    buttons
                }
                VStack(alignment: .trailing, spacing: 6) {
                    reasonLabel.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) { buttons }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .onChange(of: actions.map(\.id)) { ids in
            if !ids.contains(.requestAdjustments) { adjusting = false }
        }
        // Text copied from the consultation opens the field, so it is never sent unseen.
        .onChange(of: changes) { text in
            if !text.isEmpty && adjustment != nil && !changesFocused { adjusting = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Decisão")
        .accessibilityIdentifier("process-decision-bar")
    }

    @ViewBuilder private var reasonLabel: some View {
        if reason == nil, adjustment != nil, let summary = ReviewComments.summary(pendingComments) {
            Label(summary, systemImage: "text.bubble")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .accessibilityIdentifier("process-decision-comments")
        }
        if let reason {
            Label(reason, systemImage: "info.circle")
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("process-decision-reason")
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(secondary) { action in
            button(action)
        }
        if let primary {
            button(primary)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func button(_ action: ProcessAction) -> some View {
        Button(action.title) {
            if action.id == .requestAdjustments {
                adjusting = true
                changesFocused = true
            } else {
                perform(action.id)
            }
        }
        .disabled(!action.available)
        .help(action.reason ?? "")
        .accessibilityHint(action.reason ?? "")
        .accessibilityIdentifier(Self.identifier(action.id))
    }

    /// Controls that moved into the bar keep their automation identifiers.
    private static func identifier(_ id: ProcessAction.ID) -> String {
        switch id {
        case .prepareDocument: "workflow-prepare-review"
        case .reviewUpgrade: "project-upgrade-review"
        case .acceptProgress: "workflow-accept-progress"
        default: "process-action-\(id.rawValue)"
        }
    }
}
