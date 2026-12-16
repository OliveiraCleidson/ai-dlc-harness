import SwiftUI

struct WorkspaceTabBar: View {
    @ObservedObject var tabs: WorkspaceTabs
    let scope: WorkspaceTabs.Scope
    let availability: [SetupAgent: AgentAvailability]
    let mainTitle: String
    let mainSymbol: String
    @Environment(\.appearsActive) private var activeWindow
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let active = tabs.active(in: scope).id
        HStack(spacing: 6) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(tabs.tabs(in: scope)) { tab in
                            tabItem(tab, selected: tab.id == active).id(tab.id)
                        }
                    }
                }
                .onAppear { scroll.scrollTo(active) }
                .onChange(of: active) { scroll.scrollTo($0) }
            }
            .id(scope)
            Menu {
                Section("Nova conversa") {
                    ForEach(SetupAgent.allCases, id: \.self) { agent in
                        Button {
                            openChat(agent)
                        } label: {
                            Label(agent.name + (availability[agent]?.state == .ready ? "" : " · Indisponível"),
                                  systemImage: "bubble.left")
                        }
                        .disabled(availability[agent]?.state != .ready)
                        .accessibilityIdentifier("workspace-agent-\(agent.rawValue)")
                    }
                }
            } label: {
                Label("Nova aba de conversa", systemImage: "plus")
                    .labelStyle(.iconOnly).frame(width: 22, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Nova aba de conversa")
            .accessibilityIdentifier("workspace-tab-add")
            .help("Nova aba de conversa")
            Menu {
                Button("Abrir navegador", systemImage: "globe") { tabs.openBrowser(in: scope) }
            } label: {
                Label("Mais opções de abas", systemImage: "ellipsis")
                    .labelStyle(.iconOnly).frame(width: 22, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Mais opções de abas")
            .accessibilityIdentifier("workspace-tab-more")
            .help("Opções de navegação")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    let openChat: (SetupAgent) -> Void

    private func tabItem(_ tab: WorkspaceTabs.Tab, selected: Bool) -> some View {
        let (title, symbol) = label(for: tab.content)
        let document = switch tab.content {
        case .file(let document): document
        default: nil as WorkspaceDocument?
        }
        return HStack(spacing: 2) {
            Button { tabs.select(tab.id, in: scope) } label: {
                Label(title, systemImage: symbol).lineLimit(1)
                    .frame(maxWidth: 175, alignment: .leading)
                    .frame(minHeight: 20)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .accessibilityLabel(title)
            .accessibilityValue(document.map { $0.fixed ? "Fixado" : $0.isTemporary ? "Prévia" : "Aberto" } ?? "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(identifier(for: tab.id))
            .help(tab.documentPath ?? title)
            if let document {
                if document.fixed {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                        .accessibilityHidden(true)
                } else {
                    Button {
                        tabs.pinFile(document.path, in: scope)
                    } label: {
                        Image(systemName: "pin").frame(width: 12, height: 20)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .accessibilityLabel("Fixar prévia")
                    .help("Fixar prévia")
                }
            }
            if tab.id != .main {
                Button { tabs.close(tab.id, in: scope) } label: {
                    Image(systemName: "xmark").frame(width: 12, height: 20)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .accessibilityLabel("Fechar \(title)")
                .accessibilityIdentifier("\(identifier(for: tab.id))-close")
                .help("Fechar \(title)")
            }
        }
        .padding(2)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8)
            shape.fill(tabFill(selected: selected))
                .overlay {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.36 : 0.08))
                }
                .allowsHitTesting(false)
        }
        .font(AppTypography.detail)
    }

    private func tabFill(selected: Bool) -> Color {
        if selected {
            return activeWindow ? .accentColor.opacity(contrast == .increased ? 0.24 : 0.17) : .primary.opacity(0.10)
        }
        return .primary.opacity(0.035)
    }

    private func label(for content: WorkspaceTabs.Content) -> (String, String) {
        switch content {
        case .main: (mainTitle, mainSymbol)
        case .assistant(let agent, let session): (session.title == "Nova conversa" ? agent.name : session.title, "bubble.left")
        case .file(let document): (URL(fileURLWithPath: document.path).lastPathComponent, "doc.text")
        case .website: ("Navegador", "globe")
        case .report(let path): path == WorkspaceDocument.prototypePath
            ? ("Protótipo", "rectangle.on.rectangle") : (URL(fileURLWithPath: path).lastPathComponent, "globe")
        }
    }

    private func identifier(for id: WorkspaceTabs.ID) -> String {
        switch id {
        case .main: "workspace-tab-main"
        case .assistant(let id): "workspace-tab-chat-\(id)"
        case .file(let path): "workspace-tab-file-\(path)"
        case .website(let id): "workspace-tab-web-\(id)"
        case .report(let path): "workspace-tab-report-\(path)"
        }
    }
}
