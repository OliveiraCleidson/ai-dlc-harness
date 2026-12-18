import Combine
import Foundation

/// Keeps the comment draft of the visible stop in the app's local store.
/// Every change rereads the stored draft and replaces it only if nobody
/// changed it meanwhile, so two windows merge their comments. Sending claims
/// the draft first, so a request with many comments goes out once.
@MainActor
final class ReviewCommentsModel: ObservableObject {
    struct Store: Sendable {
        let load: @Sendable (String) throws -> String?
        /// Replaces the payload only if the stored one is `previous` (nil: absent).
        let replace: @Sendable (_ payload: String, _ key: String, _ previous: String?) throws -> Bool
    }

    struct Conflict: LocalizedError {
        var errorDescription: String? { "Os comentários mudaram em outra janela. Confira antes de enviar." }
    }

    @Published private(set) var draft: ReviewCommentDraft?
    @Published private(set) var error: String?
    private(set) var key: String?
    private var revision: String?
    private var saved: String?
    private let store: Store

    init(store: Store) {
        self.store = store
    }

    /// The draft was written against another revision and waits for a rebase.
    var needsRebase: Bool { draft.map { $0.revision != revision } ?? false }

    /// Opens the draft of a stop at the current revision.
    func show(key: String, revision: String) {
        guard key != self.key || revision != self.revision else { return }
        self.key = key
        self.revision = revision
        reload()
    }

    func reload() {
        guard let key, let revision else { return }
        do {
            saved = try store.load(key)
            draft = decode(saved) ?? ReviewCommentDraft(revision: revision)
            error = nil
        } catch {
            self.error = "Não foi possível ler os comentários salvos."
        }
    }

    @discardableResult
    func add(id: String = UUID().uuidString, document: String, block: ReviewBlock, body: String) -> Bool {
        mutate { draft in
            guard let comment = ReviewComments.comment(id: id, document: document, block: block, body: body,
                                                       existing: draft.comments) else { return false }
            draft.comments.append(comment)
            return true
        }
    }

    func remove(_ id: String) {
        mutate { draft in
            draft.comments.removeAll { $0.id == id }
            return true
        }
    }

    func setExtra(_ text: String) {
        mutate { draft in
            guard draft.extra != text else { return false }
            draft.extra = String(text.prefix(ReviewComments.extraLimit))
            return true
        }
    }

    /// Copies an excerpt of the consultation into the free text, by an explicit action.
    func appendExtra(_ text: String) {
        let excerpt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.isEmpty else { return }
        mutate { draft in
            let current = draft.extra.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.extra = String((current.isEmpty ? excerpt : current + "\n\n" + excerpt).prefix(ReviewComments.extraLimit))
            return true
        }
    }

    /// Finds the comments in the new revision of each document read.
    func rebase(_ documents: [String: [ReviewBlock]]) {
        guard let revision else { return }
        mutate { draft in
            for (document, blocks) in documents {
                draft.comments = ReviewComments.rebase(draft.comments, document: document, blocks: blocks)
            }
            draft.revision = revision
            return true
        }
    }

    /// Takes the draft for sending and leaves an empty one stored. Another
    /// window that changed or sent it meanwhile makes the claim fail.
    func claim() -> ReviewCommentDraft? {
        guard let key, let revision, let draft, !draft.isEmpty else { return nil }
        do {
            let latest = try store.load(key)
            guard latest == saved, let empty = encode(ReviewCommentDraft(revision: revision)),
                  try store.replace(empty, key, latest) else {
                reload()
                error = Conflict().errorDescription
                return nil
            }
            saved = empty
            self.draft = ReviewCommentDraft(revision: revision)
            error = nil
            return draft
        } catch {
            self.error = "Não foi possível reservar os comentários para envio."
            return nil
        }
    }

    /// Puts a claimed draft back after the request could not be sent.
    func restore(_ claimed: ReviewCommentDraft) {
        guard let key, let payload = encode(claimed) else { return }
        if (try? store.replace(payload, key, saved)) == true {
            saved = payload
            draft = claimed
        } else {
            reload()
        }
    }

    /// Applies a change to the latest stored draft, so changes from another
    /// window are kept, and stores it only if nobody wrote in between.
    @discardableResult
    private func mutate(_ change: (inout ReviewCommentDraft) -> Bool) -> Bool {
        guard let key, let revision else { return false }
        for _ in 0..<3 {
            do {
                let latest = try store.load(key)
                var next = decode(latest) ?? draft ?? ReviewCommentDraft(revision: revision)
                guard change(&next) else {
                    if latest != saved { saved = latest; draft = next }
                    return false
                }
                guard let payload = encode(next) else { return false }
                if try store.replace(payload, key, latest) {
                    saved = payload
                    draft = next
                    error = nil
                    return true
                }
            } catch {
                self.error = "Não foi possível salvar os comentários."
                return false
            }
        }
        reload()
        error = Conflict().errorDescription
        return false
    }

    private func decode(_ payload: String?) -> ReviewCommentDraft? {
        payload.flatMap { try? JSONDecoder().decode(ReviewCommentDraft.self, from: Data($0.utf8)) }
    }

    private func encode(_ draft: ReviewCommentDraft) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(draft)).map { String(decoding: $0, as: UTF8.self) }
    }
}
