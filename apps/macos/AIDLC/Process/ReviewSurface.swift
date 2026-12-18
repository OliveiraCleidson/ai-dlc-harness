import SwiftUI

/// The Revisar mode: the lenses and documents of the stop, the selected one
/// in the center, review aids below it, and the decision bar at the bottom.
/// The workspace supplies the reader, lens views, notes, and aids, so this
/// view holds no project or conversation state.
struct ReviewSurface<Notes: View, Reader: View, Lens: View, Aids: View>: View {
    let title: String
    let detail: String
    let documents: [ProcessReviewDocument]
    let lenses: [ProcessReviewLensOption]
    /// The person's lens choice. Nil follows the best available lens.
    @Binding var lens: ProcessReviewLens?
    @Binding var selection: String?
    let actions: [ProcessAction]
    @Binding var changes: String
    let perform: (ProcessAction.ID) -> Void
    let sendChanges: () async -> Bool
    let openInTab: (String) -> Void
    var pendingComments = 0
    @ViewBuilder var notes: () -> Notes
    @ViewBuilder var reader: (ProcessReviewDocument) -> Reader
    /// The Rota, Dependências, and Plano de código lenses, which show no single document.
    @ViewBuilder var lensView: (ProcessReviewLens) -> Lens
    @ViewBuilder var aids: () -> Aids

    private var current: ProcessReviewLens { ProcessReviewLenses.current(lenses, chosen: lens) }
    private var shown: [ProcessReviewDocument] { ProcessReviewLenses.documents(current, in: documents) }
    private var showsDocuments: Bool { ![.route, .dependencies, .codePlan].contains(current) }

    private var selected: ProcessReviewDocument? {
        let path = ProcessReview.selection(shown, current: selection)
        return shown.first { $0.path == path }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(AppTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(AppTypography.metadata)
                    .foregroundStyle(.secondary)
                notes()
                    .font(AppTypography.detail)
                if lenses.count > 1 {
                    ReviewLensBar(options: lenses, current: current) { lens = $0 }
                }
                if showsDocuments && !shown.isEmpty { documentList }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if !showsDocuments {
                lensView(current)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selected {
                reader(selected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(selected.path)
            } else {
                Text("Esta revisão ainda não tem um documento legível.")
                    .font(AppTypography.body)
                    .foregroundStyle(AppTypography.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            aids()
            DecisionBar(actions: actions, changes: $changes, perform: perform, sendChanges: sendChanges, pendingComments: pendingComments)
        }
        .onAppear(perform: pinSelection)
        .onChange(of: selection) { _ in pinSelection() }
        .onChange(of: shown.map(\.path)) { _ in pinSelection() }
    }

    /// Keeps the document on screen until the person picks another. Without
    /// this, presenting one document would move the center to the next one and
    /// mark every document presented in turn.
    private func pinSelection() {
        guard showsDocuments else { return }
        let path = ProcessReview.selection(shown, current: selection)
        if path != selection { selection = path }
    }

    private var documentList: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(shown) { document in
                        let isSelected = document.path == selected?.path
                        Button { selection = document.path } label: {
                            Label(document.title, systemImage: document.presented ? "checkmark.circle.fill" : "doc.text")
                                .lineLimit(1)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: isSelected))
                        .help(document.path)
                        .accessibilityLabel(document.title)
                        .accessibilityValue(document.presented ? "Aberto nesta revisão" : "Ainda não aberto")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("process-review-document-\(document.path)")
                    }
                }
            }
            if let selected {
                Button("Abrir em aba", systemImage: "rectangle.on.rectangle") { openInTab(selected.path) }
                    .buttonStyle(.borderless)
                    .help("Abrir \(selected.path) em uma aba")
                    .accessibilityIdentifier("process-review-open-tab")
            }
        }
        .font(AppTypography.detail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Documentos desta revisão")
    }
}
