import AppKit
import SwiftUI

struct WorkspaceButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool

        @Environment(\.appearsActive) private var active
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        private var pointed: Bool { hovering && enabled && active }
        private var pressedHere: Bool { pressed && enabled && active }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            label
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .foregroundStyle(enabled ? Color.primary : Color.secondary)
                .contentShape(Rectangle())
                .background(fill, in: shape)
                .overlay {
                    shape.strokeBorder(outline, lineWidth: focused && active ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pointed)
                .background {
                    PointerTracking { hovering = $0 }
                }
                .onChange(of: active) { if !$0 { hovering = false } }
        }

        private var fill: Color {
            if selected {
                guard active && enabled else { return .primary.opacity(0.10) }
                if pressedHere { return .accentColor.opacity(0.32) }
                return .accentColor.opacity(pointed || contrast == .increased ? 0.24 : 0.17)
            }
            if pressedHere { return .primary.opacity(0.17) }
            if pointed { return .primary.opacity(contrast == .increased ? 0.14 : 0.08) }
            return .clear
        }

        private var outline: Color {
            if focused && enabled && active { return .accentColor }
            if selected && contrast == .increased { return .primary.opacity(0.58) }
            return .clear
        }
    }
}

private struct PointerTracking: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHover = onHover
    }

    final class TrackingView: NSView {
        var onHover: ((Bool) -> Void)?
        private var pointerArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerArea { removeTrackingArea(pointerArea) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: self)
            addTrackingArea(area)
            pointerArea = area
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }

        override func mouseExited(with event: NSEvent) { onHover?(false) }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
