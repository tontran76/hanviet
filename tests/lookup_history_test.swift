//
//  lookup_history_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift,
//  hanviet/ScriptDetector.swift and hanviet/LookupHistory.swift unchanged
//  and verifies the lookup history behind the history sheet: newest-first
//  order, the pinyin + Hán-Việt readings recorded with each lookup, the
//  move-to-front dedup (which refreshes those readings), the 50-entry cap,
//  clear, the UserDefaults persistence round trip, storage written before
//  the readings existed, and the corrupt-data fallback.
//  Run with: scripts/lookup_history_test.sh
//

import Foundation

private var failures = 0

private func expect(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok  - \(message)")
    } else {
        failures += 1
        print("  FAIL- \(message)")
    }
}

/// A throwaway UserDefaults suite so the test never touches the user's real
/// history (and each group can start from a clean slate).
private func makeSuite(_ name: String) -> UserDefaults {
    let suiteName = "hanviet.lookup-history-test.\(name)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

@main
struct LookupHistoryTest {
    static func main() {
        let key = LookupHistoryStore.storageKey

        // ---------------------------------------------------------------
        print("1) Fresh store is empty")
        // ---------------------------------------------------------------
        do {
            let store = LookupHistoryStore(defaults: makeSuite("fresh"))
            expect(store.entries.isEmpty, "no entries on first launch")
        }

        // ---------------------------------------------------------------
        print("2) Recording: newest first, readings included")
        // ---------------------------------------------------------------
        do {
            let store = LookupHistoryStore(defaults: makeSuite("order"))
            store.record(text: "学习", script: .simplified,
                         pinyin: "xué xí", hanviet: "học tập")
            store.record(text: "發", script: .traditional,
                         pinyin: "fā", hanviet: "phát")
            expect(store.entries.map(\.text) == ["發", "学习"],
                   "two records -> newest first")
            expect(store.entries.first?.script == .traditional,
                   "entry carries the script it was looked up in")
            expect(store.entries.first?.readings == "fā · phát",
                   "entry carries its pinyin and Hán-Việt readings (got \(store.entries.first?.readings ?? "-"))")
            expect(store.entries.last?.readings == "xué xí · học tập",
                   "the older entry keeps its own readings (got \(store.entries.last?.readings ?? "-"))")

            // CVDICT has headwords with pinyin but no complete Hán-Việt
            // reading, and a lookup can carry no readings at all: the row
            // shows whichever halves exist, never a stray separator.
            let pinyinOnly = LookupHistoryStore(defaults: makeSuite("pinyin-only"))
            pinyinOnly.record(text: "學生", script: .traditional,
                              pinyin: "xué sheng")
            expect(pinyinOnly.entries.first?.readings == "xué sheng",
                   "a lookup without a Hán-Việt reading shows the pinyin alone (got \(pinyinOnly.entries.first?.readings ?? "-"))")

            let bare = LookupHistoryStore(defaults: makeSuite("bare"))
            bare.record(text: "中", script: .simplified)
            expect(bare.entries.first?.readings == "",
                   "no readings -> an empty string, nothing to show")
        }

        // ---------------------------------------------------------------
        print("3) Dedup: same text + script moves to front")
        // ---------------------------------------------------------------
        do {
            let store = LookupHistoryStore(defaults: makeSuite("dedup"))
            store.record(text: "学习", script: .simplified)
            store.record(text: "發", script: .traditional)
            store.record(text: "学习", script: .simplified,
                         pinyin: "xué xí", hanviet: "học tập")
            expect(store.entries.map(\.text) == ["学习", "發"],
                   "re-lookup moves the entry up, no duplicate")
            expect(store.entries.count == 2, "still two entries")
            expect(store.entries.first?.readings == "xué xí · học tập",
                   "re-looking up refreshes the recorded readings (got \(store.entries.first?.readings ?? "-"))")
        }

        // ---------------------------------------------------------------
        print("4) Same text, different script, stays distinct")
        // ---------------------------------------------------------------
        do {
            let store = LookupHistoryStore(defaults: makeSuite("scripts"))
            store.record(text: "乾", script: .simplified)
            store.record(text: "乾", script: .traditional)
            expect(store.entries.map(\.script) == [.traditional, .simplified],
                   "one entry per (text, script) pair")
        }

        // ---------------------------------------------------------------
        print("5) Cap at \(LookupHistoryStore.limit)")
        // ---------------------------------------------------------------
        do {
            let store = LookupHistoryStore(defaults: makeSuite("cap"))
            for i in 0..<(LookupHistoryStore.limit + 10) {
                store.record(text: "字\(i)", script: .simplified)
            }
            expect(store.entries.count == LookupHistoryStore.limit,
                   "trimmed to the limit")
            expect(store.entries.first?.text == "字\(LookupHistoryStore.limit + 9)",
                   "the newest entry survived the trim")
            expect(store.entries.last?.text == "字10",
                   "the oldest entries were dropped")
        }

        // ---------------------------------------------------------------
        print("6) Clear")
        // ---------------------------------------------------------------
        do {
            let defaults = makeSuite("clear")
            let store = LookupHistoryStore(defaults: defaults)
            store.record(text: "学习", script: .simplified)
            store.clear()
            expect(store.entries.isEmpty, "entries gone")
            expect(LookupHistoryStore(defaults: defaults).entries.isEmpty,
                   "clear persisted (fresh store is empty too)")
        }

        // ---------------------------------------------------------------
        print("7) Persistence round trip")
        // ---------------------------------------------------------------
        do {
            let defaults = makeSuite("persist")
            let store = LookupHistoryStore(defaults: defaults)
            store.record(text: "学习", script: .simplified,
                         pinyin: "xué xí", hanviet: "học tập")
            store.record(text: "發", script: .traditional,
                         pinyin: "fā", hanviet: "phát")
            let reloaded = LookupHistoryStore(defaults: defaults)
            expect(reloaded.entries.map(\.text) == ["發", "学习"],
                   "a new store on the same defaults sees the history")
            expect(reloaded.entries.map(\.id) == store.entries.map(\.id),
                   "ids survive the round trip")
            expect(reloaded.entries.first?.date == store.entries.first?.date,
                   "dates survive the round trip")
            expect(reloaded.entries.map(\.readings) == store.entries.map(\.readings)
                   && reloaded.entries.last?.readings == "xué xí · học tập",
                   "readings survive the round trip (got \(reloaded.entries.map(\.readings)))")
        }

        // ---------------------------------------------------------------
        print("8) Corrupt stored data falls back to empty")
        // ---------------------------------------------------------------
        do {
            let defaults = makeSuite("corrupt")
            defaults.set(Data("not json".utf8), forKey: key)
            let store = LookupHistoryStore(defaults: defaults)
            expect(store.entries.isEmpty, "corrupt data -> empty history")
            store.record(text: "中", script: .simplified)
            expect(store.entries.count == 1, "recording still works after that")
        }

        // ---------------------------------------------------------------
        print("9) Storage from before readings existed still loads")
        // ---------------------------------------------------------------
        do {
            // The readings arrived without a storage-key bump, so the JSON
            // on an upgraded device has neither key: the entry must decode
            // with empty readings rather than fall back to an empty history.
            let defaults = makeSuite("legacy")
            let id = UUID()
            let json = "[{\"id\":\"\(id.uuidString)\",\"text\":\"学习\","
                + "\"script\":\"simplified\",\"date\":700000000}]"
            defaults.set(Data(json.utf8), forKey: key)
            let store = LookupHistoryStore(defaults: defaults)
            expect(store.entries.count == 1,
                   "an entry written before readings existed survives")
            expect(store.entries.first?.text == "学习"
                   && store.entries.first?.id == id,
                   "its text, id and script decode as stored")
            expect(store.entries.first?.readings == "",
                   "the missing readings decode to empty, not as corrupt data")
        }

        // ---------------------------------------------------------------
        print(failures == 0 ? "\nAll lookup-history tests passed."
                            : "\n\(failures) lookup-history test(s) FAILED.")
        exit(failures == 0 ? 0 : 1)
    }
}

