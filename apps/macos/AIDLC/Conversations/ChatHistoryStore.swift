import Foundation
import SQLite3

struct ChatHistoryStore: Sendable {
    enum ProjectVisibility: String, Sendable { case active, archived, removed }

    struct Project: Identifiable, Hashable, Sendable {
        let id: UUID
        let path: String
        let displayName: String?
        let visibility: ProjectVisibility

        init(id: UUID, path: String, displayName: String? = nil, visibility: ProjectVisibility = .active) {
            self.id = id
            self.path = path
            self.displayName = displayName
            self.visibility = visibility
        }

        var name: String { displayName ?? URL(fileURLWithPath: path).lastPathComponent }

        static func reserveFolder(in root: URL, named name: String) throws -> URL {
            let files = FileManager.default
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            let root = root.standardizedFileURL.resolvingSymlinksInPath()
            for number in 1...1_000 {
                let folder = root.appendingPathComponent(number == 1 ? name : "\(name) \(number)", isDirectory: true)
                do {
                    try files.createDirectory(at: folder, withIntermediateDirectories: false)
                    return folder
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: root.path])
        }
    }

    struct Entry: Identifiable {
        let id: UUID
        let title: String
        let modified: Date
    }

    struct ProjectEntry: Identifiable {
        let entry: Entry
        let historyKey: String
        var id: UUID { entry.id }
    }

    enum ProjectFocus: Equatable {
        case legacy, main, conversation(UUID)
    }

    private let databaseURL: URL?

    init(databaseURL: URL? = nil) {
        #if DEBUG
        if databaseURL == nil, let testDatabase = ProcessInfo.processInfo.environment["AIDLC_TEST_DATABASE"] {
            self.databaseURL = URL(fileURLWithPath: testDatabase)
            return
        }
        #endif
        self.databaseURL = databaseURL
    }

    func registerProject(path: String, name: String? = nil, newFolder: Bool = false) throws -> Project {
        try withDatabase { database in
            try check(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), equals: SQLITE_OK)
            defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
            if newFolder, let previous = try project(at: path, in: database) {
                try deleteProjectRecord(previous.id, in: database)
            }
            let id = UUID()
            try statement(database, "INSERT INTO projects (id, path) VALUES (?, ?) ON CONFLICT(path) DO NOTHING") { query in
                try bind(id.uuidString, at: 1, to: query)
                try bind(path, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
            if sqlite3_changes(database) == 1, let name {
                try statement(database, "INSERT INTO project_names (id, name) VALUES (?, ?)") { query in
                    try bind(id.uuidString, at: 1, to: query)
                    try bind(name, at: 2, to: query)
                    try check(sqlite3_step(query), equals: SQLITE_DONE)
                }
            }
            guard let project = try project(at: path, in: database) else { throw StoreError() }
            try updateVisibility(.active, id: project.id, in: database)
            try check(sqlite3_exec(database, "COMMIT", nil, nil, nil), equals: SQLITE_OK)
            return project
        }
    }

    private func project(at path: String, in database: OpaquePointer) throws -> Project? {
        try statement(database, "SELECT projects.id, name FROM projects LEFT JOIN project_names USING (id) WHERE path=?") { query in
            try bind(path, at: 1, to: query)
            let step = sqlite3_step(query)
            if step == SQLITE_DONE { return nil }
            try check(step, equals: SQLITE_ROW)
            guard let value = sqlite3_column_text(query, 0), let id = UUID(uuidString: String(cString: value)) else {
                throw StoreError()
            }
            return Project(id: id, path: path, displayName: sqlite3_column_text(query, 1).map { String(cString: $0) })
        }
    }

    func projects() throws -> [Project] {
        try withDatabase { database in
            try statement(database, """
                SELECT projects.id, path, name, visibility
                FROM projects LEFT JOIN project_names USING (id) LEFT JOIN project_visibility USING (id)
                WHERE visibility IS NULL OR visibility != 'removed'
                ORDER BY COALESCE(name, path) COLLATE NOCASE
                """) { query in
                var projects: [Project] = []
                var code = sqlite3_step(query)
                while code == SQLITE_ROW {
                    if let value = sqlite3_column_text(query, 0), let id = UUID(uuidString: String(cString: value)),
                       let path = sqlite3_column_text(query, 1) {
                        let visibility = sqlite3_column_text(query, 3).flatMap { ProjectVisibility(rawValue: String(cString: $0)) }
                        projects.append(Project(id: id, path: String(cString: path),
                                                displayName: sqlite3_column_text(query, 2).map { String(cString: $0) },
                                                visibility: visibility ?? .active))
                    }
                    code = sqlite3_step(query)
                }
                try check(code, equals: SQLITE_DONE)
                return projects
            }
        }
    }

    func renameProject(_ id: UUID, to proposedName: String) throws {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ProjectLibraryError(message: "Informe um nome válido para o projeto.")
        }
        try withDatabase { database in
            try statement(database, """
                INSERT INTO project_names (id, name) SELECT id, ? FROM projects WHERE id=?
                ON CONFLICT(id) DO UPDATE SET name=excluded.name
                """) { query in
                try bind(name, at: 1, to: query)
                try bind(id.uuidString, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                guard sqlite3_changes(database) == 1 else { throw StoreError() }
            }
        }
    }

    func setProjectVisibility(_ visibility: ProjectVisibility, id: UUID) throws {
        try withDatabase { try updateVisibility(visibility, id: id, in: $0) }
    }

    private func updateVisibility(_ visibility: ProjectVisibility, id: UUID, in database: OpaquePointer) throws {
        try statement(database, """
            INSERT INTO project_visibility (id, visibility) SELECT id, ? FROM projects WHERE id=?
            ON CONFLICT(id) DO UPDATE SET visibility=excluded.visibility
            """) { query in
            try bind(visibility.rawValue, at: 1, to: query)
            try bind(id.uuidString, at: 2, to: query)
            try check(sqlite3_step(query), equals: SQLITE_DONE)
            guard sqlite3_changes(database) == 1 else { throw StoreError() }
        }
    }

    func trashProject(_ project: Project) throws {
        try withDatabase { database in
            try check(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), equals: SQLITE_OK)
            defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
            guard try self.project(at: project.path, in: database)?.id == project.id else { throw StoreError() }
            let nestedProject = try statement(database, """
                SELECT 1 FROM projects LEFT JOIN project_visibility USING (id)
                WHERE substr(path, 1, length(?)) = ? COLLATE NOCASE
                  AND (visibility IS NULL OR visibility != 'removed') LIMIT 1
                """) { query in
                let prefix = project.path + "/"
                try bind(prefix, at: 1, to: query)
                try bind(prefix, at: 2, to: query)
                let result = sqlite3_step(query)
                if result == SQLITE_ROW { return true }
                try check(result, equals: SQLITE_DONE)
                return false
            }
            guard !nestedProject else {
                throw ProjectLibraryError(message: "A pasta contém outro projeto da lista. Remova o projeto interno da lista primeiro.")
            }
            let folder = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
            let files = FileManager.default
            let home = files.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
            let storePath = try storageURL().resolvingSymlinksInPath().path
            let attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey])
            let homeFolders = ["Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public"]
            guard folder.path != "/", folder.resolvingSymlinksInPath().path == project.path,
                  attributes.isDirectory == true, attributes.isVolume != true,
                  folder.path != home, !home.hasPrefix(folder.path + "/"), !storePath.hasPrefix(folder.path + "/"),
                  !homeFolders.contains(where: { folder.path.caseInsensitiveCompare(home + "/" + $0) == .orderedSame }) else {
                throw ProjectLibraryError(message: "Esta pasta não pode ser movida para a Lixeira pelo app.")
            }

            try deleteProjectRecord(project.id, in: database)
            var trashed: NSURL?
            try files.trashItem(at: folder, resultingItemURL: &trashed)
            do {
                try check(sqlite3_exec(database, "COMMIT", nil, nil, nil), equals: SQLITE_OK)
            } catch {
                if let trashed {
                    do { try files.moveItem(at: trashed as URL, to: folder) }
                    catch { throw ProjectLibraryError(message: "A pasta está na Lixeira e a lista não pôde ser atualizada.") }
                }
                throw error
            }
        }
    }

    private func deleteProjectRecord(_ id: UUID, in database: OpaquePointer) throws {
        for table in ["project_chat_focus", "project_names", "project_visibility", "projects"] {
            try statement(database, "DELETE FROM \(table) WHERE id=?") { query in
                try bind(id.uuidString, at: 1, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    private struct ProjectLibraryError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func workflowDraft(_ key: String) throws -> String? {
        try withDatabase { database in
            try statement(database, "SELECT payload FROM workflow_drafts WHERE id=?") { query in
                try bind(key, at: 1, to: query)
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { return nil }
                try check(result, equals: SQLITE_ROW)
                return sqlite3_column_text(query, 0).map { String(cString: $0) }
            }
        }
    }

    func replaceWorkflowDraft(_ payload: String, key: String, replacing previous: String?) throws -> Bool {
        guard let previous else { return try claimWorkflowDecision(payload, key: key) }
        return try withDatabase { database in
            try statement(database, "UPDATE workflow_drafts SET payload=? WHERE id=? AND payload=?") { query in
                try bind(payload, at: 1, to: query)
                try bind(key, at: 2, to: query)
                try bind(previous, at: 3, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) == 1
            }
        }
    }

    func claimWorkflowDecision(_ identity: String, key: String) throws -> Bool {
        try withDatabase { database in
            try statement(database, "INSERT OR IGNORE INTO workflow_drafts (id, payload) VALUES (?, ?)") { query in
                try bind(key, at: 1, to: query)
                try bind(identity, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) == 1
            }
        }
    }

    func save(_ transcript: ChatTranscript, id: UUID, agent: String, ifMissing: Bool = false,
              allowEmpty: Bool = false, countsAsActivity: Bool = true) throws {
        guard ifMissing || allowEmpty || !transcript.messages.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(transcript)
        try withDatabase { database in
            let modified = countsAsActivity ? "excluded.modified" : "chats.modified"
            let conflict = ifMissing ? "DO NOTHING" : """
                DO UPDATE SET title=excluded.title, modified=\(modified), transcript=excluded.transcript
                WHERE chats.agent=excluded.agent AND chats.transcript != excluded.transcript
                """
            try statement(database, """
                INSERT INTO chats (id, agent, title, modified, transcript) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) \(conflict)
                """) { query in
                try bind(id.uuidString, at: 1, to: query)
                try bind(agent, at: 2, to: query)
                try bind(transcript.title, at: 3, to: query)
                try check(sqlite3_bind_double(query, 4, Date.now.timeIntervalSince1970), equals: SQLITE_OK)
                let code = json.withUnsafeBytes {
                    sqlite3_bind_blob(query, 5, $0.baseAddress, Int32($0.count), transient)
                }
                try check(code, equals: SQLITE_OK)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    func promoteProjectConversation(_ project: UUID, profile: String, to key: String) throws {
        try withDatabase { database in
            try statement(database, """
                UPDATE chats SET agent=?
                WHERE id=(
                    SELECT id FROM chats WHERE (agent GLOB ? OR agent GLOB ?)
                    ORDER BY (id=(SELECT chat FROM project_chat_focus WHERE id=?)) DESC, modified DESC LIMIT 1
                )
                AND NOT EXISTS (SELECT 1 FROM chats WHERE agent=?)
                """) { query in
                try bind(key, at: 1, to: query)
                try bind("project:\(project.uuidString):*:\(profile)", at: 2, to: query)
                try bind("project:\(project.uuidString):*:\(profile):construction", at: 3, to: query)
                try bind(project.uuidString, at: 4, to: query)
                try bind(key, at: 5, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    func projectConversations(_ project: UUID, id: UUID? = nil) throws -> [ProjectEntry] {
        try withDatabase { database in
            try statement(database, """
                SELECT chats.id, COALESCE(chat_titles.title, chats.title), chats.modified, chats.agent
                FROM chats LEFT JOIN chat_titles ON chat_titles.id = chats.id
                WHERE (chats.agent GLOB ? OR chats.agent GLOB ?) AND (? = '' OR chats.id = ?)
                ORDER BY chats.modified DESC LIMIT 100
                """) { query in
                try bind("project:\(project.uuidString):*", at: 1, to: query)
                try bind("assistant:\(project.uuidString):*", at: 2, to: query)
                try bind(id?.uuidString ?? "", at: 3, to: query)
                try bind(id?.uuidString ?? "", at: 4, to: query)
                var entries: [ProjectEntry] = []
                var code = sqlite3_step(query)
                while code == SQLITE_ROW {
                    if let id = sqlite3_column_text(query, 0).flatMap({ UUID(uuidString: String(cString: $0)) }),
                       let title = sqlite3_column_text(query, 1), let key = sqlite3_column_text(query, 3) {
                        let modified = Date(timeIntervalSince1970: sqlite3_column_double(query, 2))
                        entries.append(ProjectEntry(entry: Entry(id: id, title: String(cString: title), modified: modified),
                                                    historyKey: String(cString: key)))
                    }
                    code = sqlite3_step(query)
                }
                try check(code, equals: SQLITE_DONE)
                return entries
            }
        }
    }

    func projectFocus(_ project: UUID) throws -> ProjectFocus {
        try withDatabase { database in
            try statement(database, "SELECT chat FROM project_chat_focus WHERE id=?") { query in
                try bind(project.uuidString, at: 1, to: query)
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { return .legacy }
                try check(result, equals: SQLITE_ROW)
                return sqlite3_column_text(query, 0)
                    .flatMap { UUID(uuidString: String(cString: $0)) }.map(ProjectFocus.conversation) ?? .main
            }
        }
    }

    func setProjectFocus(_ project: UUID, conversation: UUID?) throws {
        try withDatabase { database in
            try statement(database, """
                INSERT INTO project_chat_focus (id, chat)
                SELECT id, ? FROM projects WHERE id=?
                ON CONFLICT(id) DO UPDATE SET chat=excluded.chat
                """) { query in
                try bind(conversation?.uuidString ?? "", at: 1, to: query)
                try bind(project.uuidString, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    func conversationDraft(_ id: UUID) throws -> String? {
        try withDatabase { database in
            try statement(database, "SELECT draft FROM conversation_drafts WHERE id=?") { query in
                try bind(id.uuidString, at: 1, to: query)
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { return nil }
                try check(result, equals: SQLITE_ROW)
                guard let bytes = sqlite3_column_blob(query, 0) else { return "" }
                return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(query, 0))),
                              as: UTF8.self)
            }
        }
    }

    func setConversationDraft(_ draft: String, id: UUID) throws {
        try withDatabase { database in
            let sql = draft.isEmpty ? "DELETE FROM conversation_drafts WHERE id=?" : """
                INSERT INTO conversation_drafts (id, draft) VALUES (?, ?)
                ON CONFLICT(id) DO UPDATE SET draft=excluded.draft
                """
            try statement(database, sql) { query in
                try bind(id.uuidString, at: 1, to: query)
                if !draft.isEmpty {
                    let data = Data(draft.utf8)
                    let code = data.withUnsafeBytes {
                        sqlite3_bind_blob(query, 2, $0.baseAddress, Int32($0.count), transient)
                    }
                    try check(code, equals: SQLITE_OK)
                }
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    func composerDetails(_ id: UUID) throws -> ComposerDraftDetails {
        try withDatabase { database in
            try statement(database, "SELECT payload FROM composer_details WHERE id=?") { query in
                try bind(id.uuidString, at: 1, to: query)
                guard sqlite3_step(query) == SQLITE_ROW, let text = sqlite3_column_text(query, 0) else { return .init() }
                return try JSONDecoder().decode(ComposerDraftDetails.self, from: Data(String(cString: text).utf8))
            }
        }
    }

    func saveComposerDetails(_ value: ComposerDraftDetails, id: UUID) throws {
        let payload = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try withDatabase { database in
            try statement(database, "INSERT INTO composer_details VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload") { query in
                try bind(id.uuidString, at: 1, to: query)
                try bind(payload, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
            }
        }
    }

    func composerQueue(_ id: UUID) throws -> [ComposerQueueItem] {
        try withDatabase { database in
            try statement(database, "SELECT payload, state FROM composer_outbox WHERE conversation=? ORDER BY rowid") { query in
                try bind(id.uuidString, at: 1, to: query)
                var items: [ComposerQueueItem] = []
                var step = sqlite3_step(query)
                while step == SQLITE_ROW {
                    guard let payload = sqlite3_column_text(query, 0), let state = sqlite3_column_text(query, 1),
                          let value = ComposerQueueItem.State(rawValue: String(cString: state)) else { throw StoreError() }
                    var item = try JSONDecoder().decode(ComposerQueueItem.self, from: Data(String(cString: payload).utf8))
                    item.state = value
                    items.append(item)
                    step = sqlite3_step(query)
                }
                try check(step, equals: SQLITE_DONE)
                return items
            }
        }
    }

    func enqueueComposerItem(_ item: ComposerQueueItem, conversation: UUID) throws -> Bool {
        let payload = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        return try withDatabase { database in
            try check(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), equals: SQLITE_OK)
            defer { _ = sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
            let inserted = try statement(database, """
                INSERT INTO composer_outbox SELECT ?, ?, ?, ?
                WHERE (SELECT count(*) FROM composer_outbox WHERE conversation=?) < 5
                """) { query in
                try bind(item.id.uuidString, at: 1, to: query)
                try bind(conversation.uuidString, at: 2, to: query)
                try bind(payload, at: 3, to: query)
                try bind(item.state.rawValue, at: 4, to: query)
                try bind(conversation.uuidString, at: 5, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) == 1
            }
            guard inserted else { return false }
            for table in ["conversation_drafts", "composer_details"] {
                try statement(database, "DELETE FROM \(table) WHERE id=?") { query in
                    try bind(conversation.uuidString, at: 1, to: query)
                    try check(sqlite3_step(query), equals: SQLITE_DONE)
                }
            }
            try check(sqlite3_exec(database, "COMMIT", nil, nil, nil), equals: SQLITE_OK)
            return true
        }
    }

    func changeComposerItem(_ item: ComposerQueueItem, conversation: UUID,
                            replacing previous: ComposerQueueItem.State, removal: Bool = false) throws -> Bool {
        let payload = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        return try withDatabase { database in
            let sql = removal ? "DELETE FROM composer_outbox WHERE id=? AND conversation=? AND state=?" : """
                UPDATE composer_outbox SET payload=?4, state=?5 WHERE id=?1 AND conversation=?2 AND state=?3
                AND (?5 != 'submitting' OR NOT EXISTS (SELECT 1 FROM composer_outbox WHERE conversation=?2 AND state='submitting'))
                """
            return try statement(database, sql) { query in
                try bind(item.id.uuidString, at: 1, to: query)
                try bind(conversation.uuidString, at: 2, to: query)
                try bind(previous.rawValue, at: 3, to: query)
                if !removal {
                    try bind(payload, at: 4, to: query)
                    try bind(item.state.rawValue, at: 5, to: query)
                }
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) == 1
            }
        }
    }

    func list(agent: String) throws -> [Entry] {
        try withDatabase { database in
            try statement(database, """
                SELECT chats.id, COALESCE(chat_titles.title, chats.title), chats.modified
                FROM chats LEFT JOIN chat_titles ON chat_titles.id = chats.id
                WHERE chats.agent=? ORDER BY chats.modified DESC LIMIT 100
                """) { query in
                try bind(agent, at: 1, to: query)
                var entries: [Entry] = []
                var code = sqlite3_step(query)
                while code == SQLITE_ROW {
                    if let id = sqlite3_column_text(query, 0).flatMap({ UUID(uuidString: String(cString: $0)) }),
                       let title = sqlite3_column_text(query, 1) {
                        entries.append(Entry(id: id, title: String(cString: title),
                                             modified: Date(timeIntervalSince1970: sqlite3_column_double(query, 2))))
                    }
                    code = sqlite3_step(query)
                }
                try check(code, equals: SQLITE_DONE)
                return entries
            }
        }
    }

    func savedTitle(for id: UUID) throws -> String? {
        try withDatabase { database in
            try statement(database, "SELECT title FROM chat_titles WHERE id=?") { query in
                try bind(id.uuidString, at: 1, to: query)
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { return nil }
                try check(result, equals: SQLITE_ROW)
                return sqlite3_column_text(query, 0).map { String(cString: $0) }
            }
        }
    }

    func setTitle(_ title: String, for id: UUID, manual: Bool) throws -> Bool {
        try withDatabase { database in
            let conflict = manual ? "DO UPDATE SET title=excluded.title, origin=excluded.origin" : "DO NOTHING"
            return try statement(database, """
                INSERT INTO chat_titles (id, title, origin)
                SELECT id, ?, ? FROM chats WHERE id=?
                ON CONFLICT(id) \(conflict)
                """) { query in
                try bind(title, at: 1, to: query)
                try bind(manual ? "manual" : "generated", at: 2, to: query)
                try bind(id.uuidString, at: 3, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) > 0
            }
        }
    }

    func reserveQuestion(_ question: String, conversation: UUID, agent: String, message: UUID) throws -> Bool {
        try withDatabase { database in
            try statement(database, """
                INSERT OR IGNORE INTO native_question_receipts (id, message, conversation, state)
                SELECT ?, ?, id, 'reserved' FROM chats WHERE id=? AND agent=?
                """) { query in
                try bind(question, at: 1, to: query)
                try bind(message.uuidString, at: 2, to: query)
                try bind(conversation.uuidString, at: 3, to: query)
                try bind(agent, at: 4, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                return sqlite3_changes(database) == 1
            }
        }
    }

    func completeQuestion(_ question: String, conversation: UUID, state: ChatQuestionReceipt.State) throws {
        try withDatabase { database in
            try statement(database, """
                UPDATE native_question_receipts SET state=? WHERE id=? AND conversation=? AND state IN ('reserved', ?)
                """) { query in
                try bind(state.rawValue, at: 1, to: query)
                try bind(question, at: 2, to: query)
                try bind(conversation.uuidString, at: 3, to: query)
                try bind(state.rawValue, at: 4, to: query)
                try check(sqlite3_step(query), equals: SQLITE_DONE)
                guard sqlite3_changes(database) == 1 else { throw StoreError() }
            }
        }
    }

    func questionReceipts(conversation: UUID, agent: String) throws -> [ChatQuestionReceipt] {
        try withDatabase { database in
            try statement(database, """
                SELECT native_question_receipts.id, state, message FROM native_question_receipts
                JOIN chats ON chats.id=conversation WHERE conversation=? AND chats.agent=?
                ORDER BY native_question_receipts.rowid DESC LIMIT 20
                """) { query in
                try bind(conversation.uuidString, at: 1, to: query)
                try bind(agent, at: 2, to: query)
                var receipts: [ChatQuestionReceipt] = []
                var code = sqlite3_step(query)
                while code == SQLITE_ROW {
                    if let id = sqlite3_column_text(query, 0), let raw = sqlite3_column_text(query, 1),
                       let state = ChatQuestionReceipt.State(rawValue: String(cString: raw)),
                       let message = sqlite3_column_text(query, 2), let messageID = UUID(uuidString: String(cString: message)) {
                        receipts.append(.init(id: String(cString: id), state: state == .reserved ? .uncertain : state,
                                              messageID: messageID, persistence: .saved))
                    }
                    code = sqlite3_step(query)
                }
                try check(code, equals: SQLITE_DONE)
                return receipts.reversed()
            }
        }
    }

    func load(_ id: UUID, agent: String) throws -> ChatTranscript {
        try withDatabase { database in
            try statement(database, "SELECT transcript FROM chats WHERE id=? AND agent=?") { query in
                try bind(id.uuidString, at: 1, to: query)
                try bind(agent, at: 2, to: query)
                try check(sqlite3_step(query), equals: SQLITE_ROW)
                guard let bytes = sqlite3_column_blob(query, 0) else { throw StoreError() }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
                return try JSONDecoder().decode(ChatTranscript.self, from: data)
            }
        }
    }

    private var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    private func storageURL() throws -> URL {
        if let databaseURL { return databaseURL }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "AIDLC", isDirectory: true)
            .appendingPathComponent("chat.sqlite3")
    }

    private func withDatabase<Result>(_ action: (OpaquePointer) throws -> Result) throws -> Result {
        let url = try storageURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(handle) }
        try check(code, equals: SQLITE_OK)
        guard let handle else { throw StoreError() }
        sqlite3_busy_timeout(handle, 500)
        try check(sqlite3_exec(handle, """
            CREATE TABLE IF NOT EXISTS chats (
                id TEXT PRIMARY KEY, agent TEXT NOT NULL, title TEXT NOT NULL,
                modified REAL NOT NULL, transcript BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE)
            ;CREATE TABLE IF NOT EXISTS chat_titles (id TEXT PRIMARY KEY, title TEXT NOT NULL, origin TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS project_names (id TEXT PRIMARY KEY, name TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS project_visibility (id TEXT PRIMARY KEY, visibility TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS workflow_drafts (id TEXT PRIMARY KEY, payload TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS project_chat_focus (id TEXT PRIMARY KEY, chat TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS conversation_drafts (id TEXT PRIMARY KEY, draft BLOB NOT NULL)
            ;CREATE TABLE IF NOT EXISTS composer_details (id TEXT PRIMARY KEY, payload TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS composer_outbox (id TEXT PRIMARY KEY, conversation TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL)
            ;CREATE INDEX IF NOT EXISTS composer_outbox_conversation ON composer_outbox(conversation)
            ;CREATE TABLE IF NOT EXISTS native_question_receipts (
                id TEXT NOT NULL, message TEXT NOT NULL, conversation TEXT NOT NULL, state TEXT NOT NULL, PRIMARY KEY (id, conversation)
            )
            """, nil, nil, nil), equals: SQLITE_OK)
        return try action(handle)
    }

    private func statement<Result>(_ database: OpaquePointer, _ sql: String,
                                   _ action: (OpaquePointer) throws -> Result) throws -> Result {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        try check(sqlite3_prepare_v2(database, sql, -1, &query, nil), equals: SQLITE_OK)
        guard let query else { throw StoreError() }
        return try action(query)
    }

    private func bind(_ value: String, at index: Int32, to query: OpaquePointer) throws {
        try check(sqlite3_bind_text(query, index, value, -1, transient), equals: SQLITE_OK)
    }

    private func check(_ code: Int32, equals expected: Int32) throws {
        guard code == expected else { throw StoreError() }
    }

    private struct StoreError: LocalizedError {
        var errorDescription: String? { "Não foi possível acessar o histórico local." }
    }
}
