//
//  segmenter_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift, hanviet/Pinyin.swift,
//  hanviet/DictionaryDatabase.swift and hanviet/LookupSession.swift
//  unchanged and verifies segmentation, tone-mark conversion, the rule that
//  places a box's traditional spellings (TraditionalForms) and — when
//  dictionary.db is present — real CVDICT queries, the Hán-Việt readings
//  and the frequent-word lists that same table carries.
//  Run with: scripts/segmenter_test.sh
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

private func cards(_ segments: [WordSegment]) -> String {
    segments.map { "\($0.text)\($0.isKnown ? "" : "?")" }.joined(separator: " ")
}

@main
struct SegmenterTest {
    /// Small dictionary stand-in: enough to exercise longest-match repair
    /// without needing the database.
    static let fixture: Set<String> = [
        "学习", "学", "习", "好", "中国人", "中国", "国人", "不亦乐乎",
        "中华", "人民", "共和国", "你好", "OK",
    ]

    static func main() {
        // Positional arg: [0] dictionary.db — may be an empty string.
        let arguments = Array(CommandLine.arguments.dropFirst())
        let dbPath: String? = (arguments.indices.contains(0)
            && !arguments[0].isEmpty) ? arguments[0] : nil

        // ---------------------------------------------------------------
        print("1) Exact dictionary words stay a single card (both paths)")
        // ---------------------------------------------------------------
        for tokenizer in [true, false] {
            let segmenter = Segmenter(words: fixture, useTokenizer: tokenizer)
            let result = segmenter.segment("学习")
            expect(result.map(\.text) == ["学习"] && result[0].isKnown,
                   "[tokenizer=\(tokenizer)] 学习 -> one known card (got \(cards(result)))")
        }

        // ---------------------------------------------------------------
        print("2) Unknown compounds split by forward maximum matching")
        // ---------------------------------------------------------------
        let fmm = Segmenter(words: fixture, useTokenizer: false)
        expect(fmm.segment("中国人好").map(\.text) == ["中国人", "好"],
               "中国人好 -> 中国人 + 好, longest match first (got \(cards(fmm.segment("中国人好"))))")
        expect(fmm.segment("学好").map(\.text) == ["学", "好"],
               "学好 -> 学 + 好 (got \(cards(fmm.segment("学好"))))")

        // ---------------------------------------------------------------
        print("3) Unmatched characters stay as unknown cards")
        // ---------------------------------------------------------------
        let unknown = fmm.segment("猫")
        expect(unknown.map(\.text) == ["猫"] && !unknown[0].isKnown,
               "猫 -> one unknown card (got \(cards(unknown)))")

        // ---------------------------------------------------------------
        print("4) Punctuation and whitespace never become cards")
        // ---------------------------------------------------------------
        expect(fmm.segment("学习。中国，").map(\.text) == ["学习", "中国"],
               "punctuation dropped (got \(cards(fmm.segment("学习。中国，"))))")
        expect(fmm.segment("学习 中国").map(\.text) == ["学习", "中国"],
               "whitespace dropped (got \(cards(fmm.segment("学习 中国"))))")
        expect(fmm.segment("。。。").isEmpty, "punctuation-only input -> no cards")
        expect(fmm.segment("  ").isEmpty, "whitespace-only input -> no cards")

        // ---------------------------------------------------------------
        print("5) Latin runs stay intact; cards account for every han char")
        // ---------------------------------------------------------------
        expect(fmm.segment("OK中国").map(\.text) == ["OK", "中国"],
               "OK中国 -> OK + 中国 (got \(cards(fmm.segment("OK中国"))))")
        let sample = "学猫习。中"
        let joined = fmm.segment(sample).map(\.text).joined()
        expect(joined == "学猫习中",
               "every non-punctuation character survives segmentation (got \(joined))")

        // ---------------------------------------------------------------
        print("6) Tokenizer path preserves coverage of the input")
        // ---------------------------------------------------------------
        let tokenized = Segmenter(words: fixture, useTokenizer: true)
        for input in ["中国", "学习中国人", "不亦乐乎"] {
            let rebuilt = tokenized.segment(input).map(\.text).joined()
            expect(rebuilt == input,
                   "\"\(input)\" -> cards reassemble the input (got \(rebuilt))")
        }

        // ---------------------------------------------------------------
        print("7) Pinyin tone-mark conversion")
        // ---------------------------------------------------------------
        expect(Pinyin.display("xue2 xi2") == "xué xí",
               "xue2 xi2 -> \(Pinyin.display("xue2 xi2"))")
        expect(Pinyin.display("bu4 yi4 le4 hu1") == "bù yì lè hū",
               "bu4 yi4 le4 hu1 -> \(Pinyin.display("bu4 yi4 le4 hu1"))")
        expect(Pinyin.display("nu:4") == "nǜ", "nu:4 -> \(Pinyin.display("nu:4"))")
        expect(Pinyin.display("hao3") == "hǎo", "hao3 -> \(Pinyin.display("hao3"))")
        expect(Pinyin.display("liu2") == "liú", "liu2 -> \(Pinyin.display("liu2"))")
        expect(Pinyin.display("gui4") == "guì", "gui4 -> \(Pinyin.display("gui4"))")
        expect(Pinyin.display("er4 ling2 yi1 jiu3") == "èr líng yī jiǔ",
               "er4 ling2 yi1 jiu3 -> \(Pinyin.display("er4 ling2 yi1 jiu3"))")
        expect(Pinyin.display("yi1 ge5 - tian1") == "yī ge - tiān",
               "yi1 ge5 - tian1 -> \(Pinyin.display("yi1 ge5 - tian1"))")
        expect(Pinyin.display("AA - zhi4") == "AA - zhì",
               "AA - zhi4 -> \(Pinyin.display("AA - zhi4"))")
        expect(Pinyin.display("xx5") == "xx", "xx5 -> \(Pinyin.display("xx5"))")
        expect(Pinyin.display("2019") == "2019", "2019 -> \(Pinyin.display("2019"))")

        // ---------------------------------------------------------------
        print("8) Real CVDICT queries (dictionary.db)")
        // ---------------------------------------------------------------
        if let path = dbPath, FileManager.default.fileExists(atPath: path) {
            let database = DictionaryDatabase(path: path)
            let keys = database.words(maxLength: Segmenter.maxWordLength)
            expect(keys.count > 100_000, "word list loaded (got \(keys.count) keys)")
            expect(keys.contains("学习") && keys.contains("學習"),
                   "both Han columns are keys")

            let simplified = database.entries(matching: "学习")
            expect(!simplified.isEmpty, "exact lookup 学习 (got \(simplified.count) rows)")
            expect(Pinyin.display(simplified.first?.pinyin ?? "") == "xué xí",
                   "pinyin of 学习 renders as xué xí (got \(simplified.first?.pinyin ?? "-"))")
            expect(database.entries(matching: "學習").first?.id == simplified.first?.id,
                   "traditional spelling resolves to the same row")
            expect(database.entries(matching: "龘龘龘").isEmpty, "bogus word -> no rows")
            expect(!database.entries(withPrefix: "中华").isEmpty, "prefix scan 中华")

            let session = LookupSession.build(sourceText: "学习中国", database: database)
            expect(session.words.map(\.text) == ["学习", "中国"],
                   "full pipeline cards (got \(session.words.map(\.text)))")
            expect(session.words.allSatisfy { !$0.entries.isEmpty },
                   "every card of 学习中国 has exact matches")
            expect(session.words.first?.entries.first.map {
                Pinyin.display($0.pinyin) == "xué xí"
            } == true, "first card's meaning shows xué xí")

            let breakdown = session.words.first?.characters ?? []
            expect(breakdown.map(\.text) == ["学", "习"],
                   "per-character breakdown of 学习 (got \(breakdown.map(\.text)))")
            expect(breakdown.first?.entries.first?.traditional == "學"
                   && breakdown.last?.entries.first?.traditional == "習",
                   "traditional headwords on the first reading (got \(breakdown.map { $0.entries.first?.traditional ?? "-" }))")
            expect(breakdown.allSatisfy { !$0.entries.isEmpty },
                   "both characters resolve to pinyin entries")
            expect(breakdown.first?.entries.first.map {
                Pinyin.display($0.pinyin) == "xué"
            } == true, "first character's pinyin renders as xué")
        } else {
            print("  skip- dictionary.db not supplied — fixture-only run")
        }

        // ---------------------------------------------------------------
        print("9) Hán-Việt readings + frequent words (dictionary.db)")
        // ---------------------------------------------------------------
        if let path = dbPath, FileManager.default.fileExists(atPath: path) {
            // Both extras are precomputed into the entries table
            // (scripts/gen_sqlite.py): the app opens one database, so these
            // assertions go through DictionaryDatabase exactly like the UI.
            let database = DictionaryDatabase(path: path)

            // Entry-level: the headword's traditional characters zipped with
            // its pinyin syllables, one slot per character, all-or-nothing.
            let word = database.entries(matching: "学习").first
            expect(word?.hanviet == ["học", "tập"],
                   "学习 xue2 xi2 -> [học, tập] (got \(word?.hanviet ?? []))")
            expect(database.entries(matching: "学").first?.hanviet == ["học"],
                   "学 xue2 -> [học] (got \(database.entries(matching: "学").first?.hanviet ?? []))")

            // The tone picks the reading (中 zhong1 -> trung, zhong4 -> trúng).
            let zhong = database.entries(matching: "中")
            expect(zhong.contains { $0.hanviet == ["trung"] },
                   "中 zhong1 row carries [trung]")
            expect(zhong.contains { $0.hanviet == ["trúng"] },
                   "中 zhong4 row carries [trúng]")

            // Readings come from the traditional headword, so a simplified
            // spelling resolves through it too (龟 -> 龜 gui1 -> quy).
            expect(database.entries(matching: "龟").first?.hanviet == ["quy"],
                   "龟 gui1 -> [quy] via traditional 龜 (got \(database.entries(matching: "龟").first?.hanviet ?? []))")

            // 兛's pinyin is two syllables for one character — the syllable
            // count must refuse to guess.
            let mismatched = database.entries(matching: "兛")
            expect(!mismatched.isEmpty
                   && mismatched.allSatisfy { $0.hanviet.isEmpty },
                   "syllable-count mismatch -> no readings")

            let session = LookupSession.build(sourceText: "学习中国",
                                              database: database)
            let china = session.words.last?.entries.first
            expect(china?.hanviet == ["trung", "quốc"],
                   "中国 Zhong1 guo2 -> [trung, quốc] (got \(china?.hanviet ?? []))")

            // -----------------------------------------------------------
            print("10) Frequent words per character (dictionary.db)")
            // -----------------------------------------------------------
            let top = database.phrases(for: "学")
            expect(top.count == 10,
                   "学 carries a ten-word list (got \(top.count))")
            expect(top.first == "学生" && top.contains("学习"),
                   "学's list leads with 学生 and includes 学习 (got \(top))")
            expect(database.phrases(for: "学", limit: 3) == Array(top.prefix(3)),
                   "limit truncates the list (got \(database.phrases(for: "学", limit: 3)))")
            expect(database.phrases(for: "龘").isEmpty,
                   "a character with no listed words -> empty list")
            expect(database.phrases(for: "").isEmpty,
                   "empty character -> empty list")
            expect(top.allSatisfy { !database.entries(matching: $0).isEmpty },
                   "every listed word resolves, so each row can be shown")
            expect(top.allSatisfy { $0.count > 1 },
                   "the list holds multi-character words only")

            // The character breakdown carries the same list, pre-resolved.
            let characters = session.words.first?.characters ?? []
            expect(characters.first?.phrases.map(\.text) == top,
                   "学's box carries the same ten words (got \(characters.first?.phrases.map(\.text) ?? []))")
            expect(characters.first?.phrases.first?.entries.first != nil,
                   "listed words arrive pre-resolved (no lookup on tap)")
        } else {
            print("  skip- dictionary.db not supplied — readings/frequent-word run skipped")
        }

        // ---------------------------------------------------------------
        print("11) Traditional forms: header corner vs per-reading rows")
        // ---------------------------------------------------------------
        // `TraditionalForms` (LookupSession.swift) decides where a box puts
        // its traditional spellings: the one form the entries agree on rides
        // the header's trailing corner, forms that differ per reading ride
        // their own rows, and a spelling the header already shows is never
        // repeated.
        func entry(_ traditional: String, _ simplified: String) -> DictEntry {
            DictEntry(id: 0, traditional: traditional, simplified: simplified,
                      pinyin: "", definition: "", hanviet: [])
        }

        let agreeing = TraditionalForms(
            [entry("學", "学"), entry("學", "学")], shownAs: "学")
        expect(agreeing.shared == "學" && !agreeing.isPerReading,
               "entries agreeing on one form -> the header carries it (got \(agreeing.shared ?? "-"))")

        let disagreeing = TraditionalForms(
            [entry("發", "发"), entry("髮", "发")], shownAs: "发")
        expect(disagreeing.shared == nil && disagreeing.isPerReading,
               "entries disagreeing -> every row carries its own (got \(disagreeing.values))")

        let identical = TraditionalForms([entry("中", "中")], shownAs: "中")
        expect(identical.values.isEmpty && identical.shared == nil
               && !identical.isPerReading,
               "a form equal to the header's own text -> nothing shown")

        let typedTraditionally = TraditionalForms(
            [entry("學習", "学习")], shownAs: "學習")
        expect(typedTraditionally.values.isEmpty,
               "input already typed traditionally -> no duplicate (got \(typedTraditionally.values))")

        let noEntries = TraditionalForms([], shownAs: "发")
        expect(noEntries.values.isEmpty && noEntries.shared == nil,
               "no entries -> nothing shown")

        if let path = dbPath, FileManager.default.fileExists(atPath: path) {
            let database = DictionaryDatabase(path: path)

            let word = TraditionalForms(database.entries(matching: "学习"),
                                        shownAs: "学习")
            expect(word.shared == "學習" && !word.isPerReading,
                   "学习 -> 學習 at the header's corner (got \(word.shared ?? "-"))")

            let fa = TraditionalForms(database.entries(matching: "发"),
                                      shownAs: "发")
            expect(fa.shared == nil && fa.isPerReading
                   && Set(fa.values) == Set(["發", "髮"]),
                   "发 -> 發/髮 on their own rows (got \(fa.values))")

            let zhong = TraditionalForms(database.entries(matching: "中"),
                                         shownAs: "中")
            expect(zhong.values.isEmpty,
                   "中 -> its entries are spelled simplified already (got \(zhong.values))")

            let traditionalInput = TraditionalForms(
                database.entries(matching: "龜"), shownAs: "龜")
            expect(traditionalInput.values.isEmpty,
                   "龜 input resolves through 龟 with no duplicate (got \(traditionalInput.values))")
        } else {
            print("  skip- dictionary.db not supplied — real-data rule checks skipped")
        }

        if failures > 0 {
            print("SEGMENTER TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL SEGMENTER TESTS PASSED")
    }
}
