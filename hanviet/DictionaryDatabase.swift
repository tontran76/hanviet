//
//  DictionaryDatabase.swift
//  hanviet
//
//  Read-only SQLite access to the CVDICT dictionary shipped in the app
//  bundle (hanviet/Dictionary/dictionary.db, installed by
//  scripts/fetch_dictionary.sh).
//
//  Threading contract:
//    * `DictionaryDatabase` is a Sendable value type holding nothing but the
//      file path — deliberately free of shared mutable state. Every call
//      opens its own short-lived read-only connection, prepares its
//      statements, and closes everything before returning, so calls may run
//      concurrently on any queue without coordination.
//    * Every method is synchronous and BLOCKS. Call it off the main actor —
//      RecognitionModel dispatches lookups to its serial background queue.
//

import Foundation
import SQLite3

/// One row of the CVDICT `entries` table.
nonisolated struct DictEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let traditional: String
    let simplified: String
    /// Number tones, straight from the database ("xue2 xi2") — run it through
    /// `Pinyin.display(_:)` before showing it to the user.
    let pinyin: String
    let definition: String
}

/// Thin, stateless facade over dictionary.db.
nonisolated struct DictionaryDatabase: Sendable {
    let path: String

    init(path: String) { self.path = path }

    // MARK: - Queries

    /// Exact matches for `word`, looked up in *both* Han columns (the model's
    /// charset is simplified, but the text box is freely editable, so a
    /// traditional spelling must resolve too). Deduplicated by row id,
    /// simplified hits first.
    func entries(matching word: String) -> [DictEntry] {
        guard !word.isEmpty else { return [] }
        var seen: Set<Int64> = []
        var result: [DictEntry] = []
        // The column names come from this fixed list only — never interpolate
        // user input into SQL text (values are bound as parameters).
        for column in ["simplified", "traditional"] {
            let rows = fetch(
                "SELECT id, traditional, simplified, pinyin, definition "
                + "FROM entries WHERE \(column) = ?",
                bindings: [word])
            for row in rows where seen.insert(row.id).inserted {
                result.append(row)
            }
        }
        return result
    }

    /// Entries whose Han text *starts with* `prefix` (index range scan, not a
    /// table scan) — fallback suggestions when a segment has no exact hit.
    func entries(withPrefix prefix: String, limit: Int = 8) -> [DictEntry] {
        guard !prefix.isEmpty else { return [] }
        // Every string starting with `prefix` lies in [prefix, prefix + HIGH):
        // lexicographic bounds that let SQLite use idx_simplified /
        // idx_traditional instead of scanning the table.
        let upper = prefix + "\u{10FFFF}"
        return fetch(
            "SELECT id, traditional, simplified, pinyin, definition "
            + "FROM entries WHERE simplified >= ? AND simplified < ? "
            + "UNION ALL "
            + "SELECT id, traditional, simplified, pinyin, definition "
            + "FROM entries WHERE traditional >= ? AND traditional < ? "
            + "LIMIT ?",
            bindings: [prefix, upper, prefix, upper, String(limit)])
    }

    /// Every dictionary key short enough for the segmenter's match window.
    /// Both Han columns are included so either spelling can seed a match.
    func words(maxLength: Int) -> Set<String> {
        var result = Set<String>()
        let sql = "SELECT simplified FROM entries WHERE length(simplified) <= ? "
            + "UNION ALL "
            + "SELECT traditional FROM entries WHERE length(traditional) <= ?"
        walk(sql, bindings: [String(maxLength), String(maxLength)]) { stmt in
            if let text = sqlite3_column_text(stmt, 0) {
                result.insert(String(cString: text))
            }
        }
        return result
    }

    // MARK: - Plumbing

    /// SQLITE_TRANSIENT tells SQLite to copy the bytes immediately, so the
    /// Swift string's buffer may go away as soon as bind returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens a throwaway read-only connection, runs `sql` with `bindings`,
    /// and hands every result row to `row`. Everything is finalized and the
    /// connection closed before returning — also on early exit.
    private func walk(_ sql: String, bindings: [String], row: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle = db else {
            if let db { sqlite3_close(db) }
            log("open failed at \(path)")
            return
        }
        defer { sqlite3_close(handle) }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            log("prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
            return
        }
        defer { sqlite3_finalize(statement) }

        for (index, value) in bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, Self.transient)
        }
        while sqlite3_step(statement) == SQLITE_ROW {
            row(statement)
        }
    }

    private func fetch(_ sql: String, bindings: [String]) -> [DictEntry] {
        var rows: [DictEntry] = []
        walk(sql, bindings: bindings) { stmt in
            rows.append(DictEntry(
                id: sqlite3_column_int64(stmt, 0),
                traditional: columnText(stmt, 1),
                simplified: columnText(stmt, 2),
                pinyin: columnText(stmt, 3),
                definition: columnText(stmt, 4)))
        }
        return rows
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    private func log(_ message: String) {
        #if DEBUG
        NSLog("[DICT] %@", message)
        #endif
    }
}
