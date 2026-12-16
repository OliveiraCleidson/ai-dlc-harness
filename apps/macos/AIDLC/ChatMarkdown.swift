import Foundation

struct ChatMarkdown {
    enum Block {
        case prose(AttributedString, prefix: String?, heading: Int?, quoted: Bool)
        case code(String, language: String?)
    }

    static func blocks(in source: String, projectLinks: Bool = false, projectDirectory: String = "", projectDocument: String? = nil,
                       hideHTMLComments: Bool = false) -> [Block] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return [.prose(AttributedString(source), prefix: nil, heading: nil, quoted: false)]
        }
        if parsed.characters.isEmpty {
            return hideHTMLComments ? [] : [.prose(AttributedString(source), prefix: nil, heading: nil, quoted: false)]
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
            if hideHTMLComments, let inline = run.inlinePresentationIntent,
               inline.contains(.blockHTML) || inline.contains(.inlineHTML) {
                let html = String(fragment.characters)
                let visible = html.replacingOccurrences(of: #"(?s)<!--.*?(?:-->|\z)"#, with: "", options: .regularExpression)
                if visible != html {
                    guard !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    fragment = AttributedString(visible)
                }
            }
            if let link = run.link, !["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                fragment.link = projectLinks ? ProjectDocumentLink.encode(link, directory: projectDirectory, document: projectDocument) : nil
            } else if projectLinks, run.link == nil, run.inlinePresentationIntent?.contains(.code) == true {
                let path = String(fragment.characters)
                if ProjectDocumentLink.isWorkspacePath(path), !(path as NSString).pathExtension.isEmpty {
                    var relative = URLComponents()
                    relative.path = path
                    if let url = relative.url { fragment.link = ProjectDocumentLink.encode(url, directory: "") }
                }
            }
            text.append(fragment)
        }
        if !text.characters.isEmpty { blocks.append(block(text, with: intent)) }
        return blocks
    }

    static func headingAnchors(in blocks: [Block]) -> [Int: String] {
        var result: [Int: String] = [:]
        var used: Set<String> = []
        for (index, block) in blocks.enumerated() {
            guard case .prose(let text, _, .some, _) = block else { continue }
            let heading = String(text.characters).lowercased().precomposedStringWithCanonicalMapping
            let base = heading.unicodeScalars.map { scalar in
                if CharacterSet.whitespacesAndNewlines.contains(scalar) { return "-" }
                return CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_"
                    ? String(scalar) : ""
            }.joined()
            guard !base.isEmpty else { continue }
            var unique = base
            var count = 0
            while !used.insert(unique).inserted {
                count += 1
                unique = "\(base)-\(count)"
            }
            result[index] = unique
        }
        return result
    }

    struct Token {
        enum Tone: Equatable { case plain, comment, literal, keyword }
        let text: String
        let tone: Tone
    }

    static func language(forPath path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name == ".env" || name.hasPrefix(".env.") { return "env" }
        if name == "dockerfile" || name.hasPrefix("dockerfile.") { return "dockerfile" }
        if name == "makefile" || name == "gnumakefile" { return "makefile" }
        let extensionName = (name as NSString).pathExtension
        return syntax[extensionName] == nil ? nil : extensionName
    }

    private static let syntax: [String: NSRegularExpression] = {
        let strings = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"#
        let numbers = #"(?<![\w.])[+-]?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#
        let values = strings + "|" + numbers
        let keywords = #"\b(?:async|await|bool|break|case|catch|class|const|continue|def|defer|else|enum|export|extension|false|False|for|func|function|guard|if|impl|import|interface|let|nil|null|None|package|private|public|return|self|static|struct|switch|throw|true|True|try|type|var|void|while)\b"#
        let keys = #"[\w.-]+(?=\s*[:=])"#
        var result: [String: NSRegularExpression] = [:]
        func add(_ languages: [String], comments: String? = nil, literals: String? = nil, keywords: String) {
            let groups = [comments.map { "(?<comment>\($0))" }, "(?<literal>\(literals ?? values))", "(?<keyword>\(keywords))"]
            guard let expression = try? NSRegularExpression(pattern: groups.compactMap { $0 }.joined(separator: "|")) else { return }
            for language in languages { result[language] = expression }
        }
        add(["swift", "go", "js", "javascript", "mjs", "cjs", "jsx", "ts", "typescript", "tsx", "c", "h", "cpp", "hpp",
             "java", "kt", "kotlin", "rs", "rust", "cs", "csharp"], comments: #"//[^\n]*|(?s:/\*.*?(?:\*/|\z))"#,
            literals: values + #"|\x60(?:\\.|[^\x60\\])*\x60"#, keywords: keywords)
        add(["python", "py", "rb", "ruby", "sh", "bash", "zsh", "fish"], comments: #"(?<!\w)#[^\n]*"#, keywords: keywords)
        add(["json", "excalidraw"], keywords: #"\b(?:true|false|null)\b"#)
        add(["jsonc"], comments: #"//[^\n]*|(?s:/\*.*?(?:\*/|\z))"#, keywords: #"\b(?:true|false|null)\b"#)
        add(["yaml", "yml", "toml", "ini", "env", "properties", "dockerfile", "makefile", "mk"],
            comments: #"(?<!\S)[#;][^\n]*"#, literals: values + #"|\b(?:true|false|null)\b"#,
            keywords: keys + #"|(?m:^\s*(?:FROM|RUN|COPY|WORKDIR|ENV|EXPOSE|CMD|ENTRYPOINT|ARG|USER|VOLUME)\b)"#)
        add(["html", "htm", "xml", "svg", "plist"], comments: #"(?s:<!--.*?(?:-->|\z))"#, literals: strings,
            keywords: #"</?[\w:-]+|/?>|[\w:-]+(?=\s*=)"#)
        add(["css", "scss"], comments: #"(?s:/\*.*?(?:\*/|\z))"#,
            literals: values + #"|#[0-9a-fA-F]{3,8}\b"#, keywords: #"@[\w-]+|[\w-]+(?=\s*:)"#)
        add(["sql"], comments: #"--[^\n]*|(?s:/\*.*?(?:\*/|\z))"#,
            keywords: #"(?i:\b(?:select|from|where|join|on|as|distinct|between|exists|and|or|not|in|group|order|by|having|limit|asc|desc|insert|into|update|delete|values|set|create|alter|drop|table|null|count|sum|primary|key|with)\b)"#)
        add(["mermaid", "mmd"], comments: #"%%[^\n]*"#,
            keywords: #"\b(?:flowchart|graph|sequenceDiagram|classDiagram|erDiagram|stateDiagram(?:-v2)?|gantt|subgraph|participant|end|loop|alt|else|opt|LR|TD|TB|RL|BT)\b|-->|->>|---"#)
        add(["md", "markdown"], comments: #"(?s:<!--.*?(?:-->|\z))"#,
            literals: #"\x60+[^\x60]*\x60+|\[[^\]\n]*\]\([^\)\n]*\)"#,
            keywords: #"(?m:^[^\S\n]{0,3}(?:#{1,6}(?=\s)|[-+*](?=\s)|>|[0-9]+\.(?=\s)))"#)
        add(["diff", "patch"], literals: #"(?m:^\+.*$)"#, keywords: #"(?m:^[-@].*$)"#)
        return result
    }()

    static func tokens(in code: String, language: String?) -> [Token] {
        guard code.utf8.count <= 128 * 1024, let language, let syntax = syntax[language.lowercased()] else {
            return [Token(text: code, tone: .plain)]
        }
        var tokens: [Token] = []
        var index = code.startIndex
        for match in syntax.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let range = Range(match.range, in: code) else { continue }
            if range.lowerBound != index {
                tokens.append(Token(text: String(code[index..<range.lowerBound]), tone: .plain))
            }
            let tone: Token.Tone = match.range(withName: "comment").location != NSNotFound ? .comment
                : match.range(withName: "literal").location != NSNotFound ? .literal : .keyword
            tokens.append(Token(text: String(code[range]), tone: tone))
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

struct ProjectDocumentLink {
    struct Destination: Equatable {
        let path: String
        let anchor: String?
    }

    let path: String
    private let fallback: String?
    private let absolute: Bool
    private let anchor: String?

    init?(_ url: URL) {
        guard let address = URLComponents(url: url, resolvingAgainstBaseURL: false),
              address.scheme == "aidlc-file", let host = address.host, ["project", "absolute"].contains(host),
              address.path.hasPrefix("/"), address.path.count > 1, address.user == nil, address.port == nil else { return nil }
        let options = address.queryItems ?? []
        guard options.count <= 1, options.allSatisfy({ $0.name == "root" }) else { return nil }
        absolute = host == "absolute"
        path = absolute ? address.path : String(address.path.dropFirst())
        fallback = options.first?.value
        anchor = address.fragment.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isWorkspacePath(_ path: String) -> Bool {
        path == "vision.md" || path == "tech-env.md" ||
            ["aidlc-docs/", ".aidlc/", ".aidlc-interface/", "docs/", "code/", "tmp/"].contains(where: path.hasPrefix)
    }

    static func encode(_ url: URL, directory: String, document: String? = nil) -> URL? {
        guard let source = URLComponents(url: url, resolvingAgainstBaseURL: false),
              source.query == nil, source.user == nil, source.port == nil,
              source.scheme == nil || source.scheme?.lowercased() == "file" else { return nil }
        let isFileURL = source.scheme != nil
        guard source.host == nil || (isFileURL && (source.host == "" || source.host == "localhost")) else { return nil }

        var address = URLComponents()
        address.scheme = "aidlc-file"
        address.host = "project"
        address.fragment = source.fragment
        let raw = source.path
        if raw.isEmpty {
            guard !isFileURL, let document, let anchor = source.fragment, !anchor.isEmpty,
                  let normalized = normalize(document) else { return nil }
            address.path = "/" + normalized
        } else if raw.hasPrefix("/") {
            let relative = String(raw.dropFirst())
            guard let normalized = normalize(relative) else { return nil }
            if isFileURL || !isWorkspacePath(relative) {
                address.host = "absolute"
            }
            address.path = "/" + normalized
        } else {
            guard !isFileURL, let normalized = normalize(raw, in: directory) else { return nil }
            address.path = "/" + normalized
            if isWorkspacePath(raw), let rootPath = normalize(raw), rootPath != normalized {
                address.queryItems = [URLQueryItem(name: "root", value: rootPath)]
            }
        }
        return address.url
    }

    func resolve(in projectPath: String) -> Destination? {
        let root = URL(fileURLWithPath: projectPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let prefix = root.path + "/"
        if absolute {
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            guard target.hasPrefix(prefix) else { return nil }
            return resolve([String(target.dropFirst(prefix.count))], under: root, prefix: prefix)
        }
        return resolve([path, fallback].compactMap { $0 }, under: root, prefix: prefix)
    }

    private func resolve(_ candidates: [String], under root: URL, prefix: String) -> Destination? {
        for candidate in candidates {
            guard Self.normalize(candidate) == candidate else { continue }
            let file = root.appendingPathComponent(candidate).resolvingSymlinksInPath()
            guard file.path.hasPrefix(prefix) else { return nil }
            let canonical = String(file.path.dropFirst(prefix.count))
            guard Self.normalize(canonical) == canonical else { return nil }
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return Destination(path: canonical, anchor: anchor)
            }
        }
        return nil
    }

    private static func normalize(_ path: String, in directory: String = "") -> String? {
        let combined = directory.isEmpty ? path : directory + "/" + path
        guard !path.hasPrefix("/"), combined.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:\0")) == nil else { return nil }
        var components: [Substring] = []
        for part in combined.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default:
                guard part.lowercased() != ".git" else { return nil }
                components.append(part)
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }
}
