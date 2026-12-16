import AppKit
import SwiftUI

struct ConversationOptionsControls: View {
    let agent: SetupAgent?
    let model: String?
    let selected: String?
    let models: [ConversationViewModel.Model]
    let effort: ConversationViewModel.Control?
    let advanced: [ConversationViewModel.Control]
    let canEdit: Bool
    let pending: Bool
    let feedback: String?
    let nextTurn: Bool
    let usage: ConversationContextUsage?
    let pickModel: (String) -> Void
    let pickOption: (ConversationViewModel.Control, String) -> Void

    @State private var showingOptions = false
    @State private var showingContext = false

    private var title: String { model ?? "Modelo padrão" }
    private var effortTitle: String? {
        guard let effort, !effort.currentName.isEmpty else { return nil }
        return effortLabel(effort.currentName)
    }
    private var summary: String { [agent?.name, title, effortTitle].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                trigger(compact: false)
                if let usage { contextTrigger(usage) }
            }
            .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 5) {
                trigger(compact: true)
                if let usage { contextTrigger(usage) }
            }
            .fixedSize(horizontal: true, vertical: false)
            trigger(compact: true)
        }
        .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
            let screen = NSApp.keyWindow?.screen ?? NSScreen.main
            ConversationOptionsPopover(model: title, selected: selected, models: models, effort: effort, advanced: advanced,
                                       canEdit: canEdit, pending: pending, feedback: feedback, nextTurn: nextTurn,
                                       usage: usage, available: screen?.visibleFrame.size ?? CGSize(width: 720, height: 560),
                                       pickModel: pickModel, pickOption: pickOption)
        }
        .onChange(of: usage == nil) { unavailable in
            if unavailable { showingContext = false }
        }
    }

    private func trigger(compact: Bool) -> some View {
        Button { showingOptions.toggle() } label: {
            HStack(spacing: 5) {
                if let agent {
                    AgentBrandMark(agent: agent, size: 14)
                } else {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12))
                }
                if !compact {
                    Text(title).lineLimit(1).frame(maxWidth: 118, alignment: .leading)
                    if let effortTitle {
                        Text(effortTitle).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                if pending {
                    ProgressView().controlSize(.mini)
                } else if feedback != nil {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                }
            }
            .font(AppTypography.detail)
            .padding(.horizontal, 5)
            .frame(minWidth: 24, minHeight: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("chat-session-options")
        .accessibilityLabel("Modelo da conversa")
        .accessibilityValue(summary)
        .help(feedback ?? summary)
    }

    private func contextTrigger(_ usage: ConversationContextUsage) -> some View {
        Button { showingContext.toggle() } label: {
            ZStack {
                Circle().stroke(.secondary.opacity(0.28), lineWidth: 2)
                Circle().trim(from: 0, to: usage.fill)
                    .stroke(usage.isCritical ? Color.orange : Color.accentColor,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if usage.isCritical { Image(systemName: "exclamationmark").font(.system(size: 8, weight: .bold)) }
            }
            .frame(width: 15, height: 15)
            .frame(width: 25, height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("chat-context-usage")
        .accessibilityLabel("Janela de contexto")
        .accessibilityValue(usage.isCritical ? "\(usage.percent)%, uso alto" : "\(usage.percent)%")
        .help("Janela de contexto · \(usage.percent)%")
        .popover(isPresented: $showingContext, arrowEdge: .bottom) {
            ConversationContextDetails(usage: usage).padding(14).frame(width: 260)
        }
    }
}

private struct ConversationOptionsPopover: View {
    let model: String
    let selected: String?
    let models: [ConversationViewModel.Model]
    let effort: ConversationViewModel.Control?
    let advanced: [ConversationViewModel.Control]
    let canEdit: Bool
    let pending: Bool
    let feedback: String?
    let nextTurn: Bool
    let usage: ConversationContextUsage?
    let available: CGSize
    let pickModel: (String) -> Void
    let pickOption: (ConversationViewModel.Control, String) -> Void

    @State private var query = ""
    @State private var cursor: String?
    @FocusState private var searchFocused: Bool

    private var matches: [ConversationViewModel.Model] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return models }
        return models.filter { $0.name.localizedStandardContains(term) || $0.value.localizedStandardContains(term) }
    }

    private var panelWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let longestName = ([model] + models.map(\.name)).map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        let maximum = min(460, max(240, available.width - 48))
        return min(maximum, max(320, ceil(longestName) + 76))
    }

    private var panelHeight: CGFloat { min(490, max(180, available.height - 90)) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            options.fixedSize(horizontal: false, vertical: true)
            ScrollView { options }
        }
        .frame(width: panelWidth)
        .frame(maxHeight: panelHeight)
        .onAppear { searchFocused = models.count > 6 }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Modelo da conversa").font(AppTypography.itemTitle)
            if models.count > 1 {
                if models.count > 6 {
                    TextField("Buscar modelo", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .accessibilityIdentifier("chat-model-search")
                        .onChange(of: query) { _ in cursor = nil }
                        .onSubmit {
                            let candidate = cursor.map { id in matches.first { $0.value == id } } ?? matches.first
                            if let candidate, canEdit {
                                pickModel(candidate.value)
                            }
                        }
                        .onMoveCommand { direction in
                            switch direction {
                            case .down: moveSelection(by: 1)
                            case .up: moveSelection(by: -1)
                            default: break
                            }
                        }
                }
                if matches.isEmpty {
                    Text("Nenhum modelo encontrado.").font(AppTypography.detail).foregroundStyle(.secondary)
                } else {
                    ScrollViewReader { scroll in
                        ViewThatFits(in: .vertical) {
                            modelRows.fixedSize(horizontal: false, vertical: true)
                            ScrollView { modelRows }
                        }
                        .frame(maxHeight: min(192, panelHeight * 0.40))
                        .onChange(of: cursor) { item in
                            if let item { scroll.scrollTo(item, anchor: .center) }
                        }
                    }
                }
            } else {
                Text(model).font(AppTypography.detail).fixedSize(horizontal: false, vertical: true)
            }
            if let effort {
                ViewThatFits(in: .horizontal) {
                    effortPicker(effort).pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                    effortPicker(effort).pickerStyle(.menu)
                }
                .accessibilityIdentifier("chat-reasoning-effort")
                .disabled(!canEdit && !pending)
            }
            ForEach(advanced) { option in
                Picker(option.name, selection: Binding(get: { option.currentValue }, set: { pickOption(option, $0) })) {
                    ForEach(option.choices) { choice in Text(choice.name).tag(choice.value).help(choice.description ?? choice.name) }
                }
                .accessibilityIdentifier(option.category == "speed" ? "chat-response-speed" : "chat-reasoning-mode")
                .disabled(!canEdit && !pending)
                if let description = option.choices.first(where: { $0.value == option.currentValue })?.description {
                    Text(description).font(AppTypography.detail).foregroundStyle(.secondary)
                }
            }
            if pending {
                Text("Confirmando opção…").font(AppTypography.detail).foregroundStyle(.secondary)
            } else if let feedback {
                Label(feedback, systemImage: "exclamationmark.circle")
                    .font(AppTypography.detail).foregroundStyle(.orange)
            } else if nextTurn {
                Text("Seleção pronta para o próximo turno.").font(AppTypography.detail).foregroundStyle(.secondary)
            }
            if let usage {
                Divider()
                ConversationContextDetails(usage: usage)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modelRows: some View {
        VStack(spacing: 2) {
            ForEach(matches) { item in modelRow(item).id(item.value) }
        }
    }

    private func effortPicker(_ effort: ConversationViewModel.Control) -> some View {
        Picker("Esforço", selection: Binding(get: { effort.currentValue }, set: { pickOption(effort, $0) })) {
            if !effort.choices.contains(where: { $0.value == effort.currentValue }) { Text("Padrão").tag(effort.currentValue) }
            ForEach(effort.choices) { choice in Text(effortLabel(choice.name)).tag(choice.value) }
        }
    }

    private func modelRow(_ item: ConversationViewModel.Model) -> some View {
        Button {
            if canEdit { pickModel(item.value) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark").opacity(item.value == selected ? 1 : 0).frame(width: 13)
                Text(item.name).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(minHeight: 27)
            .background(item.value == cursor ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat-model-\(item.value)")
        .help(item.name)
        .accessibilityValue(item.value == selected ? "Selecionado" : "")
    }

    private func moveSelection(by change: Int) {
        guard !matches.isEmpty else { return }
        let current = matches.firstIndex { $0.value == cursor } ?? (change > 0 ? -1 : matches.count)
        cursor = matches[min(max(current + change, 0), matches.count - 1)].value
    }
}

private struct ConversationContextDetails: View {
    let usage: ConversationContextUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Janela de contexto").font(AppTypography.itemTitle)
                Spacer()
                Text("\(usage.percent)%").monospacedDigit()
            }
            Text("\(usage.used.formatted()) de \(usage.window.formatted()) tokens")
                .accessibilityIdentifier("chat-context-tokens")
            if usage.isCritical { Label("Uso alto", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
            if usage.estimated == true { Text("Estimativa do agente").foregroundStyle(.secondary) }
            if let entries = usage.categories, !entries.isEmpty {
                ViewThatFits(in: .vertical) {
                    categoryGroups(entries).fixedSize(horizontal: false, vertical: true)
                    ScrollView { categoryGroups(entries) }
                }
                .frame(maxHeight: 155)
            }
        }
        .font(AppTypography.detail)
        .foregroundStyle(.primary)
    }

    private func categoryGroups(_ entries: [ConversationContextUsage.Category]) -> some View {
        let onDemand = entries.filter { $0.onDemand == true }
        return VStack(alignment: .leading, spacing: 4) {
            categories(entries.filter { $0.onDemand != true })
            if !onDemand.isEmpty {
                Text("Sob demanda").foregroundStyle(.secondary)
                categories(onDemand)
            }
        }
    }

    private func categories(_ entries: [ConversationContextUsage.Category]) -> some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            HStack { Text(entry.name); Spacer(); Text(entry.tokens.formatted()).monospacedDigit() }
        }
    }
}

private func effortLabel(_ label: String) -> String {
    switch label.lowercased() {
    case "minimal": "Mínimo"
    case "low": "Baixo"
    case "medium": "Médio"
    case "high": "Alto"
    case "xhigh": "Muito alto"
    default: label
    }
}
