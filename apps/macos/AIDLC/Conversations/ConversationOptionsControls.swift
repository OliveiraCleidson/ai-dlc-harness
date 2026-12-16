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
            ConversationOptionsPopover(model: title, selected: selected, models: models, effort: effort, advanced: advanced,
                                       canEdit: canEdit, pending: pending, feedback: feedback, nextTurn: nextTurn,
                                       usage: usage, pickModel: pickModel, pickOption: pickOption)
        }
        .onChange(of: usage == nil) { unavailable in
            if unavailable { showingContext = false }
        }
    }

    private func trigger(compact: Bool) -> some View {
        Button { showingOptions.toggle() } label: {
            HStack(spacing: 5) {
                if let agent {
                    Image("agent-\(agent.rawValue)").resizable().scaledToFit().frame(width: 14, height: 14)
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

    var body: some View {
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
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(matches) { item in modelRow(item).id(item.value) }
                            }
                        }
                        .frame(height: CGFloat(min(matches.count, 6)) * 27)
                        .onChange(of: cursor) { item in
                            if let item { scroll.scrollTo(item, anchor: .center) }
                        }
                    }
                }
            } else {
                Text(model).font(AppTypography.detail)
            }
            if let effort {
                Picker("Esforço", selection: Binding(get: { effort.currentValue }, set: { pickOption(effort, $0) })) {
                    if !effort.choices.contains(where: { $0.value == effort.currentValue }) { Text("Padrão").tag(effort.currentValue) }
                    ForEach(effort.choices) { choice in Text(effortLabel(choice.name)).tag(choice.value) }
                }
                .pickerStyle(.segmented)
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
        .frame(width: 300)
        .onAppear { searchFocused = models.count > 6 }
    }

    private func modelRow(_ item: ConversationViewModel.Model) -> some View {
        Button {
            if canEdit { pickModel(item.value) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark").opacity(item.value == selected ? 1 : 0).frame(width: 13)
                Text(item.name).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 7)
            .frame(height: 25)
            .background(item.value == cursor ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
