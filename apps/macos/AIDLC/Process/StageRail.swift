import SwiftUI

/// The stages of the journey grouped by phase. The phase in progress opens by
/// default; the others show how many stages are ready.
struct StageRail: View {
    let phases: [ProcessRailPhase]
    @State private var toggled: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Etapas")
                    .font(AppTypography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                ForEach(phases) { phase in
                    DisclosureGroup(isExpanded: expansion(phase)) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(phase.items) { StageRailRow(item: $0) }
                        }
                        .padding(.top, 4)
                    } label: {
                        HStack {
                            Text(phase.title).font(AppTypography.label)
                            Spacer(minLength: 4)
                            Text("\(phase.doneCount) de \(phase.items.count)")
                                .font(AppTypography.metadata)
                                .foregroundStyle(AppTypography.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(phase.title), \(phase.doneCount) de \(phase.items.count) etapas prontas")
                    }
                    .accessibilityIdentifier("process-rail-phase-\(phase.id)")
                }
            }
            .padding(12)
        }
        .accessibilityIdentifier("process-stage-rail")
    }

    private func expansion(_ phase: ProcessRailPhase) -> Binding<Bool> {
        Binding(get: { phase.isCurrent != toggled.contains(phase.id) },
                set: { expanded in
                    if expanded != (phase.isCurrent != toggled.contains(phase.id)) { toggled.formSymmetricDifference([phase.id]) }
                })
    }
}

private struct StageRailRow: View {
    let item: ProcessRailItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: item.situation.symbol)
                .foregroundStyle(item.situation == .yourTurn ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(AppTypography.detail)
                Text(item.approvalMissing ? "\(item.situation.title) · sem registro de aprovação" : item.situation.title)
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                if let reason = item.reason {
                    Text(reason)
                        .font(AppTypography.metadata)
                        .foregroundStyle(AppTypography.secondaryText)
                        .lineLimit(3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityIdentifier("process-rail-stage-\(item.id)")
        .help(item.source.map { "Origem: \($0)" } ?? "Sem registro nos arquivos do projeto")
    }
}

/// The rail as a menu for narrow windows.
struct StageRailMenu: View {
    let phases: [ProcessRailPhase]

    var body: some View {
        Menu {
            ForEach(phases) { phase in
                Section("\(phase.title) · \(phase.doneCount) de \(phase.items.count)") {
                    ForEach(phase.items) { item in
                        Button {} label: {
                            Label("\(item.title) — \(item.situation.title)", systemImage: item.situation.symbol)
                        }
                        .disabled(true)
                        .accessibilityLabel(item.accessibilityLabel)
                    }
                }
            }
        } label: {
            Label("Etapas", systemImage: "list.bullet.rectangle")
        }
        .accessibilityIdentifier("process-stage-menu")
    }
}
