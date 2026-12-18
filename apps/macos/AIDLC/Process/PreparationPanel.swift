import SwiftUI

/// The side panel of Conversar during Preparação: each document with the
/// sections its skill expects and the ones still missing.
struct PreparationPanel: View {
    let outlines: [PreparationOutline]
    let loading: Bool
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Documentos da preparação")
                        .font(AppTypography.itemTitle)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                }
                Text("O agente escreve estes documentos na conversa. A lista atualiza ao fim de cada resposta.")
                    .font(AppTypography.detail)
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(outlines) { outline in
                    document(outline)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preparation-panel")
    }

    private func document(_ outline: PreparationOutline) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(outline.title, systemImage: outline.status == .absent ? "pencil" : "doc.text")
                    .font(AppTypography.label)
                Spacer()
                Button("Abrir") { open(outline.path) }
                    .buttonStyle(.link)
                    .disabled(outline.status == .absent)
                    .help("Abrir \(outline.path)")
                    .accessibilityLabel("Abrir \(outline.path)")
            }
            Text(outline.summary)
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("preparation-summary-\(outline.path)")
            if outline.status == .read {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(outline.sections) { section in
                        Label(section.title, systemImage: section.found ? "checkmark.circle.fill" : "circle")
                            .font(AppTypography.detail)
                            .foregroundStyle(section.found ? Color.primary : AppTypography.secondaryText)
                            .accessibilityValue(section.found ? "Encontrada" : "Falta")
                    }
                }
                .padding(.leading, 4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preparation-document-\(outline.path)")
    }
}
