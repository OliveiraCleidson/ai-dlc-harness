import AppKit
import Foundation
import SwiftUI

#if !AIDLC_CONTRACT_TESTS
@main
#endif
struct AIDLCApp: App {
    var body: some Scene {
        WindowGroup("AI DLC") {
            JourneyView()
                .environment(\.copyChatText, { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                })
                .environment(\.loadChatImage, loadCachedChatImage)
                .disclosureGroupStyle(TitleDisclosureStyle())
                .background(FillScreenOnOpen())
        }
        .commands { WorkspaceMenuCommands() }

        Window("Movimentos da Pétala", id: "petala-preview") {
            GreetingView()
        }
    }
}

struct WorkspaceMenuActions {
    let showMainTab: @MainActor () -> Void
    let canToggleArtifacts: Bool
    let toggleArtifacts: @MainActor () -> Void
    let canShowAgent: Bool
    let showAgent: @MainActor () -> Void
    let canSearchArtifacts: Bool
    let searchArtifacts: @MainActor () -> Void
    let canMoveTab: Bool
    let moveTab: @MainActor (Int) -> Void
    let openBrowser: @MainActor () -> Void
}

extension FocusedValues {
    private struct WorkspaceMenuKey: FocusedValueKey {
        typealias Value = WorkspaceMenuActions
    }

    var workspaceMenu: WorkspaceMenuActions? {
        get { self[WorkspaceMenuKey.self] }
        set { self[WorkspaceMenuKey.self] = newValue }
    }
}

private struct WorkspaceMenuCommands: Commands {
    @FocusedValue(\.workspaceMenu) private var actions
    @FocusedValue(\.sessionView) private var sessionView

    private var canActInWindow: Bool {
        guard NSApp.modalWindow == nil, let window = NSApp.keyWindow else { return false }
        return !window.isSheet && window.attachedSheet == nil && !(window is NSPanel)
    }

    var body: some Commands {
        CommandMenu("Área de trabalho") {
            Button("Ir à aba principal") {
                if canActInWindow { actions?.showMainTab() }
            }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(actions == nil)

            Button("Mostrar ou ocultar artefatos") {
                if canActInWindow, let actions, actions.canToggleArtifacts { actions.toggleArtifacts() }
            }
                .keyboardShortcut("2", modifiers: [.option, .command])
                .disabled(actions?.canToggleArtifacts != true)

            Button("Mostrar ou ocultar a consulta ao agente") {
                if canActInWindow, let actions, actions.canShowAgent { actions.showAgent() }
            }
                .keyboardShortcut("3", modifiers: [.option, .command])
                .disabled(actions?.canShowAgent != true)

            Button(sessionView?.title ?? "Mostrar conversa") {
                if canActInWindow, let sessionView {
                    actions?.showMainTab()
                    sessionView.toggle()
                }
            }
                .keyboardShortcut("c", modifiers: [.option, .command])
                .disabled(sessionView == nil)

            Button("Buscar artefatos") {
                if canActInWindow, let actions, actions.canSearchArtifacts { actions.searchArtifacts() }
            }
                .keyboardShortcut("f", modifiers: [.shift, .command])
                .disabled(actions?.canSearchArtifacts != true)

            Divider()
            Button("Aba anterior") {
                if canActInWindow, let actions, actions.canMoveTab { actions.moveTab(-1) }
            }
                .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                .disabled(actions?.canMoveTab != true)
            Button("Próxima aba") {
                if canActInWindow, let actions, actions.canMoveTab { actions.moveTab(1) }
            }
                .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                .disabled(actions?.canMoveTab != true)

            Button("Abrir navegador") {
                if canActInWindow { actions?.openBrowser() }
            }
                .keyboardShortcut("b", modifiers: [.option, .command])
                .disabled(actions == nil)
        }
    }
}

private struct FillScreenOnOpen: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowAnchor() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowAnchor: NSView {
        private var didFillScreen = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !didFillScreen else { return }

            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.window === window, !didFillScreen,
                      let screen = window.screen ?? NSScreen.main else { return }
                didFillScreen = true
                window.setFrame(screen.visibleFrame, display: true)
            }
        }
    }
}

private struct GreetingView: View {
    @State private var message = "Carregando…"

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.title2)
            PetalaPreview()
        }
        .padding(24)
        .frame(minWidth: 380, minHeight: 400)
        .task {
            let greeting = await Task.detached(priority: .userInitiated) {
                try? readGreeting()
            }.value
            message = greeting ?? "Falha ao executar a CLI do AIDLC."
        }
    }
}

func readGreeting() throws -> String {
    String(decoding: try AIDLCHelper.run(), as: UTF8.self).trimmingCharacters(in: .newlines)
}
