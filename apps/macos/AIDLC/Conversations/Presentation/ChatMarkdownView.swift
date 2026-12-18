import SwiftUI

private struct ChatCopyKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var copyChatText: @MainActor @Sendable (String) -> Void {
        get { self[ChatCopyKey.self] }
        set { self[ChatCopyKey.self] = newValue }
    }
}

struct ChatMarkdownView: View, Equatable {
    @Environment(\.copyChatText) private var copyChatText
    let source: String
    let dark: Bool
    var projectLinks = false
    var projectDirectory = ""
    var projectDocument: String? = nil
    var hideHTMLComments = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.dark == rhs.dark && lhs.projectLinks == rhs.projectLinks &&
            lhs.projectDirectory == rhs.projectDirectory && lhs.projectDocument == rhs.projectDocument &&
            lhs.hideHTMLComments == rhs.hideHTMLComments
    }

    var body: some View {
        let blocks = ChatMarkdown.blocks(in: source, projectLinks: projectLinks, projectDirectory: projectDirectory,
                                         projectDocument: projectDocument, hideHTMLComments: hideHTMLComments)
        let anchors = projectDocument == nil ? [:] : ChatMarkdown.headingAnchors(in: blocks)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let text, let prefix, let heading, let quoted):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if let prefix {
                            Text(prefix)
                                .foregroundStyle(.secondary)
                        }
                        Text(text)
                            .font(heading.map(AppTypography.markdownHeading) ?? AppTypography.body)
                            .lineSpacing(AppTypography.readingLineSpacing)
                            .accessibilityAddTraits(heading == nil ? [] : .isHeader)
                            .textSelection(.enabled)
                    }
                    .font(AppTypography.body)
                    .padding(.leading, prefix == nil && !quoted ? 0 : 12)
                    .padding(.top, heading != nil && index > 0 ? 5 : 0)
                    .overlay(alignment: .leading) {
                        if quoted { Capsule().fill(.secondary.opacity(0.55)).frame(width: 2) }
                    }
                    .id(anchors[index] ?? "block:\(index)")
                case .code(let code, let language):
                    if projectDocument != nil, MermaidBundle.isMermaid(language) {
                        MermaidDiagramView(source: code, dark: dark)
                    } else {
                        codeBlock(code, language: language)
                    }
                }
            }
        }
    }

    private func codeBlock(_ code: String, language: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Código")
                    .font(AppTypography.label)
                    .foregroundStyle(AppTypography.secondaryText)
                Spacer()
                if MermaidBundle.isMermaid(language) {
                    // In the conversation the diagram is drawn only on request.
                    MermaidOnDemand(source: code, dark: dark)
                }
                Button {
                    copyChatText(code)
                } label: {
                    Label("Copiar código", systemImage: "doc.on.doc")
                        .font(AppTypography.detail)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("chat-copy-code")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            Divider()
            ScrollView(.horizontal) {
                Text(CodeHighlight.text(code, language: language, dark: dark))
                    .font(AppTypography.code)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(11)
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
    }
}

private struct MermaidOnDemand: View {
    let source: String
    let dark: Bool
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Ver diagrama", systemImage: "point.3.connected.trianglepath.dotted").font(AppTypography.detail)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("chat-view-diagram")
        .sheet(isPresented: $showing) {
            VStack(alignment: .trailing, spacing: 8) {
                MermaidDiagramView(source: source, dark: dark, enlarged: true)
                    .frame(maxHeight: .infinity, alignment: .top)
                Button("Fechar") { showing = false }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 720)
        }
    }
}

enum CodeHighlight {
    static func text(_ code: String, language: String?, dark: Bool) -> AttributedString {
        var result = AttributedString()
        for token in ChatMarkdown.tokens(in: code, language: language) {
            var part = AttributedString(token.text)
            switch token.tone {
            case .plain: break
            case .comment: part.foregroundColor = AppTypography.secondaryText
            case .literal:
                part.foregroundColor = dark ? Color(red: 0.45, green: 0.85, blue: 0.78)
                    : Color(red: 0.00, green: 0.34, blue: 0.35)
            case .keyword:
                part.foregroundColor = dark ? Color(red: 0.79, green: 0.69, blue: 0.98)
                    : Color(red: 0.38, green: 0.19, blue: 0.60)
            }
            result.append(part)
        }
        return result
    }
}
