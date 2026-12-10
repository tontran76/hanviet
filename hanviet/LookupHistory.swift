//
//  LookupHistory.swift
//  hanviet
//
//  Layer 1 (model) — the lookup history behind the history sheet (the clock
//  icon inside the text box, see HistorySheet.swift).
//
//  One entry is one successful dictionary lookup (the tap of the Look up
//  button that produced a results screen — see `RecognitionModel.lookup`):
//  the text, its pinyin and Hán-Việt readings, the script it was looked up in
//  and when. The store keeps the most recent `limit` (50) entries, newest
//  first, persisted as JSON in UserDefaults — 50 short entries is a few KB, so
//  there is nothing to gain from SQLite. Re-looking up the same text in the
//  same script moves the existing entry to the front instead of stacking a
//  duplicate (and refreshes its readings).
//
//  Pure Foundation — no UI types, host-compilable, exercised by
//  scripts/lookup_history_test.sh.
//

import Combine
import Foundation

/// One successful dictionary lookup, as shown in the history sheet.
struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    /// The text that was looked up (already capped at
    /// `RecognitionModel.maxInputCharacters` by `lookup()`).
    let text: String
    /// The text's display pinyin at lookup time ("xué xí"), straight from the
    /// session's `LookupReadings`; "" when the dictionary has none.
    let pinyin: String
    /// The text's Hán-Việt reading at lookup time ("học tập"); "" when the
    /// dictionary has none (CVDICT entries without a complete reading).
    let hanviet: String
    /// The script the results screen rendered the lookup in.
    let script: ChineseScript
    /// When the lookup ran.
    let date: Date

    /// The keys the stored JSON uses. Spelled out for the same reason the
    /// storage key is versioned: this is a persisted format.
    private enum CodingKeys: String, CodingKey {
        case id, text, pinyin, hanviet, script, date
    }

    init(id: UUID = UUID(),
         text: String,
         pinyin: String = "",
         hanviet: String = "",
         script: ChineseScript,
         date: Date = Date()) {
        self.id = id
        self.text = text
        self.pinyin = pinyin
        self.hanviet = hanviet
        self.script = script
        self.date = date
    }

    /// The readings were added after the first release, under the same
    /// `lookupHistory.v1` key: an entry saved before them simply has none, so
    /// the two keys are optional here — a missing reading must not drop the
    /// whole history as corrupt.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        pinyin = try container.decodeIfPresent(String.self, forKey: .pinyin) ?? ""
        hanviet = try container.decodeIfPresent(String.self, forKey: .hanviet) ?? ""
        script = try container.decode(ChineseScript.self, forKey: .script)
        date = try container.decode(Date.self, forKey: .date)
    }

    /// "xué xí · học tập" — whichever halves the entry has, in the order the
    /// candidate sheet shows them (`InputCandidate.readings`); "" when the
    /// lookup recorded no reading at all.
    var readings: String {
        [pinyin, hanviet].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Observable, UserDefaults-backed store for the last `limit` lookups.
///
/// `RecognitionModel` owns one and records into it; `HistorySheet` observes
/// it (`@ObservedObject`) so a recorded or cleared history updates the list
/// while the sheet is open. The `UserDefaults` instance is injectable so the
/// host test can round-trip through a throwaway suite.
final class LookupHistoryStore: ObservableObject {
    /// How many lookups are kept — the history sheet shows at most this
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
    /// to the front and trimming to `limit`. The readings are what the session
    /// resolved for this lookup (empty when it had none, e.g. after an upgrade
    /// from a version that did not record them).
    func record(text: String,
                script: ChineseScript,
                pinyin: String = "",
                hanviet: String = "",
                date: Date = Date()) {
        var updated = entries.filter { !($0.text == text && $0.script == script) }
        updated.insert(HistoryEntry(text: text,
                                    pinyin: pinyin,
                                    hanviet: hanviet,
                                    script: script,
                                    date: date),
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
        // than crashing the history sheet.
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
