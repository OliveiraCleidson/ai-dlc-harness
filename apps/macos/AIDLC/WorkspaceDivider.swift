import AppKit
import SwiftUI

enum WorkspacePanelLimits {
    static let left = 172.0...380.0
    static let right = 220.0...500.0
    static let contentMinimum = 410.0
    static let divider = 9.0

    static func width(_ requested: Double, in range: ClosedRange<Double>, available: Double) -> Double {
        max(range.lowerBound, min(requested, range.upperBound, available))
    }
}

struct WorkspaceDivider: View {
    let label: String
    let width: Double
    let direction: Double
    let resize: (Double) -> Void
    @GestureState private var dragging = false
    @State private var startWidth: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .overlay {
                Rectangle().fill(hovering || dragging ? Color.accentColor : Color(nsColor: .separatorColor))
                    .frame(width: hovering || dragging ? 2 : 1)
            }
            .frame(width: WorkspacePanelLimits.divider)
            .background(ResizeCursorRegion())
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { gesture in
                    if startWidth == nil { startWidth = width }
                    resize((startWidth ?? width) + direction * gesture.translation.width)
                }
                .onEnded { _ in
                    startWidth = nil
                })
            .onChange(of: dragging) { if !$0 { startWidth = nil } }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(width)) pontos")
            .accessibilityAdjustableAction { adjustment in
                switch adjustment {
                case .increment: resize(width + 20)
                case .decrement: resize(width - 20)
                @unknown default: break
                }
            }
    }
}

private struct ResizeCursorRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { CursorView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class CursorView: NSView {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(visibleRect, cursor: .resizeLeftRight)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
