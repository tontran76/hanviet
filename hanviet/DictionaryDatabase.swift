//
//  DictionaryDatabase.swift
//  hanviet
//
//  Read-only SQLite access to the dictionary shipped in the app bundle
//  (hanviet/Dictionary/dictionary.db, installed by
//  scripts/fetch_dictionary.sh). One `entries` table carries everything the
//  lookup screen needs: CVDICT headwords and definitions, each entry's
//  Hán-Việt readings, and — on single-character rows — that character's most
//  frequent dictionary words. Both extras are precomputed at build time
//  (scripts/gen_sqlite.py), so a lookup is one query against one database and
//  no reading list has to be opened per character.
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

/// One row of the CVDICT `entries` table, Hán-Việt readings included.
nonisolated struct DictEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let traditional: String
    let simplified: String
    /// Diacritic tone marks, straight from the database ("xué xí") —
    /// `scripts/gen_sqlite.py` converts CVDICT's number tones at build time,
    /// so the UI shows this verbatim.
    let pinyin: String
    let definition: String
    /// Hán-Việt readings aligned with `pinyin`'s syllables, one element per
    /// character (学习 -> ["học", "tập"]). Precomputed into the `hanviet`
    /// column at build time; empty when the headword's characters are not
    /// all Han, the syllable count does not match, or the word list has no
    /// reading for one of the characters.
    let hanviet: [String]
}

/// Thin, stateless facade over dictionary.db.
nonisolated struct DictionaryDatabase: Sendable {
    let path: String

    init(path: String) {
        self.path = path
    }

    // MARK: - Queries

    /// Exact matches for `word`, looked up in *both* Han columns (the model's
    /// charset is simplified, but the text box is freely editable, so a
    /// traditional spelling must resolve too). Deduplicated by row id,
    /// simplified hits first. Hán-Việt readings ride along in the row.
    func entries(matching word: String) -> [DictEntry] {
        guard !word.isEmpty else { return [] }
        var seen: Set<Int64> = []
        var result: [DictEntry] = []
        // The column names come from this fixed list only — never interpolate
        // user input into SQL text (values are bound as parameters).
        for column in ["simplified", "traditional"] {
            let rows = fetch(
                "SELECT id, traditional, simplified, pinyin, definition, "
                + "hanviet FROM entries WHERE \(column) = ?",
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
            "SELECT id, traditional, simplified, pinyin, definition, "
            + "hanviet FROM entries "
            + "WHERE simplified >= ? AND simplified < ? "
            + "UNION ALL "
            + "SELECT id, traditional, simplified, pinyin, definition, "
            + "hanviet FROM entries "
            + "WHERE traditional >= ? AND traditional < ? "
            + "LIMIT ?",
            bindings: [prefix, upper, prefix, upper, String(limit)])
    }

    // MARK: - Frequent words

    /// The character's most frequent dictionary words, most frequent first —
    /// the list a character box expands. Empty when the character has none.
    /// One query: the list is precomputed per character onto its
    /// single-character rows (see scripts/gen_sqlite.py), so expanding a box
    /// never blocks on a frequency scan.
    func phrases(for character: String, limit: Int = 10) -> [String] {
        guard !character.isEmpty else { return [] }
        var words: [String] = []
        walk("SELECT phrases FROM entries WHERE simplified = ? "
             + "AND phrases != '' LIMIT 1",
             bindings: [character]) { stmt in
            words = listField(stmt, 0)
        }
        return Array(words.prefix(limit))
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

    /// U+001F joins the list fields a TEXT column packs — Hán-Việt syllables
    /// in `hanviet`, the word list in `phrases` (scripts/gen_sqlite.py uses
    /// the same separator).
    private static let fieldSeparator: Character = "\u{1F}"

    /// Splits one U+001F-packed TEXT column into its fields ([] when empty).
    private func listField(_ stmt: OpaquePointer, _ index: Int32) -> [String] {
        let column = columnText(stmt, index)
        guard !column.isEmpty else { return [] }
        return column.split(separator: Self.fieldSeparator).map(String.init)
    }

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
                hanviet: listField(stmt, 5)))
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
