//  HanVietStore.swift
//  hanviet
//
//  Read-only SQLite access to the Sino-Vietnamese (Hán-Việt) reading
//  database shipped in the app bundle (hanviet/HanVietData/hanviet.db,
//  installed by scripts/fetch_hanviet.sh from the MIT-licensed
//  ph0ngp/hanviet-pinyin-wordlist).
//
//  Rows are keyed the way every reading row is already keyed: the
//  traditional character plus its numbered pinyin (中/zhong1 -> trung,
//  中/zhong4 -> trúng). A '*' pinyin row means "this character always
//  reads this way" (一 -> nhất) and is only consulted when the character
//  has no row at all for the requested pinyin.
//
//  Threading contract (same as DictionaryDatabase / StrokeDataStore): a
//  stateless Sendable value type holding only the file path — every call
//  opens its own throwaway read-only connection and closes it before
//  returning, so calls may run on any queue. A lookup is one indexed row,
//  cheap enough inside LookupSession.build's background-queue pass.
//

import Foundation
import SQLite3

/// Thin, stateless facade over hanviet.db.
nonisolated struct HanVietStore: Sendable {
    let path: String

    // MARK: - Queries

    /// Hán-Việt readings of `character` for `pinyin` (number tones, straight
    /// from CVDICT: "xue2", "Xi2", "le5"). Exact `(char, pinyin)` rows win;
    /// only when the character has no row for that pinyin is the `*`
    /// wildcard ("always reads this way") tried. An exact row that exists
    /// but carries no reading means "known, untranslatable here" and never
    /// falls back. Empty result = the word list has no reading — callers
    /// then show nothing rather than a guess.
    func readings(for character: String, pinyin: String) -> [String] {
        func deduped(_ values: [String]) -> [String] {
            values.filter { !$0.isEmpty }
                .reduce(into: []) { acc, reading in
                    if !acc.contains(reading) { acc.append(reading) }
                }
        }
        let rows = fetchRows(character: character,
                             pinyin: Self.normalize(pinyin))
        // Exact rows exist — even empty ones — so the wildcard never
        // applies; only a complete miss falls back to '*'.
        return rows.isEmpty
            ? deduped(fetchRows(character: character, pinyin: "*"))
            : deduped(rows)
    }

    /// Normalization mirrored by scripts/gen_hanviet_sqlite.py's
    /// `normalize_pinyin` — keep the two in sync. Lowercase (CVDICT has
    /// entries like "Xi2") and the neutral-tone digit stripped ("le5" ->
    /// "le", "r5" -> "r"); tones 1–4 and u:3-style digits stay untouched.
    static func normalize(_ pinyin: String) -> String {
        let lowered = pinyin.trimmingCharacters(in: .whitespaces).lowercased()
        guard lowered.count >= 2,
              lowered.last == "0" || lowered.last == "5",
              lowered.dropLast().last?.isLetter == true else { return lowered }
        return String(lowered.dropLast())
    }

    // MARK: - Plumbing

    /// SQLITE_TRANSIENT tells SQLite to copy the bytes immediately, so the
    /// Swift string's buffer may go away as soon as bind returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens a throwaway read-only connection, binds both values (never
    /// interpolated into SQL), reads the reading column in rowid order
    /// (input order of the word list), and closes everything — also on
    /// every early exit.
    private func fetchRows(character: String, pinyin: String) -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle = db else {
            if let db { sqlite3_close(db) }
            log("open failed at \(path)")
            return []
        }
        defer { sqlite3_close(handle) }

        // Column names come from the fixed schema only.
        let sql = "SELECT reading FROM hanviet WHERE char = ? AND pinyin = ? "
            + "ORDER BY rowid"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            log("prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
            return []
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, character, -1, Self.transient)
        sqlite3_bind_text(statement, 2, pinyin, -1, Self.transient)
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let cString = sqlite3_column_text(statement, 0) {
                rows.append(String(cString: cString))
            }
        }
        return rows
    }

    private func log(_ message: String) {
        #if DEBUG
        NSLog("[HANVIET] %@", message)
        #endif
    }
}
