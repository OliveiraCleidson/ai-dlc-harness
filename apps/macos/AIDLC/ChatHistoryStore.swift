import Foundation
import SQLite3

struct ChatHistoryStore {
    struct Project: Identifiable, Hashable, Sendable {
        let id: UUID
        let path: String
        let displayName: String?

        init(id: UUID, path: String, displayName: String? = nil) {
            self.id = id
            self.path = path
            self.displayName = displayName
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

    func registerProject(path: String, name: String? = nil) throws -> Project {
        try withDatabase { database in
            try check(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), equals: SQLITE_OK)
            defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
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
            let project = try statement(database, "SELECT projects.id, project_names.name FROM projects LEFT JOIN project_names USING (id) WHERE path=?") { query in
                try bind(path, at: 1, to: query)
                try check(sqlite3_step(query), equals: SQLITE_ROW)
                guard let value = sqlite3_column_text(query, 0), let id = UUID(uuidString: String(cString: value)) else {
                    throw StoreError()
                }
                return Project(id: id, path: path, displayName: sqlite3_column_text(query, 1).map { String(cString: $0) })
            }
            try check(sqlite3_exec(database, "COMMIT", nil, nil, nil), equals: SQLITE_OK)
            return project
        }
    }

    func projects() throws -> [Project] {
        try withDatabase { database in
            try statement(database, "SELECT projects.id, path, project_names.name FROM projects LEFT JOIN project_names USING (id) ORDER BY COALESCE(project_names.name, path) COLLATE NOCASE") { query in
                var projects: [Project] = []
                var code = sqlite3_step(query)
                while code == SQLITE_ROW {
                    if let value = sqlite3_column_text(query, 0), let id = UUID(uuidString: String(cString: value)),
                       let path = sqlite3_column_text(query, 1) {
                        projects.append(Project(id: id, path: String(cString: path),
                                                displayName: sqlite3_column_text(query, 2).map { String(cString: $0) }))
                    }
                    code = sqlite3_step(query)
                }
                try check(code, equals: SQLITE_DONE)
                return projects
            }
        }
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

    func save(_ transcript: ChatTranscript, id: UUID, agent: String) throws {
        guard !transcript.messages.isEmpty else { return }
        let json = try JSONEncoder().encode(transcript)
        try withDatabase { database in
            try statement(database, """
                INSERT INTO chats (id, agent, title, modified, transcript) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, modified=excluded.modified,
                transcript=excluded.transcript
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

    func list(agent: String) throws -> [Entry] {
        try withDatabase { database in
            try statement(database, """
                SELECT id, title, modified FROM chats WHERE agent=? ORDER BY modified DESC LIMIT 100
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

    private func withDatabase<Result>(_ action: (OpaquePointer) throws -> Result) throws -> Result {
        let url: URL
        if let databaseURL {
            url = databaseURL
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            url = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "AIDLC", isDirectory: true)
                .appendingPathComponent("chat.sqlite3")
        }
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
            ;CREATE TABLE IF NOT EXISTS project_names (id TEXT PRIMARY KEY, name TEXT NOT NULL)
            ;CREATE TABLE IF NOT EXISTS workflow_drafts (id TEXT PRIMARY KEY, payload TEXT NOT NULL)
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
