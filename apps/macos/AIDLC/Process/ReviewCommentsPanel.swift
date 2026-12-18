import SwiftUI

/// The comments of a stop, below the document. Each shows its document,
/// section, and excerpt, and whether the excerpt moved or changed.
struct ReviewCommentsPanel: View {
    let comments: [ReviewComment]
    let error: String?
    /// Why the selected document cannot be commented, or nil when it can.
    let unavailable: String?
    /// The label of the action that takes the comments elsewhere, as the
    /// code plan review with Codex. Nil keeps them for the request of adjustments.
    var forwardTitle: String?
    let comment: () -> Void
    let remove: (String) -> Void
    var forward: () -> Void = {}

    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
                }
                ForEach(comments) { item in row(item) }
                HStack {
                    Button("Comentar trecho", systemImage: "text.bubble", action: comment)
                        .disabled(unavailable != nil)
                        .help(unavailable ?? "Escolha um título, parágrafo, item ou linha de tabela do documento.")
                        .accessibilityIdentifier("review-comment-start")
                    if let forwardTitle, !comments.isEmpty {
                        Button(forwardTitle, action: forward).accessibilityIdentifier("review-comment-forward")
                    }
                }
                if let unavailable {
                    Text(unavailable).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                }
            }
            .padding(.top, 4)
        } label: {
            Text(comments.isEmpty ? "Comentários" : "Comentários (\(comments.count))").font(AppTypography.label)
        }
        .font(AppTypography.detail)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review-comments")
    }

    private func row(_ item: ReviewComment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(([item.document] + (item.section.map { [$0] } ?? [])).joined(separator: " · "))
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                Text("“\(item.excerpt)”").italic().lineLimit(2)
                Text(item.body).fixedSize(horizontal: false, vertical: true)
                if let state = state(item.state) {
                    Label(state, systemImage: item.state == .changed ? "exclamationmark.triangle" : "arrow.up.arrow.down")
                        .font(AppTypography.metadata)
                        .foregroundStyle(AppTypography.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Remover", systemImage: "trash") { remove(item.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remover comentário")
                .accessibilityLabel("Remover comentário")
        }
        .padding(8)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review-comment-\(item.id)")
    }

    private func state(_ anchor: ReviewComment.Anchor) -> String? {
        switch anchor {
        case .kept: nil
        case .moved: "Trecho movido"
        case .changed: "Trecho mudou"
        }
    }
}

/// Picks a block of the document and writes the comment. The list works with
/// the keyboard and VoiceOver, unlike a free text selection.
struct ReviewCommentComposer: View {
    let document: String
    /// Nil while the document is read.
    let blocks: [ReviewBlock]?
    let error: String?
    let add: (ReviewBlock, String) -> Bool
    let close: () -> Void

    @State private var selection: Int?
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Comentar trecho").font(AppTypography.label).accessibilityAddTraits(.isHeader)
            Text(document).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").font(AppTypography.detail)
            } else if let blocks {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(blocks) { block in
                            let isSelected = block.id == selection
                            Button { selection = block.id } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(block.excerpt).lineLimit(3).multilineTextAlignment(.leading)
                                    Text(label(block)).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WorkspaceButtonStyle(selected: isSelected))
                            .accessibilityLabel("\(label(block)): \(block.excerpt)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("review-comment-block-\(block.id)")
                        }
                    }
                }
                .frame(minHeight: 220)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("review-comment-blocks")
            } else {
                ProgressView("Lendo o documento…")
            }
            TextField("Comentário", text: $text, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("review-comment-body")
            Text("\(text.count) de \(ReviewComments.bodyLimit) caracteres")
                .font(AppTypography.metadata)
                .foregroundStyle(text.count > ReviewComments.bodyLimit ? Color.red : AppTypography.secondaryText)
            HStack {
                Spacer()
                Button("Cancelar", action: close).keyboardShortcut(.cancelAction)
                Button("Adicionar comentário") {
                    if let block = blocks?.first(where: { $0.id == selection }), add(block, text) { close() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || text.count > ReviewComments.bodyLimit)
                .accessibilityIdentifier("review-comment-add")
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
    }

    private func label(_ block: ReviewBlock) -> String {
        let kind = switch block.kind {
        case .heading: "Título"
        case .paragraph: "Parágrafo"
        case .item: "Item"
        case .row: "Linha de tabela"
        }
        return [kind, block.section].compactMap { $0 }.joined(separator: " · ")
    }
}
