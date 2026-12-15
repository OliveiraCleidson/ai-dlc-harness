import Foundation

struct ChatMarkdown {
    enum Block {
        case prose(AttributedString, prefix: String?, heading: Int?, quoted: Bool)
        case code(String, language: String?)
    }

    static func blocks(in source: String, projectLinks: Bool = false, projectDirectory: String = "") -> [Block] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options),
              !parsed.characters.isEmpty else {
            return [.prose(AttributedString(source), prefix: nil, heading: nil, quoted: false)]
        }

        var blocks: [Block] = []
        var text = AttributedString()
        var intent: PresentationIntent?
        for run in parsed.runs {
            if run.presentationIntent != intent, !text.characters.isEmpty {
                blocks.append(block(text, with: intent))
                text = AttributedString()
            }
            intent = run.presentationIntent
            var fragment = AttributedString(parsed[run.range])
            fragment.presentationIntent = nil
            if let link = run.link, !["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                fragment.link = projectLinks ? projectLink(link, directory: projectDirectory) : nil
            } else if projectLinks, run.link == nil, run.inlinePresentationIntent?.contains(.code) == true {
                let path = String(fragment.characters)
                if path.hasPrefix("aidlc-docs/") || path == "vision.md" || path == "tech-env.md" {
                    var relative = URLComponents()
                    relative.path = path
                    if let url = relative.url { fragment.link = projectLink(url, directory: "") }
                }
            }
            text.append(fragment)
        }
        if !text.characters.isEmpty { blocks.append(block(text, with: intent)) }
        return blocks
    }

    private static func projectLink(_ link: URL, directory: String) -> URL? {
        guard link.scheme == nil, link.host == nil, link.query == nil, link.fragment == nil,
              !link.path.isEmpty, !link.path.hasPrefix("/") else { return nil }
        let trimmed = link.path.hasPrefix("./") ? String(link.path.dropFirst(2)) : link.path
        var address = URLComponents()
        address.scheme = "aidlc-file"
        address.host = "project"
        address.path = "/" + (directory.isEmpty ? trimmed : directory + "/" + trimmed)
        return address.url
    }

    struct Token {
        enum Tone { case plain, comment, literal, keyword }
        let text: String
        let tone: Tone
    }

    private static let languages: Set<String> = [
        "swift", "go", "python", "py", "sh", "bash", "zsh", "js", "javascript", "ts", "typescript", "json"
    ]

    private static let syntax = try? NSRegularExpression(
        pattern: #"(?://[^\n]*|#[^\n]*)|(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?\b)|\b(?:async|await|break|case|class|const|continue|def|else|enum|export|false|for|func|function|guard|if|import|let|nil|null|package|private|public|return|struct|switch|throw|true|try|var|while)\b"#
    )

    static func tokens(in code: String, language: String?) -> [Token] {
        guard let language, languages.contains(language.lowercased()), let syntax else {
            return [Token(text: code, tone: .plain)]
        }
        var tokens: [Token] = []
        var index = code.startIndex
        for match in syntax.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let range = Range(match.range, in: code) else { continue }
            if range.lowerBound != index {
                tokens.append(Token(text: String(code[index..<range.lowerBound]), tone: .plain))
            }
            let text = String(code[range])
            let tone: Token.Tone
            if text.hasPrefix("//") || text.hasPrefix("#") {
                tone = .comment
            } else if text.hasPrefix("\"") || text.hasPrefix("'") || text.first?.isNumber == true {
                tone = .literal
            } else {
                tone = .keyword
            }
            tokens.append(Token(text: text, tone: tone))
            index = range.upperBound
        }
        if index != code.endIndex { tokens.append(Token(text: String(code[index...]), tone: .plain)) }
        return tokens
    }

    private static func block(_ text: AttributedString, with intent: PresentationIntent?) -> Block {
        var heading: Int?
        var ordinal: Int?
        var ordered = false
        var quoted = false
        for part in intent?.components ?? [] {
            switch part.kind {
            case .codeBlock(let language):
                return .code(String(text.characters), language: language)
            case .header(let level):
                heading = level
            case .listItem(let index):
                if ordinal == nil { ordinal = index }
            case .orderedList:
                ordered = true
            case .blockQuote:
                quoted = true
            default:
                break
            }
        }
        return .prose(text, prefix: ordinal.map { ordered ? "\($0)." : "•" }, heading: heading, quoted: quoted)
    }
}
