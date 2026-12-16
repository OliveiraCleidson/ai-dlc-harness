import SwiftUI

struct WorkspaceTabBar: View {
    @ObservedObject var tabs: WorkspaceTabs
    let scope: WorkspaceTabs.Scope
    let availability: [SetupAgent: AgentAvailability]
    let mainTitle: String
    let mainSymbol: String

    var body: some View {
        let active = tabs.active(in: scope).id
        HStack(spacing: 6) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(tabs.tabs(in: scope)) { tab in
                            tabItem(tab).id(tab.id)
                        }
                    }
                }
                .onAppear { scroll.scrollTo(active) }
                .onChange(of: active) { scroll.scrollTo($0) }
                .onChange(of: scope) { _ in scroll.scrollTo(active) }
            }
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

    private func tabItem(_ tab: WorkspaceTabs.Tab) -> some View {
        let selected = tabs.active(in: scope).id == tab.id
        let (title, symbol) = label(for: tab.content)
        return HStack(spacing: 5) {
            Button { tabs.select(tab.id, in: scope) } label: {
                Label(title, systemImage: symbol).lineLimit(1)
                    .frame(maxWidth: 175, alignment: .leading)
            }
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(identifier(for: tab.id))
            .help(title)
            if case .file(let document) = tab.content, !document.fixed, selected {
                Button {
                    tabs.openFile(document.path, in: scope, fixed: true)
                } label: {
                    Image(systemName: "pin")
                }
                .accessibilityLabel("Fixar prévia")
                .help("Fixar prévia")
            }
            if tab.id != .main {
                Button { tabs.close(tab.id, in: scope) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Fechar \(title)")
            }
        }
        .font(AppTypography.detail)
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(minHeight: 27)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
    }

    private func label(for content: WorkspaceTabs.Content) -> (String, String) {
        switch content {
        case .main: (mainTitle, mainSymbol)
        case .assistant(let agent, _): (agent.name, "bubble.left")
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
