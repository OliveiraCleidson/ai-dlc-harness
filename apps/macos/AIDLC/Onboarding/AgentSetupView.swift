import SwiftUI

struct AgentSetupView: View {
    @ObservedObject var discovery: AgentDiscovery
    let selectedAgent: SetupAgent?
    let onChoose: (SetupAgent) -> Void
    let onBack: () -> Void
    let onSelect: (SetupAgent) -> Void

    @FocusState private var focusedAgent: SetupAgent?
    #if DEBUG
    @State private var debugAgent: SetupAgent?
    #endif

    private let accent = Color(red: 0.60, green: 0.22, blue: 0.38)
    private let columns = [GridItem(.adaptive(minimum: 235), spacing: 14)]
    private var scanning: Bool { discovery.isChecking }
    private var selectedReady: Bool {
        selectedAgent.flatMap { discovery.availability[$0]?.state } == .ready
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(SetupAgent.allCases, id: \.self) { agent in
                            card(for: agent, status: discovery.availability[agent])
                        }
                    }

                    if discovery.status == .failed {
                        Label("Não foi possível concluir a verificação das CLIs. Tente novamente.", systemImage: "exclamationmark.circle")
                            .font(AppTypography.detail)
                            .accessibilityIdentifier("agent-discovery-error")
                    }

                    if let notice = discovery.installNotice {
                        Label(notice.message, systemImage: notice.failed ? "exclamationmark.circle" : "checkmark.circle")
                            .font(AppTypography.detail)
                            .foregroundStyle(notice.failed ? Color.primary : AppTypography.secondaryText)
                            .accessibilityIdentifier("agent-setup-notice")
                    }
                }
                .padding(24)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }

            Divider()

            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 15)
                .frame(maxWidth: 680)
        }
        .background {
            LinearGradient(colors: [accent.opacity(0.13), Color(nsColor: .windowBackgroundColor)],
                           startPoint: .topLeading, endPoint: .center)
                .ignoresSafeArea()
        }
        #if DEBUG
        .sheet(item: $debugAgent) { agent in
            ACPDebugView(agent: agent)
        }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Escolha seu agente")
                .font(AppTypography.pageTitle)
                .accessibilityAddTraits(.isHeader)
            Text("O AI DLC usa uma CLI para conversar com seu agente. Qual você quer usar?")
                .font(AppTypography.body)
                .lineSpacing(AppTypography.readingLineSpacing)
                .foregroundStyle(AppTypography.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Voltar", action: onBack)
                .disabled(discovery.installing != nil)

            if scanning {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Verificando agentes")
            }

            Button {
                discovery.start(force: true)
            } label: {
                Label("Verificar novamente", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .disabled(scanning || discovery.installing != nil)
            .help("Verificar novamente")

            Spacer()

            #if DEBUG
            Button("Testar conexão") { debugAgent = selectedAgent }
                .disabled(discovery.installing != nil || !selectedReady)
            #endif

            Button("Usar agente") {
                guard let selectedAgent, selectedReady else { return }
                onSelect(selectedAgent)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(accent)
            .keyboardShortcut(.defaultAction)
            .disabled(discovery.installing != nil || !selectedReady)
        }
        .font(AppTypography.label)
    }

    private func card(for agent: SetupAgent, status: AgentAvailability?) -> some View {
        let isSelected = selectedAgent == agent
        let state = status?.state

        return VStack(alignment: .leading, spacing: 9) {
            Button {
                onChoose(agent)
                discovery.clearInstallNotice()
            } label: {
                HStack(spacing: 10) {
                    AgentBrandMark(agent: agent, size: 23)
                        .frame(width: 42, height: 42)
                        .background(agent.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(agent.name).font(AppTypography.itemTitle)
                        Text(agent.vendor).font(AppTypography.detail).foregroundStyle(AppTypography.secondaryText)
                    }
                    Spacer(minLength: 1)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? accent : Color.secondary.opacity(0.62))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedAgent, equals: agent)
            .accessibilityLabel(agent.name)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Label(status?.transport == "app-server" ? "App Server verificado" : state?.label ?? (scanning ? "Verificando" : "Sem resultado"),
                  systemImage: state?.symbol ?? "ellipsis.circle")
                .font(AppTypography.label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background((state?.color ?? .secondary).opacity(0.13), in: Capsule())

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    cardAction(for: agent, status: status)
                    Spacer(minLength: 0)
                    commandLabel(for: status)
                }
                VStack(alignment: .leading, spacing: 5) {
                    cardAction(for: agent, status: status)
                    commandLabel(for: status)
                }
            }
            .font(AppTypography.detail)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(isSelected || focusedAgent == agent ? accent.opacity(0.92) : Color.primary.opacity(0.12),
                              lineWidth: isSelected || focusedAgent == agent ? 1.7 : 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func commandLabel(for status: AgentAvailability?) -> some View {
        if let command = status?.command {
            Text(command)
                .font(AppTypography.metadata.monospaced())
                .foregroundStyle(AppTypography.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(status?.cliPath ?? command)
        }
    }

    @ViewBuilder
    private func cardAction(for agent: SetupAgent, status: AgentAvailability?) -> some View {
        if discovery.installing == agent {
            Label("Instalando adaptador…", systemImage: "arrow.down.circle")
                .foregroundStyle(.secondary)
        } else {
            switch status?.state {
            case .ready:
                Text(status?.transport == "app-server" ? "Codex nativo" : status?.cliPath == nil ? "CLI incluída no adaptador" : agent.transport)
                    .foregroundStyle(AppTypography.secondaryText)
            case .missingCLI:
                Link("Instalar CLI", destination: agent.installGuide)
            case .updateCLI:
                Link("Atualizar CLI", destination: agent.installGuide)
            case .missingAdapter, .unverified:
                if !agent.requiresAdapter {
                    Link("Ver instruções", destination: agent.acpGuide)
                } else if status?.canInstallAdapter == true {
                    Button(status?.state == .missingAdapter ? "Instalar ACP" : "Atualizar ACP") {
                        Task {
                            if await discovery.install(agent) { onChoose(agent) }
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityHint("Adaptador de \(agent.name)")
                    .disabled(scanning || discovery.installing != nil)
                } else {
                    Link("Obter Node.js e npm", destination: URL(string: "https://nodejs.org/en/download")!)
                }
            default:
                Color.clear.accessibilityHidden(true)
            }
        }
    }


}

struct AgentBrandMark: View {
    let agent: SetupAgent
    let size: CGFloat

    var body: some View {
        let original = agent == .antigravity || agent == .kiro
        Image("agent-\(agent.rawValue)")
            .renderingMode(original ? .original : .template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(agent == .claude ? Color(red: 217.0 / 255, green: 119.0 / 255, blue: 87.0 / 255) :
                Color(nsColor: .labelColor))
            .clipShape(RoundedRectangle(cornerRadius: agent == .kiro ? size * 0.2 : 0))
            .accessibilityHidden(true)
    }
}

private extension SetupAgent {
    var color: Color {
        switch self {
        case .claude: Color(red: 0.86, green: 0.46, blue: 0.33)
        case .codex: Color(red: 0.39, green: 0.60, blue: 0.95)
        case .antigravity: Color(red: 0.33, green: 0.61, blue: 0.87)
        case .kiro: Color(red: 0.68, green: 0.44, blue: 0.96)
        }
    }
}

private extension AgentAvailability.State {
    var label: String {
        switch self {
        case .ready: "ACP verificado"
        case .missingCLI: "CLI não encontrada"
        case .missingAdapter: "ACP a instalar"
        case .updateCLI: "Atualização necessária"
        case .unverified: "ACP não verificado"
        }
    }

    var symbol: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .missingCLI, .missingAdapter: "arrow.down.circle"
        case .updateCLI: "arrow.up.circle"
        case .unverified: "exclamationmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .missingCLI, .missingAdapter: .secondary
        case .updateCLI, .unverified: .orange
        }
    }
}
