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

    /// Exact matches for `word`, looked up in *both* Han columns (the two
    /// models' charsets are per-script, but the text box is freely editable,
    /// so either spelling must resolve). Deduplicated by row id, simplified
    /// hits first. Hán-Việt readings ride along in the row.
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
                bindings: [.text(word)])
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
            bindings: [.text(prefix), .text(upper), .text(prefix), .text(upper),
                       .number(limit)])
    }

    // MARK: - Typed pinyin / Hán-Việt

    /// Headwords whose pinyin (or Hán-Việt) search key starts with the typed
    /// query's key — what the candidate sheet lists. One indexed range scan per
    /// kind: every key starting with `key` lies in [key, key + HIGH), the same
    /// trick `entries(withPrefix:)` uses.
    ///
    /// **Tones matter when they are typed.** A query carrying marks ("hải",
    /// "hǎo", "học tập") is matched against the stored reading *with its marks
    /// kept* — the same range trick over the display column with its separators
    /// folded away — so "hải" can never surface hài/hại, and "hǎo" cannot
    /// surface hào. An unmarked query ("hai") keeps the toneless match, which is
    /// what makes it list every variant.
    ///
    /// Ordering: an exact key hit first (typing "xuexi" puts 学习 above
    /// 学习班; a toned query puts the exactly-toned reading first), then corpus
    /// frequency, then the shorter spelling, then id — the sheet is a picker, so
    /// the headwords someone is likely to want come first. Candidates are
    /// deduplicated by spelling (中 read "trung" and "trúng" is one choice to
    /// make, not two) and headwords longer than the text box's 8-character cap
    /// are skipped, since they could never be looked up.
    func candidates(matching query: String, kind: InputKind,
                    limit: Int = 40) -> [InputCandidate] {
        guard InputSearch.isSearchable(query, kind: kind) else { return [] }
        let key = InputSearch.key(for: query, kind: kind)
        // The column comes from the closed `InputKind` enum — never from input.
        let column = kind.keyColumn
        let expression = Self.tonedExpression(for: kind)
        let toned = InputSearch.isToned(query, kind: kind)

        var sql = "SELECT id, traditional, simplified, pinyin, definition, hanviet "
            + "FROM entries "
            + "WHERE \(column) >= ?1 AND \(column) < ?2 "
            + "AND length(simplified) <= 8 "
        var bindings: [Binding] = [.text(key), .text(key + "\u{10FFFF}")]
        if toned {
            // Tones were typed: keep only the readings that match them.
            let tonedKey = InputSearch.tonedKey(for: query, kind: kind)
            sql += "AND \(expression) >= ?3 AND \(expression) < ?4 "
            sql += "ORDER BY (\(expression) = ?3) DESC, (\(column) = ?1) DESC, "
                + "freq DESC, length(simplified), id LIMIT ?5"
            bindings += [.text(tonedKey), .text(tonedKey + "\u{10FFFF}"),
                         .number(limit * 4)]
        } else if kind == .hanviet {
            // Hán-Việt is tone-specific even without marks: an unmarked syllable
            // *is* the level (ngang) tone, so "phong" leads with 风 and 封 — the
            // readings spelled exactly so — before phóng/phòng. Nothing is
            // filtered: the other tones still follow, ranked by frequency.
            sql += "ORDER BY (\(expression) = ?1) DESC, freq DESC, "
                + "length(simplified), id LIMIT ?3"
            bindings.append(.number(limit * 4))
        } else {
            sql += "ORDER BY (\(column) = ?1) DESC, freq DESC, "
                + "length(simplified), id LIMIT ?3"
            bindings.append(.number(limit * 4))
        }

        var result: [InputCandidate] = []
        var seen: Set<String> = []
        walk(sql, bindings: bindings) { stmt in
            guard result.count < limit else { return }
            let simplified = columnText(stmt, 2)
            guard seen.insert(simplified).inserted else { return }
            result.append(InputCandidate(
                id: sqlite3_column_int64(stmt, 0),
                simplified: simplified,
                traditional: columnText(stmt, 1),
                pinyin: columnText(stmt, 3),
                hanviet: listField(stmt, 5),
                definition: columnText(stmt, 4),
                kind: kind))
        }
        return result
    }

    /// The stored reading with its marks **kept** and its separators folded away
    /// — the form a toned query is matched against. `pinyin` is space-joined
    /// (and occasionally carries CVDICT's "-" and "," separators), `hanviet`
    /// joins its syllables with U+001F. `lower()` is enough for case because the
    /// only capitals in these columns are unaccented (the surname "Xiāng").
    private static func tonedExpression(for kind: InputKind) -> String {
        switch kind {
        case .pinyin:
            return "lower(replace(replace(replace(pinyin, ' ', ''), '-', ''), ',', ''))"
        case .hanviet:
            return "lower(replace(hanviet, char(31), ''))"
        }
    }

    // MARK: - Frequent words

    /// The character's most frequent dictionary words, most frequent first —
    /// the list a character box expands. Empty when the character has none.
    /// One query: the list is precomputed per character onto its
    /// single-character rows (see scripts/gen_sqlite.py), so expanding a box
    /// never blocks on a frequency scan. The build keeps up to
    /// `PHRASES_PER_CHAR` (50) words and this default hands all of them back;
    /// `limit` is only a caller-side trim.
    func phrases(for character: String, limit: Int = 50) -> [String] {
        guard !character.isEmpty else { return [] }
        var words: [String] = []
        walk("SELECT phrases FROM entries WHERE simplified = ? "
             + "AND phrases != '' LIMIT 1",
             bindings: [.text(character)]) { stmt in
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
        walk(sql, bindings: [.number(maxLength), .number(maxLength)]) { stmt in
            if let text = sqlite3_column_text(stmt, 0) {
                result.insert(String(cString: text))
            }
        }
        return result
    }

    // MARK: - Plumbing

    /// A bound statement parameter. Numbers are bound as numbers: SQLite
    /// compares a text-bound value against an INTEGER column (or a `LIMIT`)
    /// by type, so numeric parameters need the numeric binding.
    private enum Binding {
        case text(String)
        case number(Int)
    }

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
    private func walk(_ sql: String, bindings: [Binding], row: (OpaquePointer) -> Void) {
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
            let position = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, position, text, -1, Self.transient)
            case .number(let number):
                sqlite3_bind_int64(statement, position, Int64(number))
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW {
            row(statement)
        }
    }

    private func fetch(_ sql: String, bindings: [Binding]) -> [DictEntry] {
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
