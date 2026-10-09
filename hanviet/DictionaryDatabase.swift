//
//  DictionaryDatabase.swift
//  hanviet
//
//  Read-only SQLite access to the two databases shipped in the app bundle:
//  the CVDICT dictionary (hanviet/Dictionary/dictionary.db, installed by
//  scripts/fetch_dictionary.sh) and the Hán-Việt reading list
//  (hanviet/HanVietData/hanviet.db, installed by scripts/fetch_hanviet.sh).
//  The second one is optional: without it entries come back with an empty
//  `hanviet` and the UI simply shows the pinyin alone.
//
//  Threading contract:
//    * `DictionaryDatabase` is a Sendable value type holding nothing but
//      file paths — deliberately free of shared mutable state. Every call
//      opens its own short-lived read-only connections, prepares its
//      statements, and closes everything before returning, so calls may
//      run concurrently on any queue without coordination.
//    * Every method is synchronous and BLOCKS. Call it off the main actor —
//      RecognitionModel dispatches lookups to its serial background queue.
//

import Foundation
import SQLite3

/// One row of the CVDICT `entries` table, with its Hán-Việt readings
/// attached (see `DictionaryDatabase`).
nonisolated struct DictEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let traditional: String
    let simplified: String
    /// Number tones, straight from the database ("xue2 xi2") — run it through
    /// `Pinyin.display(_:)` before showing it to the user.
    let pinyin: String
    let definition: String
    /// Hán-Việt readings aligned with `pinyin`'s syllables, one element per
    /// character (学习 -> ["học", "tập"]). Empty when hanviet.db is absent,
    /// the headword's characters are not all Han, the syllable count does
    /// not match, or the word list has no reading.
    let hanviet: [String]
}

/// Thin, stateless facade over dictionary.db (+ optional hanviet.db).
nonisolated struct DictionaryDatabase: Sendable {
    let path: String

    /// Hán-Việt lookups; nil when hanviet.db is not bundled — entries then
    /// come back with an empty `hanviet` and the UI shows pinyin alone.
    private let hanViet: HanVietStore?

    init(path: String, hanvietPath: String? = nil) {
        self.path = path
        self.hanViet = hanvietPath.map(HanVietStore.init(path:))
    }

    // MARK: - Queries

    /// Exact matches for `word`, looked up in *both* Han columns (the model's
    /// charset is simplified, but the text box is freely editable, so a
    /// traditional spelling must resolve too). Deduplicated by row id,
    /// simplified hits first. Hán-Việt readings are attached (see
    /// `attachingHanViet(to:)`).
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
                result.append(attachingHanViet(to: row))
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
            .map(attachingHanViet)
    }

    // MARK: - Hán-Việt

    /// Joins the headword's characters with its pinyin syllables — one
    /// syllable per character is the CVDICT norm (學習 / "xue2 xi2"). The
    /// join is all-or-nothing: a word only gets readings when *every*
    /// character resolves, so a partial join can never read as a wrong
    /// word (学习 must show "học tập", never just "học").
    private func attachingHanViet(to entry: DictEntry) -> DictEntry {
        guard let hanViet else { return entry }
        let characters = Array(entry.traditional)
        let syllables = entry.pinyin.split(separator: " ").map(String.init)
        guard !characters.isEmpty,
              characters.count == syllables.count,
              characters.allSatisfy(Segmenter.isHan) else { return entry }
        var readings: [String] = []
        for (character, syllable) in zip(characters, syllables) {
            let perCharacter = hanViet.readings(for: String(character),
                                                pinyin: syllable)
            guard !perCharacter.isEmpty else { return entry }
            // A character with several readings for one pinyin (乀 fu2 ->
            // "phật, phất") keeps them together as its slot's value.
            readings.append(perCharacter.joined(separator: ", "))
        }
        return DictEntry(id: entry.id, traditional: entry.traditional,
                         simplified: entry.simplified, pinyin: entry.pinyin,
                         definition: entry.definition, hanviet: readings)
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
                definition: columnText(stmt, 4),
                hanviet: []))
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
