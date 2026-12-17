import Combine
import Foundation

struct WorkspaceDocument: Equatable {
    static let workflowStatePath = "aidlc-docs/aidlc-state.md"
    static let prototypePath = "aidlc-docs/inception/application-design/prototype/index.html"
    enum Mode: Equatable { case preview, source }
    let path: String
    var mode: Mode = .preview
    var fixed = false
    var isTemporary = true
    var anchor: String?

    static func isReport(_ path: String) -> Bool {
        ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }

    static func isDiagram(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "excalidraw" }
}

@MainActor
final class WorkspaceTabs: ObservableObject {
    enum Scope: Hashable {
        case global
        case project(UUID)

        init(project: ChatHistoryStore.Project?) {
            self = project.map { .project($0.id) } ?? .global
        }
    }

    enum ID: Hashable {
        case main
        case assistant(UUID)
        case file(String)
        case website(UUID)
        case report(String)
    }

    enum Content {
        case main
        case assistant(SetupAgent, ConversationViewModel)
        case file(WorkspaceDocument)
        case website(WorkspaceBrowserModel)
        case report(String)
    }

    struct Tab: Identifiable {
        let id: ID
        var content: Content

        var documentPath: String? {
            switch content {
            case .file(let document): document.path
            case .report(let path): path
            default: nil
            }
        }
    }

    private struct Stack {
        var tabs: [Tab] = []
        var active = ID.main
        var lastChat = ID.main
    }

    @Published private var stacks: [Scope: Stack] = [:]
    private var assistantSubscriptions: [ID: [AnyCancellable]] = [:]
    private let history: ChatHistoryStore
    var onChatFocus: ((UUID) -> Void)?

    init(history: ChatHistoryStore) { self.history = history }

    func tabs(in scope: Scope) -> [Tab] {
        [Tab(id: .main, content: .main)] + (stacks[scope]?.tabs ?? [])
    }

    func active(in scope: Scope) -> Tab {
        let stack = stacks[scope]
        return stack?.tabs.first(where: { $0.id == stack?.active }) ?? Tab(id: .main, content: .main)
    }

    func lastChat(in scope: Scope) -> Tab {
        let stack = stacks[scope]
        return stack?.tabs.first(where: { $0.id == stack?.lastChat }) ?? Tab(id: .main, content: .main)
    }

    func select(_ id: ID, in scope: Scope) {
        guard (stacks[scope]?.active ?? .main) != id,
              id == .main || stacks[scope]?.tabs.contains(where: { $0.id == id }) == true else { return }
        stacks[scope, default: Stack()].active = id
        rememberChat(in: scope)
    }

    func moveSelection(by offset: Int, in scope: Scope) {
        let available = tabs(in: scope)
        guard available.count > 1,
              let selected = available.firstIndex(where: { $0.id == active(in: scope).id }) else { return }
        let next = (selected + offset + available.count) % available.count
        select(available[next].id, in: scope)
    }

    func assistants(in scope: Scope) -> [(SetupAgent, ConversationViewModel)] {
        (stacks[scope]?.tabs ?? []).compactMap {
            if case .assistant(let agent, let session) = $0.content { return (agent, session) }
            return nil
        }
    }

    func focusAssistant(_ conversationID: UUID, in scope: Scope) -> Bool {
        guard let existing = stacks[scope]?.tabs.first(where: {
            if case .assistant(_, let conversation) = $0.content { return conversation.conversationID == conversationID }
            return false
        }) else { return false }
        select(existing.id, in: scope)
        return true
    }

    @discardableResult
    func openChat(agent: SetupAgent, project: ChatHistoryStore.Project?, target: ConversationTarget? = nil,
                  saved: ChatHistoryStore.ProjectEntry? = nil, afterTurn: (() -> Void)? = nil) -> Bool {
        let scope = Scope(project: project)
        if let saved, focusAssistant(saved.id, in: scope) { return true }
        let session = ConversationViewModel(history: history,
                                            historyKeyOverride: saved?.historyKey == target?.historyKey ? nil : saved?.historyKey)
        if let target {
            session.activate(target, restoreLatest: false, startConnection: false)
            if let saved, !session.restore(saved.id) { return false }
        }
        let id = ID.assistant(UUID())
        assistantSubscriptions[id] = [
            session.$transcript.map(\.title).combineLatest(session.$titleOverride)
                .map { $1 ?? $0 }.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        ]
        if let afterTurn {
            assistantSubscriptions[id]?.append(session.$completedTurn.compactMap { $0 }.sink { _ in afterTurn() })
        }
        append(Tab(id: id, content: .assistant(agent, session)), in: scope)
        if project == nil { session.activate(.free(agent)) }
        return true
    }

    func openBrowser(in scope: Scope) {
        append(Tab(id: .website(UUID()), content: .website(WorkspaceBrowserModel())), in: scope)
    }

    func openReport(_ path: String, in scope: Scope) {
        guard WorkspaceDocument.isReport(path) else { return }
        let id = ID.report(path)
        if stacks[scope]?.tabs.contains(where: { $0.id == id }) == true {
            select(id, in: scope)
        } else {
            append(Tab(id: id, content: .report(path)), in: scope)
        }
    }

    func openFile(_ path: String, in scope: Scope, fixed: Bool = false) {
        openFile(path, in: scope, fixed: fixed, fromLink: false, anchor: nil)
    }

    func openLinkedFile(_ destination: ProjectDocumentLink.Destination, in scope: Scope) {
        openFile(destination.path, in: scope, fixed: false, fromLink: true, anchor: destination.anchor)
    }

    private func openFile(_ path: String, in scope: Scope, fixed: Bool, fromLink: Bool, anchor: String?) {
        let id = ID.file(path)
        var stack = stacks[scope] ?? Stack()
        if fromLink, stack.active != id, let origin = stack.tabs.firstIndex(where: { $0.id == stack.active }),
           case .file(var document) = stack.tabs[origin].content {
            document.isTemporary = false
            stack.tabs[origin].content = .file(document)
        }
        if let index = stack.tabs.firstIndex(where: { $0.id == id }) {
            if case .file(var document) = stack.tabs[index].content {
                let previous = document
                if fixed { document.fixed = true }
                if fromLink {
                    document.isTemporary = false
                    document.anchor = anchor
                    if anchor != nil { document.mode = .preview }
                }
                if document == previous && stack.active == id { return }
                stack.tabs[index].content = .file(document)
            }
        } else {
            if !fixed && !fromLink {
                stack.tabs.removeAll {
                    if case .file(let document) = $0.content { return !document.fixed && document.isTemporary }
                    return false
                }
            }
            stack.tabs.append(Tab(id: id, content: .file(WorkspaceDocument(path: path, fixed: fixed,
                                                                          isTemporary: !fromLink, anchor: anchor))))
        }
        stack.active = id
        stacks[scope] = stack
    }

    func setFileMode(_ mode: WorkspaceDocument.Mode, path: String, in scope: Scope) {
        updateFile(path, in: scope) { $0.mode = mode }
    }

    func pinFile(_ path: String, in scope: Scope) {
        updateFile(path, in: scope) { $0.fixed = true }
    }

    private func updateFile(_ path: String, in scope: Scope, change: (inout WorkspaceDocument) -> Void) {
        guard var stack = stacks[scope], let index = stack.tabs.firstIndex(where: { $0.id == .file(path) }),
              case .file(let original) = stack.tabs[index].content else { return }
        var document = original
        change(&document)
        guard document != original else { return }
        stack.tabs[index].content = .file(document)
        stacks[scope] = stack
    }

    func close(_ id: ID, in scope: Scope) {
        guard var stack = stacks[scope], let index = stack.tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = stack.tabs.remove(at: index)
        assistantSubscriptions[id] = nil
        if case .assistant(_, let session) = tab.content { session.close() }
        if case .website(let browser) = tab.content { browser.stop() }
        let closedActive = stack.active == id
        if closedActive { stack.active = index > 0 ? stack.tabs[index - 1].id : .main }
        let closedLastChat = stack.lastChat == id
        if closedLastChat { stack.lastChat = .main }
        stacks[scope] = stack
        if closedActive || closedLastChat { rememberChat(in: scope, fallback: closedLastChat) }
    }

    func closeAll() {
        assistantSubscriptions.removeAll()
        for stack in stacks.values {
            for tab in stack.tabs {
                if case .assistant(_, let session) = tab.content { session.close() }
                if case .website(let browser) = tab.content { browser.stop() }
            }
        }
        stacks.removeAll()
    }

    private func append(_ tab: Tab, in scope: Scope) {
        var stack = stacks[scope] ?? Stack()
        stack.tabs.append(tab)
        stack.active = tab.id
        stacks[scope] = stack
        rememberChat(in: scope)
    }

    private func rememberChat(in scope: Scope, fallback: Bool = false) {
        guard case .project(let projectID) = scope else { return }
        switch active(in: scope).id {
        case .main, .assistant:
            stacks[scope, default: Stack()].lastChat = active(in: scope).id
        default:
            guard fallback else { return }
        }
        onChatFocus?(projectID)
    }
}
