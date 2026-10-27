//
//  CharacterDataStore.swift
//  hanviet
//
//  Read-only SQLite access to the character-structure database shipped in the
//  app bundle (hanviet/CharacterData/character_data.db, installed by
//  scripts/fetch_character_data.sh). One row per character: its radical (named
//  as the character writes it, with pinyin and Hán-Việt), its stroke counts
//  and the parts it is made of — the two things the lookup screen shows for a
//  character, and nothing else. Positions are deliberately absent: the UI says
//  *which* parts a character has, never where they sit.
//
//  Everything is precomputed at build time (scripts/gen_character_db.py), so a
//  lookup is one indexed row — no second database, no runtime joins.
//
//  Threading contract (same as DictionaryDatabase and StrokeDataStore): a
//  stateless Sendable value type holding only the file path. Every call opens
//  its own throwaway read-only connection and closes it before returning, so
//  calls may run on any queue — LookupSession.build resolves every character's
//  structure on RecognitionModel's background queue.
//

import Foundation
import SQLite3

/// One part of a character — 女 in 好, 相 in 想. Readings are best-effort: a
/// component like 龸 has neither a pinyin nor a Hán-Việt reading in the
/// sources, and the chip simply shows the glyph alone.
nonisolated struct CharacterPart: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// The part's glyph, exactly as the chip draws it.
    let glyph: String
    /// Mandarin reading (diacritics, lowercase; "" when the sources have none).
    let pinyin: String
    /// Hán-Việt reading ("" when the dictionary has none).
    let hanviet: String
}

/// Everything the lookup screen knows about one character's makeup.
nonisolated struct CharacterStructure: Hashable, Sendable {
    /// Kangxi radical number (1–214); 0 when the sources have none.
    let radicalNumber: Int
    /// The radical as this character writes it — 讠 for 说, 女 for 好. Empty
    /// when unknown.
    let radical: String
    /// The radical's Mandarin reading ("" when unknown).
    let radicalPinyin: String
    /// The radical's Hán-Việt reading ("" when the dictionary has none).
    let radicalHanviet: String
    /// Strokes the radical contributes / the character's total.
    let extraStrokes: Int
    let totalStrokes: Int
    /// The parts the character is made of, in IDS order, duplicates kept
    /// (鬱 lists 木 twice because it has two 木). Empty for atomic
    /// characters — 一, 女 — which have no parts at all.
    let parts: [CharacterPart]
    /// `true` when the character is a single unit: nothing to break down.
    let isAtomic: Bool
    /// `true` when at least one part could not be resolved to a glyph the
    /// system font draws and was dropped at build time. The UI then shows a
    /// trailing ellipsis, so a partial list never reads as a complete one
    /// (學 shows 子…, never "學 = 子").
    let isIncomplete: Bool
}

/// Thin, stateless facade over character_data.db.
nonisolated struct CharacterDataStore: Sendable {
    let path: String

    init(path: String) {
        self.path = path
    }

    // MARK: - Queries

    /// The structure row for `character`, or nil when the database has no
    /// entry (a character outside CVDICT and the model's charset).
    func structure(for character: String) -> CharacterStructure? {
        guard !character.isEmpty else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle = db else {
            if let db { sqlite3_close(db) }
            log("open failed at \(path)")
            return nil
        }
        defer { sqlite3_close(handle) }

        // The column list comes from the fixed schema only; the character is
        // bound as a parameter, never interpolated into SQL.
        let sql = "SELECT radical, radical_char, radical_pinyin, radical_hanviet, "
            + "extra_strokes, total_strokes, components, atomic, incomplete "
            + "FROM characters WHERE char = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            log("prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
            return nil
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, character, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        return CharacterStructure(
            radicalNumber: Int(sqlite3_column_int(statement, 0)),
            radical: columnText(statement, 1),
            radicalPinyin: columnText(statement, 2),
            radicalHanviet: columnText(statement, 3),
            extraStrokes: Int(sqlite3_column_int(statement, 4)),
            totalStrokes: Int(sqlite3_column_int(statement, 5)),
            parts: Self.parts(from: columnText(statement, 6)),
            isAtomic: sqlite3_column_int(statement, 7) != 0,
            isIncomplete: sqlite3_column_int(statement, 8) != 0)
    }

    // MARK: - Plumbing

    /// SQLITE_TRANSIENT tells SQLite to copy the bytes immediately, so the
    /// Swift string's buffer may go away as soon as bind returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// One component list cell: parts joined by U+001F, each part packing
    /// glyph U+001E pinyin U+001E hanviet (scripts/gen_character_db.py writes
    /// exactly this). Empty strings are meaningful — a part may have no
    /// pinyin or no Hán-Việt reading — so the split keeps them.
    private static func parts(from field: String) -> [CharacterPart] {
        guard !field.isEmpty else { return [] }
        return field.split(separator: "\u{1F}").map { item in
            let pieces = item.components(separatedBy: "\u{1E}")
            return CharacterPart(
                glyph: pieces.first ?? "",
                pinyin: pieces.count > 1 ? pieces[1] : "",
                hanviet: pieces.count > 2 ? pieces[2] : "")
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    private func log(_ message: String) {
        #if DEBUG
        NSLog("[CHARDATA] %@", message)
        #endif
    }
}
