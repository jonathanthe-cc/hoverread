import Foundation
import SQLite3

public enum NoteStoreError: LocalizedError {
    case sqlite(String)
    public var errorDescription: String? {
        switch self { case .sqlite(let m): return "Notes database: \(m)" }
    }
}

/// Notes in a SQLite file, with full-text search (FTS5). Uses the SQLite that ships with macOS,
/// so there is no package to fetch. Not thread-safe: use it from one actor (the app uses the main one).
public final class NoteStore {
    private var db: OpaquePointer?
    /// The database file; nil for an in-memory store.
    public let url: URL?

    /// Opens (or creates) the database at `url`.
    public convenience init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(path: url.path, url: url)
    }

    /// A throwaway store that lives in memory (for checks).
    public static func inMemory() throws -> NoteStore { try NoteStore(path: ":memory:", url: nil) }

    private init(path: String, url: URL?) throws {
        self.url = url
        guard sqlite3_open_v2(path, &db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open"
            sqlite3_close(db)
            throw NoteStoreError.sqlite(message)
        }
        try exec("""
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS notes (
            id TEXT PRIMARY KEY,
            raw TEXT NOT NULL,
            filtered TEXT NOT NULL,
            app_name TEXT NOT NULL,
            bundle_id TEXT,
            window_title TEXT,
            page_title TEXT,
            url TEXT,
            created REAL NOT NULL,
            updated REAL NOT NULL,
            tags TEXT NOT NULL DEFAULT '',
            pinned INTEGER NOT NULL DEFAULT 0,
            exchanges TEXT NOT NULL DEFAULT '[]'
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
            note_id UNINDEXED, raw, source, tags, exchanges, tokenize = 'unicode61 remove_diacritics 2'
        );
        """)
    }

    deinit { sqlite3_close(db) }

    // MARK: - Reading

    /// All notes: pinned first, then newest first.
    public func all() throws -> [Note] {
        try query("SELECT \(Self.columns) FROM notes ORDER BY pinned DESC, created DESC", [])
    }

    public func note(id: UUID) throws -> Note? {
        try query("SELECT \(Self.columns) FROM notes WHERE id = ?", [id.uuidString]).first
    }

    /// Notes matching every word of `text` (prefixes count: "flex" finds "flexbox"), best match first.
    /// Searches the passage, its source, tags and Gemini answers; accents are ignored.
    public func search(_ text: String) throws -> [Note] {
        guard let match = Self.ftsQuery(text) else { return try all() }
        return try query("""
            SELECT \(Self.columns.split(separator: ",").map { "n." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
            FROM notes_fts f JOIN notes n ON n.id = f.note_id
            WHERE notes_fts MATCH ? ORDER BY n.pinned DESC, bm25(notes_fts), n.created DESC
            """, [match])
    }

    public var count: Int {
        (try? scalarInt("SELECT COUNT(*) FROM notes")) ?? 0
    }

    // MARK: - Writing

    /// Adds the note, or replaces the one with the same id.
    public func save(_ n: Note) throws {
        try transaction {
            try run("""
                INSERT OR REPLACE INTO notes (id, raw, filtered, app_name, bundle_id, window_title, page_title, url,
                                              created, updated, tags, pinned, exchanges)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [n.id.uuidString, n.raw, n.filtered, n.appName, n.bundleID, n.windowTitle, n.pageTitle, n.url,
                      n.created.timeIntervalSince1970, n.updated.timeIntervalSince1970, n.tags.joined(separator: ","),
                      n.pinned ? 1 : 0, Self.encode(n.exchanges)])
            try run("DELETE FROM notes_fts WHERE note_id = ?", [n.id.uuidString])
            try run("INSERT INTO notes_fts (note_id, raw, source, tags, exchanges) VALUES (?, ?, ?, ?, ?)",
                    [n.id.uuidString, n.raw, [n.appName, n.windowTitle, n.pageTitle, n.url].compactMap { $0 }.joined(separator: " "),
                     n.tags.joined(separator: " "), n.exchanges.map { $0.question + "\n" + $0.answer }.joined(separator: "\n")])
        }
    }

    public func delete(id: UUID) throws {
        try transaction {
            try run("DELETE FROM notes WHERE id = ?", [id.uuidString])
            try run("DELETE FROM notes_fts WHERE note_id = ?", [id.uuidString])
        }
    }

    // MARK: - FTS query

    /// Turns what you typed into an FTS5 query: each word quoted (so `-`, `:` or `"` can't break the
    /// syntax) and matched as a prefix. Nil when nothing searchable is left.
    public static func ftsQuery(_ text: String) -> String? {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return nil }
        return words.prefix(12).map { "\"\($0)\"*" }.joined(separator: " ")
    }

    // MARK: - SQLite plumbing

    private static let columns = "id, raw, filtered, app_name, bundle_id, window_title, page_title, url, created, updated, tags, pinned, exchanges"

    private static func encode(_ e: [NoteExchange]) -> String {
        (try? String(data: JSONEncoder().encode(e), encoding: .utf8)) ?? "[]"
    }

    private func error() -> NoteStoreError { .sqlite(String(cString: sqlite3_errmsg(db))) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    private func prepare(_ sql: String, _ values: [Any?]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw error() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let at = Int32(i + 1)
            switch value {
            case nil: sqlite3_bind_null(stmt, at)
            case let s as String: sqlite3_bind_text(stmt, at, s, -1, transient)
            case let d as Double: sqlite3_bind_double(stmt, at, d)
            case let n as Int: sqlite3_bind_int64(stmt, at, Int64(n))
            default: sqlite3_finalize(stmt); throw NoteStoreError.sqlite("unsupported value \(String(describing: value))")
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ values: [Any?]) throws {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error() }
    }

    private func scalarInt(_ sql: String) throws -> Int {
        let stmt = try prepare(sql, [])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw error() }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func query(_ sql: String, _ values: [Any?]) throws -> [Note] {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        func text(_ i: Int32) -> String? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, i))
        }
        var out: [Note] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error() }
            guard let id = text(0).flatMap(UUID.init(uuidString:)) else { continue }
            let exchanges = text(12).flatMap { try? JSONDecoder().decode([NoteExchange].self, from: Data($0.utf8)) } ?? []
            out.append(Note(id: id, raw: text(1) ?? "", filtered: text(2) ?? "", appName: text(3) ?? "",
                            bundleID: text(4), windowTitle: text(5), pageTitle: text(6), url: text(7),
                            created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                            updated: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9)),
                            tags: (text(10) ?? "").split(separator: ",").map(String.init),
                            pinned: sqlite3_column_int(stmt, 11) != 0, exchanges: exchanges))
        }
        return out
    }
}
