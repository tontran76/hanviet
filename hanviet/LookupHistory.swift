//
//  LookupHistory.swift
//  hanviet
//
//  Layer 1 (model) — the lookup history behind the settings screen's
//  "History" section, plus the store the default character mode is read from.
//
//  One entry is one successful dictionary lookup (the tap of the Look up
//  button that produced a results screen — see `RecognitionModel.lookup`):
//  the text, the script it was looked up in and when. The store keeps the
//  most recent `limit` (50) entries, newest first, persisted as JSON in
//  UserDefaults — 50 short entries is a few KB, so there is nothing to gain
//  from SQLite. Re-looking up the same text in the same script moves the
//  existing entry to the front instead of stacking a duplicate.
//
//  Pure Foundation — no UI types, host-compilable, exercised by
//  scripts/lookup_history_test.sh.
//

import Combine
import Foundation

/// One successful dictionary lookup, as shown on the settings screen.
struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    /// The text that was looked up (already capped at
    /// `RecognitionModel.maxInputCharacters` by `lookup()`).
    let text: String
    /// The script the results screen rendered the lookup in.
    let script: ChineseScript
    /// When the lookup ran.
    let date: Date

    init(id: UUID = UUID(),
         text: String,
         script: ChineseScript,
         date: Date = Date()) {
        self.id = id
        self.text = text
        self.script = script
        self.date = date
    }
}

/// Observable, UserDefaults-backed store for the last `limit` lookups.
///
/// `RecognitionModel` owns one and records into it; `SettingsView` observes
/// it (`@ObservedObject`) so a recorded or cleared history updates the list
/// while the sheet is open. The `UserDefaults` instance is injectable so the
/// host test can round-trip through a throwaway suite.
final class LookupHistoryStore: ObservableObject {
    /// How many lookups are kept — the settings screen shows at most this
    /// many rows.
    static let limit = 50

    /// UserDefaults key the JSON-encoded entries live under. Versioned so a
    /// future format change can start fresh instead of failing to decode.
    static let storageKey = "lookupHistory.v1"

    /// Newest first.
    @Published private(set) var entries: [HistoryEntry]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.entries = Self.load(from: defaults)
    }

    /// Records a successful lookup, moving an identical (text, script) entry
    /// to the front and trimming to `limit`.
    func record(text: String, script: ChineseScript, date: Date = Date()) {
        var updated = entries.filter { !($0.text == text && $0.script == script) }
        updated.insert(HistoryEntry(text: text, script: script, date: date),
                       at: 0)
        entries = Array(updated.prefix(Self.limit))
        save()
    }

    /// Forgets every lookup.
    func clear() {
        entries = []
        save()
    }

    // MARK: - Persistence

    private static func load(from defaults: UserDefaults) -> [HistoryEntry] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = Self.decodeDateStrategy
        // Corrupt data (a partial write, an older format) starts empty rather
        // than crashing the settings screen.
        return (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = Self.encodeDateStrategy
        guard let data = try? encoder.encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Dates as plain seconds-since-reference doubles: full sub-second
    /// precision (ISO-8601 would truncate, making rapid lookups compare
    /// unequal across a round trip) and stable across OS versions.
    private static let decodeDateStrategy: JSONDecoder.DateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        return Date(timeIntervalSinceReferenceDate: try container.decode(Double.self))
    }

    private static let encodeDateStrategy: JSONEncoder.DateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(date.timeIntervalSinceReferenceDate)
    }
}
