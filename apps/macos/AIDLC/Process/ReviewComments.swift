import Foundation

/// A block a person can comment: a heading, a paragraph, a list item, or a
/// table row of a Markdown document. Code blocks are skipped.
struct ReviewBlock: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable, Equatable { case heading, paragraph, item, row }

    /// Position among the blocks of the document.
    let id: Int
    let kind: Kind
    /// The nearest heading above the block.
    let section: String?
    /// The block text on one line, with Markdown markers removed.
    let text: String

    var excerpt: String { ReviewComments.clip(text, ReviewComments.excerptLimit) }
}

/// A comment anchored to a block. The anchor is the block text, so the
/// comment can find the block again in a new revision.
struct ReviewComment: Codable, Sendable, Equatable, Identifiable {
    enum Anchor: String, Codable, Sendable, Equatable {
        /// The block is where it was.
        case kept
        /// The block is in the document, at another position.
        case moved
        /// The block is no longer in the document: "trecho mudou".
        case changed
    }

    let id: String
    let document: String
    var section: String?
    let anchor: String
    var position: Int
    var body: String
    var state: Anchor = .kept

    var excerpt: String { ReviewComments.clip(anchor, ReviewComments.excerptLimit) }
}

/// The local draft of a stop: its comments and the free text of the request,
/// at the revision they were written against.
struct ReviewCommentDraft: Codable, Sendable, Equatable {
    var revision: String
    var comments: [ReviewComment] = []
    var extra = ""

    var isEmpty: Bool { comments.isEmpty && extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum ReviewComments {
    static let maxComments = 30
    static let bodyLimit = 2_000
    static let anchorLimit = 1_000
    static let excerptLimit = 160
    static let extraLimit = 8_000

    /// The draft key of a stop. The revision lives in the payload, so a new
    /// revision rebases the draft instead of losing it.
    static func key(project: String, kind: String, unit: String?) -> String {
        "review-comments:\(project):\(kind):\(unit ?? "-")"
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    /// Splits Markdown into commentable blocks.
    static func blocks(_ markdown: String) -> [ReviewBlock] {
        var blocks: [ReviewBlock] = []
        var section: String?
        var paragraph: [String] = []
        var fence: String?
        func append(_ kind: ReviewBlock.Kind, _ text: String) {
            let clean = normalize(text)
            guard !clean.isEmpty else { return }
            blocks.append(ReviewBlock(id: blocks.count, kind: kind, section: kind == .heading ? nil : section, text: clean))
        }
        func flush() {
            if !paragraph.isEmpty { append(.paragraph, paragraph.joined(separator: " ")) }
            paragraph = []
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                fence = String(line.prefix(3))
                continue
            }
            if line.isEmpty || line.hasPrefix("<!--") {
                flush()
                continue
            }
            if let heading = heading(line) {
                flush()
                append(.heading, heading)
                section = normalize(heading)
            } else if let item = item(line) {
                flush()
                append(.item, item)
            } else if line.hasPrefix("|") {
                flush()
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { append(.row, cells.joined(separator: " · ")) }
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    /// Finds each comment of the document again in its new blocks. The same
    /// text at the same position is kept, elsewhere is moved, and missing is
    /// marked as changed. Comments on other documents stay as they are.
    static func rebase(_ comments: [ReviewComment], document: String, blocks: [ReviewBlock]) -> [ReviewComment] {
        comments.map { comment in
            guard comment.document == document else { return comment }
            var next = comment
            let matches = blocks.filter { clip($0.text, anchorLimit) == comment.anchor }
            if let same = matches.first(where: { $0.id == comment.position }) {
                next.state = .kept
                next.section = same.section
            } else if let moved = matches.min(by: { abs($0.id - comment.position) < abs($1.id - comment.position) }) {
                next.state = .moved
                next.position = moved.id
                next.section = moved.section
            } else {
                next.state = .changed
            }
            return next
        }
    }

    /// A new comment on a block, or nil when the limits do not allow it.
    static func comment(id: String, document: String, block: ReviewBlock, body: String,
                        existing: [ReviewComment]) -> ReviewComment? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, existing.count < maxComments else { return nil }
        return ReviewComment(id: id, document: document, section: block.section, anchor: clip(block.text, anchorLimit),
                             position: block.id, body: clip(text, bodyLimit))
    }

    /// The single request of adjustments: every comment with its document,
    /// section, and excerpt, then the free text.
    static func request(_ draft: ReviewCommentDraft) -> String {
        var parts: [String] = []
        if !draft.comments.isEmpty {
            let lines = draft.comments.enumerated().map { index, comment in
                var place = [comment.document]
                if let section = comment.section { place.append("seção \"\(section)\"") }
                place.append("trecho \"\(comment.excerpt)\"")
                let note = comment.state == .changed ? " (o trecho mudou na revisão atual)" : ""
                return "\(index + 1). \(place.joined(separator: ", "))\(note): \(comment.body)"
            }
            parts.append("Comentários por trecho:\n" + lines.joined(separator: "\n"))
        }
        let extra = draft.extra.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { parts.append(extra) }
        return parts.joined(separator: "\n\n")
    }

    /// "1 comentário entra no pedido de ajustes."
    static func summary(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 comentário entra no pedido de ajustes."
        default: "\(count) comentários entram no pedido de ajustes."
        }
    }

    private static func heading(_ line: String) -> String? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return String(line.dropFirst(level)).trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
    }

    private static func item(_ line: String) -> String? {
        for marker in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") || line.dropFirst(digits.count).hasPrefix(") ") {
            return String(line.dropFirst(digits.count + 2))
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
