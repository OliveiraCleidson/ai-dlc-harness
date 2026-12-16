import Foundation

struct ComposerToken: Equatable {
    enum Kind: String { case file = "@", command = "/", skill = "$" }
    let kind: Kind
    let range: NSRange
    let query: String

    private static let pattern = try! NSRegularExpression(pattern: #"(?<!\S)([@/$])("(?:\\.|[^"\n\\])*"?|[^\s"]*)"#)

    static func find(in text: String, selection: NSRange) -> Self? {
        let source = text as NSString
        guard selection.length == 0, selection.location <= source.length else { return nil }
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let start = match.range.location + 1
            guard selection.location >= start, selection.location <= NSMaxRange(match.range),
                  let kind = Kind(rawValue: source.substring(with: match.range(at: 1))) else { continue }
            let query = source.substring(with: NSRange(location: start, length: selection.location - start))
            return Self(kind: kind, range: match.range, query: query.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        }
        return nil
    }

    static func reference(_ path: String) -> String {
        guard path.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return "@" + path }
        return "@\"" + path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func contains(_ completion: String, in text: String) -> Bool {
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).contains {
            source.substring(with: $0.range) == completion
        }
    }
}

enum ComposerDelivery {
    static func canAdvance(explicit: Bool, stopped: Bool, permission: Bool, review: Bool) -> Bool {
        !explicit && !stopped && !permission && !review
    }
}

struct ComposerQuote: Codable, Equatable {
    let messageID: UUID
    let text: String
    let author: String
}

struct ComposerImage: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let bytes: Int
    let path: String
}

struct ComposerTextAttachment: Codable, Equatable {
    let name: String
    let text: String
}

struct ComposerDraftDetails: Codable, Equatable {
    var quote: ComposerQuote?
    var textFile: ComposerTextAttachment?
    var images: [ComposerImage] = []
    var references: [String]?
    var skillNames: [String]?

    func activeReferences(in draft: String) -> [String] {
        (references ?? []).filter { ComposerToken.contains(ComposerToken.reference($0), in: draft) }
    }

    func activeSkills(in draft: String) -> [String] {
        (skillNames ?? []).filter { ComposerToken.contains("$" + $0, in: draft) }
    }

    func prompt(_ draft: String) -> String {
        var sections: [String] = []
        if let quote {
            let lines = quote.text.split(separator: "\n", omittingEmptySubsequences: false)
            sections.append("Trecho citado de \(quote.author):\n" + lines.map { "> " + $0 }.joined(separator: "\n"))
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { sections.append(text) }
        if let textFile { sections.append("Arquivo anexado: \(textFile.name)\n\n\(textFile.text)") }
        return sections.joined(separator: "\n\n")
    }
}

struct ComposerQueueItem: Codable, Equatable, Identifiable {
    enum State: String, Codable { case waiting, submitting, uncertain }
    let id: UUID
    var draft: String
    var details: ComposerDraftDetails
    var state: State = .waiting
    var session: String?
    var model: String?
    var options: [String: String] = [:]

    var text: String { details.prompt(draft) }
}

enum ComposerMarkdown {
    enum Style: Equatable { case heading, emphasis, code, link }
    private static let rules: [(NSRegularExpression, Style)] = [
        (try! NSRegularExpression(pattern: #"(?m)^#{1,6}[ \t]+[^\n]+"#), .heading),
        (try! NSRegularExpression(pattern: #"\*\*[^*\n]+\*\*|(?<!\*)\*[^*\n]+\*(?!\*)"#), .emphasis),
        (try! NSRegularExpression(pattern: #"\[[^\]\n]+\]\([^\)\n]+\)"#), .link),
        (try! NSRegularExpression(pattern: #"```[\s\S]*?(?:```|$)|`[^`\n]+`"#), .code),
    ]

    static func spans(in text: String) -> [(NSRange, Style)] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return rules.flatMap { expression, style in
            expression.matches(in: text, range: range).map { ($0.range, style) }
        }
    }
}
