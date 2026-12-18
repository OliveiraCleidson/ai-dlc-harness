import SwiftUI

/// The Acompanhar mode: Construction by unit, with the Quadro, the Matriz,
/// the dependencies, and the code plan, and the decision bar at the bottom.
/// The execution session lives in the side panel; the workspace supplies the
/// data and the actions.
struct FollowSurface<Notes: View>: View {
    let title: String
    let reason: String
    let overview: ProcessOverview?
    /// Read during the turn, before the agent confirmed it.
    let provisional: Bool
    let loading: Bool
    let error: String?
    let stageTitles: [String: String]
    let permissionPending: Bool
    let actions: [ProcessAction]
    let perform: (ProcessAction.ID) -> Void
    let showExecution: () -> Void
    let openSource: (String) -> Void
    @ViewBuilder var notes: () -> Notes

    @State private var lens: ProcessFollowLens?

    private var options: [ProcessFollowLensOption] { ProcessFollow.lenses(overview, loading: loading, error: error) }
    private var current: ProcessFollowLens { ProcessFollow.current(options, chosen: lens) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                header
                notes().font(AppTypography.detail)
                if permissionPending { permission }
                lensBar
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            DecisionBar(actions: actions, changes: .constant(""), perform: perform, sendChanges: { false })
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-follow")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
            Text(reason)
                .font(AppTypography.detail)
                .foregroundStyle(AppTypography.secondaryText)
            HStack(spacing: 12) {
                if let plan = overview?.codePlan {
                    Text(ProcessFollow.progress(plan)).font(AppTypography.label)
                    ProgressView(value: Double(plan.done), total: Double(max(plan.total, 1)))
                        .frame(maxWidth: 260)
                        .accessibilityLabel("Plano de código da unidade \(plan.unit)")
                        .accessibilityValue(ProcessFollow.progress(plan))
                }
                if provisional {
                    Label("Durante o turno, ainda não confirmado", systemImage: "clock")
                        .font(AppTypography.metadata)
                        .foregroundStyle(AppTypography.secondaryText)
                        .accessibilityIdentifier("process-follow-provisional")
                }
            }
            if let error, overview != nil {
                Label("A última leitura falhou: \(error). Os dados mostrados são da leitura anterior.", systemImage: "exclamationmark.triangle")
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A request from the agent stays visible even with the side panel closed.
    private var permission: some View {
        HStack(spacing: 10) {
            Label("O agente pede uma permissão para continuar.", systemImage: "hand.raised")
                .font(AppTypography.label)
            Button("Abrir execução", action: showExecution)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-follow-permission")
    }

    private var lensBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(options) { option in
                    let isSelected = option.lens == current
                    Button(option.lens.title) { lens = option.lens }
                        .buttonStyle(WorkspaceButtonStyle(selected: isSelected))
                        .disabled(!option.available)
                        .help(option.reason ?? option.lens.title)
                        .accessibilityValue(option.reason.map { "Indisponível. \($0)" } ?? "")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("process-follow-lens-\(option.lens.rawValue)")
                }
            }
            ForEach(options.filter { !$0.available && $0.lens != .codePlan }) { option in
                Label("\(option.lens.title) indisponível: \(option.reason ?? "")", systemImage: "info.circle")
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("process-follow-lens-reason-\(option.lens.rawValue)")
            }
        }
        .font(AppTypography.detail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Visões do andamento")
    }

    @ViewBuilder private var content: some View {
        if let overview, options.first(where: { $0.lens == current })?.available == true {
            switch current {
            case .board: FollowBoard(board: ProcessFollow.board(overview))
            case .matrix: FollowMatrix(rows: ProcessFollow.matrix(overview, stageTitles: stageTitles))
            case .dependencies: DependencyGraphView(graph: try? ProcessDependencies.graph(overview).get())
            case .codePlan: ReviewCodePlanLens(plan: overview.codePlan)
            }
        } else if overview == nil && loading {
            ProgressView("Lendo o andamento das unidades…").padding(20)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("O andamento por unidade não está disponível. A sessão de execução continua na lateral.")
                    .font(AppTypography.body)
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Abrir unit-of-work.md") { openSource(ProcessDependencies.unitsPath) }
                    .buttonStyle(.link)
            }
            .padding(20)
        }
    }
}

/// The Quadro: one column per situation, read-only, with stories or units as
/// cards. Units follow one at a time, as the v1 workflow defines.
struct FollowBoard: View {
    let board: ProcessBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note)
                .font(AppTypography.metadata)
                .foregroundStyle(AppTypography.secondaryText)
                .padding(.horizontal, 20)
                .padding(.top, 12)
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(board.lanes) { lane in column(lane) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-board")
    }

    private var note: String {
        var parts = ["As unidades seguem uma por vez, como define o AI-DLC."]
        parts.append(board.byStories ? "Cada cartão é uma história, agrupada pela unidade." : "Sem mapa de histórias legível, cada cartão é uma unidade.")
        if board.unassignedStories > 0 {
            parts.append(board.unassignedStories == 1 ? "1 história não tem unidade no mapa." : "\(board.unassignedStories) histórias não têm unidade no mapa.")
        }
        return parts.joined(separator: " ")
    }

    private func column(_ lane: ProcessBoardLane) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(lane.title).font(AppTypography.label).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(lane.cards.count)").font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
            }
            if lane.cards.isEmpty {
                Text("Nada por aqui")
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            ForEach(lane.cards) { card in
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title).font(AppTypography.label).fixedSize(horizontal: false, vertical: true)
                    if card.title != card.unit {
                        Text(card.unit).font(AppTypography.metadata).foregroundStyle(AppTypography.secondaryText)
                    }
                    ForEach(card.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(AppTypography.metadata)
                            .foregroundStyle(AppTypography.secondaryText)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.18)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(card.accessibilityLabel(lane.title))
                .accessibilityIdentifier("process-board-card-\(card.id)")
            }
        }
        .padding(10)
        .frame(width: 176, alignment: .topLeading)
        .frame(minHeight: 200, alignment: .topLeading)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(lane.title), \(lane.cards.count == 1 ? "1 cartão" : "\(lane.cards.count) cartões")")
        .accessibilityIdentifier("process-board-lane-\(lane.id)")
    }
}

/// The Matriz: each unit against the unit stages, with the situation in text.
struct FollowMatrix: View {
    let rows: [ProcessMatrixRow]

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Unidade")
                    ForEach(rows.first?.cells ?? []) { cell in Text(cell.stage) }
                }
                .font(AppTypography.label)
                .foregroundStyle(AppTypography.secondaryText)
                .accessibilityHidden(true)
                ForEach(rows) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(row.unit).font(AppTypography.label).frame(maxWidth: 220, alignment: .leading)
                        ForEach(row.cells) { cell in
                            Label(cell.approvalMissing ? "\(cell.situation) · sem aprovação" : cell.situation, systemImage: cell.symbol)
                                .help(cell.text)
                                .accessibilityLabel("\(row.unit), \(cell.stage): \(cell.text)")
                        }
                    }
                    .font(AppTypography.detail)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("process-matrix-row-\(row.id)")
                }
            }
            .padding(20)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-matrix")
    }
}
