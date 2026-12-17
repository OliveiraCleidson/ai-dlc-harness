import Foundation

@main
struct ArchitectureCoreRegression {
    static func main() {
        verifyComposerInput()
        verifyRecovery()
        verifyArtifactReferences()
        WorkflowGateRegression.verify()
    }

    private static func verifyComposerInput() {
        let draft = "🧪 ver @ano/arquivo.txt agora"
        let cursor = ("🧪 ver @ano/" as NSString).length
        let token = ComposerToken.find(in: draft, selection: NSRange(location: cursor, length: 0))
        precondition(token?.kind == .file && token?.query == "ano/")
        precondition((draft as NSString).replacingCharacters(in: token!.range, with: ComposerToken.reference("docs/Visão geral.md"))
                     == "🧪 ver @\"docs/Visão geral.md\" agora")
        precondition(ComposerToken.find(in: "a@b", selection: NSRange(location: 3, length: 0)) == nil)
        precondition(ComposerToken.find(in: "/plano", selection: NSRange(location: 6, length: 1)) == nil)
        precondition(ComposerToken.find(in: "antes $work", selection: NSRange(location: 11, length: 0))?.kind == .skill)
        precondition(ComposerDelivery.canAdvance(explicit: false, stopped: false, permission: false, review: false))
        precondition(!ComposerDelivery.canAdvance(explicit: false, stopped: false, permission: false, review: true))
    }

    private static func verifyRecovery() {
        let start = Date(timeIntervalSince1970: 0)
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let third = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let fourth = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        let access = ConversationRecovery.Access(isProject: true, sessionID: "saved", profileRevision: "rev-1",
                                                 showingHistory: true, connectionAllowed: true)
        let oldHistory = ConversationRecovery.Access(isProject: true, sessionID: "saved", profileRevision: nil,
                                                     showingHistory: true, connectionAllowed: true)
        let blocked = ConversationRecovery.Access(isProject: true, sessionID: "saved", profileRevision: "rev-1",
                                                   showingHistory: true, connectionAllowed: false)
        var recovery = ConversationRecovery(delays: [.milliseconds(250), .seconds(1)], stableInterval: 30)
        let actions: [ConversationRecovery.Action] = [
            .ready(at: start),
            .disconnected(attempt: first, at: start + 1, wasOpening: false, access: access),
            .delayElapsed(second),
            .delayElapsed(first),
            .disconnected(attempt: second, at: start + 2, wasOpening: true, access: access),
            .delayElapsed(second),
            .disconnected(attempt: third, at: start + 3, wasOpening: true, access: access),
            .ready(at: start + 4),
            .disconnected(attempt: fourth, at: start + 34, wasOpening: false, access: access),
        ]
        let effects: [ConversationRecovery.Effect?] = [
            nil, .wait(attempt: first, delay: .milliseconds(250)), nil, .resume,
            .wait(attempt: second, delay: .seconds(1)), .resume, nil, nil,
            .wait(attempt: fourth, delay: .milliseconds(250)),
        ]
        var replay = recovery
        precondition(actions.map { recovery.reduce($0) } == effects)
        precondition(actions.map { replay.reduce($0) } == effects && replay == recovery)
        precondition(recovery.reduce(.cancel) == nil && recovery.reduce(.delayElapsed(fourth)) == nil)
        precondition(recovery.reduce(.sessionRejected) == nil && !recovery.canReconnect(access))
        precondition(recovery.reduce(.disconnected(attempt: first, at: start, wasOpening: true, access: access)) == nil)
        precondition(recovery.reduce(.reset) == nil && recovery.canReconnect(access))
        precondition(!recovery.canReconnect(oldHistory) && !recovery.canReconnect(blocked))
        precondition(recovery.reduce(.delayElapsed(fourth)) == nil)
        precondition(recovery.reduce(.disconnected(attempt: second, at: start, wasOpening: false, access: blocked)) == nil)
        print("Recovery policy: deterministic retries, stability reset, stale timers and explicit session recovery.")
    }

    private static func verifyArtifactReferences() {
        let href = URL(string: "aidlc-docs/vis%C3%A3o.md#etapa-2")!
        let reference = ProjectDocumentLink.encode(href, directory: "docs/subpasta").flatMap(ProjectDocumentLink.init)!
        let root = "/workspace/project"
        precondition(reference.candidates(under: root, canonicalAbsolutePath: nil) ==
                     ["docs/subpasta/aidlc-docs/visão.md", "aidlc-docs/visão.md"])
        precondition(reference.destination(canonicalPath: root + "/aidlc-docs/visão.md", under: root) ==
                     .init(path: "aidlc-docs/visão.md", anchor: "etapa-2"))
        precondition(reference.destination(canonicalPath: root + "-other/visão.md", under: root) == nil)
        precondition(reference.destination(canonicalPath: root + "/.git/config", under: root) == nil)

        let file = URL(fileURLWithPath: root + "/docs/alias.md")
        let absolute = ProjectDocumentLink.encode(file, directory: "").flatMap(ProjectDocumentLink.init)!
        precondition(absolute.absolutePath == file.path)
        precondition(absolute.candidates(under: root, canonicalAbsolutePath: root + "/docs/target.md") == ["docs/target.md"])
        precondition(absolute.candidates(under: root, canonicalAbsolutePath: "/workspace/shared.md").isEmpty)
        print("Artifact references: deterministic candidates, anchors and canonical paths confined to the project.")
    }
}
