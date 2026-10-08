//  StrokeDataStore.swift
//  hanviet
//
//  Read-only SQLite access to the stroke-order database shipped in the app
//  bundle (hanviet/StrokeData/stroke_data.db, installed by
//  scripts/fetch_stroke_data.sh from the hanzi-writer-data npm package).
//  This is what makes stroke animation work with no network at all.
//
//  Threading contract (same as DictionaryDatabase): a stateless Sendable
//  value type holding only the file path — every call opens its own
//  throwaway read-only connection and closes it before returning, so calls
//  may run on any queue. A lookup is one indexed row of a couple of KB:
//  cheap enough to run where hanzi-writer's charDataLoader callback arrives
//  (the main actor).
//

import Foundation
import SQLite3
import HanziWriter

/// Thin, stateless facade over stroke_data.db.
nonisolated struct StrokeDataStore: Sendable {
    let path: String

    init(path: String) { self.path = path }

    // MARK: - Queries

    /// Stroke geometry for `character`, decoded as the wrapper's `HWCharData`
    /// (stroke paths + medians). Nil when the character is not in the
    /// bundled set — the caller then falls back to the CDN, and finally to
    /// the idle system-font glyph.
    func charData(for character: String) -> HWCharData? {
        guard let json = jsonData(for: character),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HWCharData.self, from: data)
    }

    // MARK: - Plumbing

    /// SQLITE_TRANSIENT tells SQLite to copy the bytes immediately, so the
    /// Swift string's buffer may go away as soon as bind returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens a throwaway read-only connection, binds `character` as a
    /// parameter (never interpolated into SQL), reads the single row's JSON,
    /// and closes everything — also on every early exit.
    private func jsonData(for character: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle = db else {
            if let db { sqlite3_close(db) }
            log("open failed at \(path)")
            return nil
        }
        defer { sqlite3_close(handle) }

        // The column name comes from the fixed schema only.
        let sql = "SELECT data FROM strokes WHERE char = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let statement = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            log("prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
            return nil
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, character, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let cString = sqlite3_column_text(statement, 0) else {
            return nil
        }
        return String(cString: cString)
    }

    private func log(_ message: String) {
        #if DEBUG
        NSLog("[STROKE] %@", message)
        #endif
    }
}
