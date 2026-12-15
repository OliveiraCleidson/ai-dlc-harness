import AppKit
import SwiftUI

struct ChatScrollObserver: NSViewRepresentable {
    @Binding var followsLatest: Bool

    func makeNSView(context: Context) -> ScrollAnchor { ScrollAnchor() }

    func updateNSView(_ view: ScrollAnchor, context: Context) {
        view.onScroll = { followsLatest = $0 }
    }

    final class ScrollAnchor: NSView {
        var onScroll: ((Bool) -> Void)?
        private var lastOrigin: CGFloat?
        private var viewportSize: CGSize?
        private weak var clipView: NSClipView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            clipView = nil
            lastOrigin = nil
            viewportSize = nil
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clipView = clip
            lastOrigin = clip.bounds.minY
            viewportSize = clip.bounds.size
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc private func boundsChanged() {
            guard let clip = clipView else { return }
            let previousOrigin = lastOrigin
            let previousSize = viewportSize
            lastOrigin = clip.bounds.minY
            viewportSize = clip.bounds.size
            guard clip.bounds.size == previousSize, clip.bounds.minY != previousOrigin else { return }
            let remaining = clip.documentRect.maxY - clip.bounds.maxY
            DispatchQueue.main.async { [weak self] in
                self?.onScroll?(remaining <= 55)
            }
        }
    }
}
