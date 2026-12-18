import SwiftUI

/// The lens buttons of Revisar, with the reason of each lens that applies to
/// the stop but cannot be shown.
struct ReviewLensBar: View {
    let options: [ProcessReviewLensOption]
    let current: ProcessReviewLens
    let choose: (ProcessReviewLens) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(options) { option in
                    let isSelected = option.lens == current
                    Button(option.lens.title) { choose(option.lens) }
                        .buttonStyle(WorkspaceButtonStyle(selected: isSelected))
                        .disabled(!option.available)
                        .help(option.reason ?? option.lens.title)
                        .accessibilityValue(value(option))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("process-review-lens-\(option.lens.rawValue)")
                }
            }
            ForEach(ProcessReviewLenses.unavailable(options)) { option in
                Label("\(option.lens.title) indisponível: \(option.reason ?? "")", systemImage: "info.circle")
                    .font(AppTypography.metadata)
                    .foregroundStyle(AppTypography.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("process-review-lens-reason-\(option.lens.rawValue)")
            }
        }
        .font(AppTypography.detail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lentes desta revisão")
    }

    private func value(_ option: ProcessReviewLensOption) -> String {
        if let reason = option.reason { return "Indisponível. \(reason)" }
        switch option.pending {
        case 0: return ""
        case 1: return "1 documento ainda não aberto"
        default: return "\(option.pending) documentos ainda não abertos"
        }
    }
}

/// The Rota lens: each stage of the execution plan with the agent's proposal
/// and rationale.
struct ReviewRouteLens: View {
    let rows: [ProcessRouteRow]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let rows {
                    header
                    ForEach(rows) { row in
                        Divider()
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(row.title).frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.decision)
                                .fontWeight(row.skipped ? .regular : .semibold)
                                .foregroundStyle(row.skipped ? AppTypography.secondaryText : Color.primary)
                                .frame(width: 110, alignment: .leading)
                            Text(row.reason ?? "Sem justificativa no plano.")
                                .foregroundStyle(row.reason == nil ? AppTypography.secondaryText : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.accessibilityLabel)
                        .accessibilityIdentifier("process-route-stage-\(row.id)")
                    }
                } else {
                    ProgressView("Lendo o plano de execução…")
                }
            }
            .font(AppTypography.body)
            .textSelection(.enabled)
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-route")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Etapa").frame(maxWidth: .infinity, alignment: .leading)
            Text("Proposta").frame(width: 110, alignment: .leading)
            Text("Justificativa do agente").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(AppTypography.label)
        .foregroundStyle(AppTypography.secondaryText)
        .padding(.bottom, 6)
        .accessibilityHidden(true)
    }
}

/// The Plano de código lens: the steps of the unit plan grouped by section.
struct ReviewCodePlanLens: View {
    let plan: ProcessOverview.CodePlan?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let plan {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Unidade \(plan.unit)").font(AppTypography.itemTitle).accessibilityAddTraits(.isHeader)
                        ProgressView(value: Double(plan.done), total: Double(max(plan.total, 1)))
                            .accessibilityLabel("Passos concluídos")
                            .accessibilityValue(steps(plan.done, plan.total))
                        Text(steps(plan.done, plan.total))
                            .font(AppTypography.detail)
                            .foregroundStyle(AppTypography.secondaryText)
                            .accessibilityHidden(true)
                    }
                    ForEach(Array(plan.sections.enumerated()), id: \.offset) { _, section in
                        HStack(alignment: .firstTextBaseline) {
                            Label(section.title, systemImage: section.done == section.total ? "checkmark.circle.fill" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(steps(section.done, section.total))
                                .font(AppTypography.metadata)
                                .foregroundStyle(AppTypography.secondaryText)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(section.title), \(steps(section.done, section.total))")
                        .accessibilityIdentifier("process-code-plan-section")
                    }
                } else {
                    ProgressView("Lendo o plano da unidade…")
                }
            }
            .font(AppTypography.body)
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("process-code-plan")
    }

    private func steps(_ done: Int, _ total: Int) -> String {
        total == 1 ? "\(done) de 1 passo concluído" : "\(done) de \(total) passos concluídos"
    }
}
