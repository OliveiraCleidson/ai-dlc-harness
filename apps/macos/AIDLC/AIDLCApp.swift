import AppKit
import Foundation
import SwiftUI

@main
struct AIDLCApp: App {
    var body: some Scene {
        WindowGroup("AI DLC") {
            JourneyView()
                .background(FillScreenOnOpen())
        }

        Window("Movimentos da Pétala", id: "petala-preview") {
            GreetingView()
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

private func readGreeting() throws -> String {
    String(decoding: try AIDLCHelper.run(), as: UTF8.self).trimmingCharacters(in: .newlines)
}
