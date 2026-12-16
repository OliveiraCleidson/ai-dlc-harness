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

    func replace(_ range: NSRange, with text: String, in draft: String) {
        guard let editor, editor.string == draft, !editor.hasMarkedText(), Range(range, in: draft) != nil else { return }
        editor.window?.makeFirstResponder(editor)
        Self.insertCompletion(text, replacing: range, in: editor)
    }

    func focus() { if let editor { editor.window?.makeFirstResponder(editor) } }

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
        insert(String(completion.dropFirst(draft.count)), replacing: range, in: editor)
    }

    fileprivate static func insertCompletion(_ text: String, replacing range: NSRange, in editor: NSTextView) {
        let end = NSMaxRange(range)
        let prefix = (editor.string as NSString).substring(with: range)
        if editor.selectedRange() == NSRange(location: end, length: 0), text.utf16.starts(with: prefix.utf16) {
            let suffix = String(decoding: text.utf16.dropFirst(range.length), as: UTF16.self)
            insert(suffix, replacing: NSRange(location: end, length: 0), in: editor)
        } else {
            insert(text, replacing: range, in: editor)
        }
    }

    fileprivate static func insert(_ text: String, replacing range: NSRange, in editor: NSTextView) {
        editor.breakUndoCoalescing()
        editor.insertText(text, replacementRange: range)
        editor.breakUndoCoalescing()
        announce("Texto inserido: \(text)", in: editor)
    }
}

struct ChatComposer: View {
    struct Suggestion {
        let text: String
        let acceptsReturn: Bool
        var range: NSRange? = nil
        var accepted: (() -> Void)? = nil
    }

    let placeholder: String
    @Binding var text: String
    let send: () -> Void
    let input: ChatComposerInput
    var accessibilityID = "chat-composer"
    var suggestion: () -> Suggestion? = { nil }
    var dismissSuggestion: () -> Bool = { false }
    var moveSuggestion: (Int) -> String? = { _ in nil }
    var selectionChanged: (NSRange) -> Void = { _ in }
    var recall: (Int) -> String? = { _ in nil }
    var alternativeSend: () -> Void = {}
    var suggestionLoading: () -> Bool = { false }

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
                                   dismissSuggestion: dismissSuggestion, moveSuggestion: moveSuggestion,
                                   selectionChanged: selectionChanged, recall: recall,
                                   alternativeSend: alternativeSend, suggestionLoading: suggestionLoading)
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
    let selectionChanged: (NSRange) -> Void
    let recall: (Int) -> String?
    let alternativeSend: () -> Void
    let suggestionLoading: () -> Bool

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
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            context.coordinator.refreshStyle(editor)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor

        init(parent: ComposerEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
            parent.selectionChanged(editor.selectedRange())
            refreshStyle(editor)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, !editor.hasMarkedText(), editor.string == parent.text else { return }
                parent.selectionChanged(editor.selectedRange())
            }
        }

        @MainActor func refreshStyle(_ editor: NSTextView) {
            guard !editor.hasMarkedText(), let layout = editor.layoutManager else { return }
            let range = NSRange(location: 0, length: editor.string.utf16.count)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
            for (span, style) in ComposerMarkdown.spans(in: editor.string) {
                let color: NSColor = switch style {
                case .heading, .emphasis: .labelColor
                case .code: .systemPurple
                case .link: .linkColor
                }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: span)
                if style == .emphasis || style == .heading || style == .link {
                    layout.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: span)
                }
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            let unmodified = modifiers.intersection([.shift, .control, .option, .command]).isEmpty
            let selection = textView.selectedRange()
            parent.selectionChanged(selection)
            let atEnd = selection.length == 0 && selection.location == textView.string.utf16.count
            if unmodified && selection.length == 0 {
                let offset: Int? = switch commandSelector {
                case #selector(NSResponder.moveDown(_:)): 1
                case #selector(NSResponder.moveUp(_:)): -1
                default: nil
                }
                if let offset, let selection = parent.moveSuggestion(offset) {
                    ChatComposerInput.announce(selection, in: textView)
                    return true
                }
                if let offset, let recalled = parent.recall(offset) {
                    ChatComposerInput.insert(recalled, replacing: NSRange(location: 0, length: textView.string.utf16.count), in: textView)
                    return true
                }
            }
            let tab = commandSelector == #selector(NSResponder.insertTab(_:))
            let newline = commandSelector == #selector(NSResponder.insertNewline(_:))
            if unmodified, tab || newline, let candidate = parent.suggestion(), tab || candidate.acceptsReturn {
                if let range = candidate.range, Range(range, in: textView.string) != nil {
                    ChatComposerInput.insertCompletion(candidate.text, replacing: range, in: textView)
                    candidate.accepted?()
                    return true
                }
                if atEnd, candidate.text.hasPrefix(textView.string), candidate.text != textView.string {
                    ChatComposerInput.insertSuffix(of: candidate.text, into: textView)
                    return true
                }
            }
            if unmodified && (tab || newline) && parent.suggestionLoading() { return true }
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
            if modifiers.contains(.command) {
                if NSApp.currentEvent?.isARepeat != true { parent.alternativeSend() }
                return true
            }
            guard unmodified else { return false }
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
