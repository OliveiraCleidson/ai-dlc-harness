import AppKit
import SwiftUI

@MainActor
final class ChatComposerInput {
    fileprivate weak var editor: NSTextView?

    func accept(_ completion: String, extending draft: String) {
        guard let editor, let window = editor.window, editor.string == draft, !editor.hasMarkedText(),
              completion.hasPrefix(draft), completion != draft else { return }
        window.makeFirstResponder(editor)
        Self.insertSuffix(of: completion, into: editor)
        DispatchQueue.main.async { [weak editor, weak window] in
            guard let editor, let window, editor.window === window, window.isKeyWindow, window.attachedSheet == nil else { return }
            window.makeFirstResponder(editor)
        }
    }

    func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        guard let editor else { return }
        Self.announce(message, in: editor, priority: priority)
    }

    fileprivate static func announce(_ message: String, in editor: NSTextView,
                                     priority: NSAccessibilityPriorityLevel = .medium) {
        guard editor.window?.isKeyWindow == true, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: editor, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: priority.rawValue])
    }

    fileprivate static func insertSuffix(of completion: String, into editor: NSTextView) {
        let draft = editor.string
        let range = NSRange(location: draft.utf16.count, length: 0)
        editor.breakUndoCoalescing()
        editor.insertText(String(completion.dropFirst(draft.count)), replacementRange: range)
        editor.breakUndoCoalescing()
        announce("Texto inserido: \(completion)", in: editor)
    }
}

struct ChatComposer: View {
    struct Suggestion {
        let text: String
        let acceptsReturn: Bool
    }

    let placeholder: String
    @Binding var text: String
    let send: () -> Void
    let input: ChatComposerInput
    var accessibilityID = "chat-composer"
    var suggestion: () -> Suggestion? = { nil }
    var dismissSuggestion: () -> Bool = { false }
    var moveSuggestion: (Int) -> String? = { _ in nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(text + " ")
                .font(AppTypography.body)
                .lineSpacing(AppTypography.editorLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 26, maxHeight: 120, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .topLeading) {
                    ComposerEditor(placeholder: placeholder, text: $text, send: send, input: input,
                                   accessibilityID: accessibilityID,
                                   suggestion: suggestion,
                                   dismissSuggestion: dismissSuggestion, moveSuggestion: moveSuggestion)
                }

            if text.isEmpty {
                Text(placeholder)
                    .font(AppTypography.body)
                    .foregroundStyle(AppTypography.secondaryText)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct ComposerEditor: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let send: () -> Void
    let input: ChatComposerInput
    let accessibilityID: String
    let suggestion: () -> ChatComposer.Suggestion?
    let dismissSuggestion: () -> Bool
    let moveSuggestion: (Int) -> String?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let editor = Editor()
        editor.font = .systemFont(ofSize: AppTypography.bodySize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = AppTypography.editorLineSpacing
        editor.defaultParagraphStyle = paragraph
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.drawsBackground = false
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel(placeholder)
        editor.setAccessibilityIdentifier(accessibilityID)
        input.editor = editor

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.setAccessibilityLabel(placeholder)
        if editor.string != text {
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor

        init(parent: ComposerEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            let unmodified = modifiers.intersection([.shift, .control, .option, .command]).isEmpty
            let selection = textView.selectedRange()
            let atEnd = selection.length == 0 && selection.location == textView.string.utf16.count
            if unmodified && atEnd {
                let offset: Int? = switch commandSelector {
                case #selector(NSResponder.moveDown(_:)): 1
                case #selector(NSResponder.moveUp(_:)): -1
                default: nil
                }
                if let offset, let selection = parent.moveSuggestion(offset) {
                    ChatComposerInput.announce(selection, in: textView)
                    return true
                }
            }
            let tab = commandSelector == #selector(NSResponder.insertTab(_:))
            let newline = commandSelector == #selector(NSResponder.insertNewline(_:))
            if unmodified, atEnd, tab || newline, let candidate = parent.suggestion(),
               tab || candidate.acceptsReturn, candidate.text.hasPrefix(textView.string),
               candidate.text != textView.string {
                ChatComposerInput.insertSuffix(of: candidate.text, into: textView)
                return true
            }
            if tab && unmodified, let window = textView.window {
                window.selectNextKeyView(textView)
                return true
            }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)), let window = textView.window {
                window.selectPreviousKeyView(textView)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return parent.dismissSuggestion()
            }
            guard newline, !modifiers.contains(.shift) else { return false }
            parent.send()
            return true
        }
    }

    private final class Editor: NSTextView {
        private var didFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeFocusObservers()
            guard let window, !didFocus else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameAvailable(_:)),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameAvailable(_:)),
                                                   name: NSWindow.didEndSheetNotification, object: window)
            focusWhenActive()
        }

        @objc private func windowBecameAvailable(_ notification: Notification) { focusWhenActive() }

        private func focusWhenActive() {
            guard let window, !didFocus else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, !didFocus,
                      window.isKeyWindow, window.attachedSheet == nil else { return }
                didFocus = window.makeFirstResponder(self)
                if didFocus { removeFocusObservers() }
            }
        }

        private func removeFocusObservers() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
        }
    }
}
