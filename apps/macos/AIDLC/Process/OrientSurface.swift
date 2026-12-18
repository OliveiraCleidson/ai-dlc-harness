import SwiftUI

/// Situar-se: where the project is, the map of its stages, and the next
/// action. Recovery, phase end, closure, and resumption share it; the notes
/// carry what each one needs to explain.
struct OrientSurface<Notes: View>: View {
    let orientation: ProcessOrientation
    let reason: String
    let phases: [ProcessRailPhase]
    let actions: [ProcessAction]
    let perform: (ProcessAction.ID) -> Void
    let openSource: (String) -> Void
    var timeline = ProcessTimelineState()
    @ViewBuilder let notes: () -> Notes
    @State private var selection: String?
    @State private var showsTimeline = false
    @State private var onlyMine = false

    private var items: [ProcessRailItem] { phases.flatMap(\.items) }
    private var selected: ProcessRailItem? {
        let id = selection.flatMap { id in items.contains { $0.id == id } ? id : nil } ?? ProcessMap.focus(phases)
        return items.first { $0.id == id }
    }

    private var title: String {
        switch orientation {
        case .recovery: "O projeto precisa de atenção"
        case .closure: "Encerrado com artefatos"
        case .phaseEnd: "Inception concluída"
        case .resume: "Onde este projeto está"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(AppTypography.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                        Text(reason)
                            .font(AppTypography.body)
                            .foregroundStyle(AppTypography.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(ProcessMap.location(phases))
                            .font(AppTypography.detail)
                            .foregroundStyle(AppTypography.secondaryText)
                            .accessibilityIdentifier("process-orient-location")
                    }
                    notes()
                    Picker("Visão", selection: $showsTimeline) {
                        Text("Mapa").tag(false)
                        Text("Linha do tempo").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                    .accessibilityIdentifier("process-orient-lens")
                    if showsTimeline {
                        timelineView
                    } else {
                        map
                        if let selected { detail(selected) }
                    }
                }
                .padding(20)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            DecisionBar(actions: actions, changes: .constant(""), perform: perform, sendChanges: { false })
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-orient")
    }

    @ViewBuilder private var map: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Mapa").font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
            if phases.isEmpty {
                Text("O andamento ainda não registra etapas.")
                    .font(AppTypography.detail)
                    .foregroundStyle(AppTypography.secondaryText)
            }
            ForEach(phases) { phase in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(phase.title).font(AppTypography.label).accessibilityAddTraits(.isHeader)
                        Text("\(phase.doneCount) de \(phase.items.count) prontas")
                            .font(AppTypography.metadata)
                            .foregroundStyle(AppTypography.secondaryText)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8, alignment: .topLeading)],
                              alignment: .leading, spacing: 8) {
                        ForEach(phase.items) { item in chip(item) }
                    }
                }
            }
        }
        .padding(14)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-map")
    }

    private func chip(_ item: ProcessRailItem) -> some View {
        let isSelected = item.id == selected?.id
        let dashed = item.situation == .skipped || item.situation == .unrecorded
        return Button { selection = item.id } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(AppTypography.label).lineLimit(2).multilineTextAlignment(.leading)
                Label(item.situation.title, systemImage: item.situation.symbol)
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                if item.approvalMissing {
                    Label("Sem registro de aprovação", systemImage: "exclamationmark.triangle")
                        .font(AppTypography.metadata)
                        .foregroundStyle(AppTypography.secondaryText)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.18),
                              style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: dashed ? [4, 3] : [])))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("process-map-stage-\(item.id)")
    }

    private func detail(_ item: ProcessRailItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title).font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
                Text(item.situation.title).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            }
            if let guide = ProcessMap.guide(item.id) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) { guideColumns(guide) }
                    VStack(alignment: .leading, spacing: 10) { guideColumns(guide) }
                }
            } else {
                Text("O aplicativo não conhece esta etapa. Consulte o documento de origem.")
                    .font(AppTypography.detail)
                    .foregroundStyle(AppTypography.secondaryText)
            }
            if let reason = item.reason {
                Text("Pulada: \(reason)").font(AppTypography.detail).fixedSize(horizontal: false, vertical: true)
            }
            if item.approvalMissing {
                Text("A etapa terminou sem recibo nem registro de aprovação na auditoria. O aplicativo não cria nem deduz essa aprovação.")
                    .font(AppTypography.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let source = item.source {
                Button("Abrir origem: \(source)") { openSource(source) }
                    .buttonStyle(.link)
                    .font(AppTypography.detail)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-map-detail")
    }

    @ViewBuilder private var timelineView: some View {
        let titles = Dictionary(items.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let groups = ProcessTimeline.groups(timeline.events ?? [], stageTitles: titles, onlyMine: onlyMine,
                                            timeZone: .current, locale: Locale(identifier: "pt_BR"))
        let missing = ProcessTimeline.missingApprovals(phases)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Linha do tempo").font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
                if timeline.loading { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("Só as minhas decisões", isOn: $onlyMine)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("process-timeline-mine")
            }
            if let error = timeline.error {
                Label(error, systemImage: "exclamationmark.circle").font(AppTypography.detail)
            }
            if let notice = ProcessTimeline.truncationNotice(timeline.truncated) {
                Label(notice, systemImage: "scissors").font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
                    .accessibilityIdentifier("process-timeline-truncated")
            }
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sem registro de aprovação", systemImage: "exclamationmark.triangle").font(AppTypography.label)
                    ForEach(missing, id: \.self) { title in
                        Text("\(title): a etapa terminou sem recibo nem registro na auditoria.")
                            .font(AppTypography.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("process-timeline-missing")
            }
            if timeline.events == nil, !timeline.loading, timeline.error == nil {
                Text("O histórico ainda não foi lido.").font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
            } else if groups.isEmpty, timeline.events != nil {
                Text(onlyMine ? "Nenhuma decisão sua registrada." : "Nenhum evento registrado.")
                    .font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
            }
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title).font(AppTypography.label).accessibilityAddTraits(.isHeader)
                    ForEach(group.entries) { entry in event(entry) }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-timeline")
    }

    private func event(_ entry: ProcessTimelineEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.time ?? "—")
                .font(AppTypography.metadata.monospacedDigit())
                .foregroundStyle(AppTypography.secondaryText)
                .frame(width: 44, alignment: .leading)
            Label(entry.actor, systemImage: entry.mine ? "person.fill" : entry.actor == "Harness" ? "lock.shield" : "cpu")
                .font(AppTypography.metadata)
                .frame(width: 92, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(AppTypography.detail).fixedSize(horizontal: false, vertical: true)
                let details = [entry.stage, entry.unit.map { "Unidade \($0)" }].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                }
            }
            Spacer(minLength: 8)
            if entry.origin == .audit {
                Button(entry.origin.title) { openSource(ProcessTimeline.auditPath) }
                    .buttonStyle(.link)
                    .font(AppTypography.metadata)
            } else {
                Text(entry.origin.title).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.accessibilityLabel)
        .accessibilityIdentifier("process-timeline-event-\(entry.kind)")
    }

    @ViewBuilder private func guideColumns(_ guide: ProcessStageGuide) -> some View {
        column("O que acontece", guide.happens)
        column("O que fica pronto", guide.produces)
        column("O que você decide", guide.decides)
    }

    private func column(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            Text(text).font(AppTypography.detail).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
