//
//  segmenter_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift,
//  hanviet/DictionaryDatabase.swift and hanviet/LookupSession.swift
//  unchanged and verifies segmentation, the rule that
//  places a box's other-script spellings (AlternateForms) and — when
//  dictionary.db is present — real CVDICT queries: the precomputed
//  display-form pinyin, the Hán-Việt readings and the frequent-word lists
//  that same table carries.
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
        // Positional arg: [1] character_data.db — optional, like the
        // dictionary: without it the session simply carries no structure.
        let characterDataPath: String? = (arguments.indices.contains(1)
            && !arguments[1].isEmpty) ? arguments[1] : nil
        let characterData = characterDataPath.map(CharacterDataStore.init(path:))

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
        print("7) Real CVDICT queries (dictionary.db)")
        // ---------------------------------------------------------------
        if let path = dbPath, FileManager.default.fileExists(atPath: path) {
            let database = DictionaryDatabase(path: path)
            let keys = database.words(maxLength: Segmenter.maxWordLength)
            expect(keys.count > 100_000, "word list loaded (got \(keys.count) keys)")
            expect(keys.contains("学习") && keys.contains("學習"),
                   "both Han columns are keys")

            let simplified = database.entries(matching: "学习")
            expect(!simplified.isEmpty, "exact lookup 学习 (got \(simplified.count) rows)")
            // The pinyin column is pre-converted to display form at build
            // time (scripts/gen_sqlite.py), so the UI shows it verbatim.
            expect(simplified.first?.pinyin == "xué xí",
                   "pinyin of 学习 is xué xí (got \(simplified.first?.pinyin ?? "-"))")
            expect(database.entries(matching: "學習").first?.id == simplified.first?.id,
                   "traditional spelling resolves to the same row")
            expect(database.entries(matching: "龘龘龘").isEmpty, "bogus word -> no rows")
            expect(!database.entries(withPrefix: "中华").isEmpty, "prefix scan 中华")

            let session = LookupSession.build(sourceText: "学习中国",
                                              target: .simplified,
                                              database: database,
                                              characterData: characterData)
            expect(session.words.map(\.text) == ["学习", "中国"],
                   "full pipeline cards (got \(session.words.map(\.text)))")
            expect(session.words.allSatisfy { !$0.entries.isEmpty },
                   "every card of 学习中国 has exact matches")
            expect(session.words.first?.entries.first?.pinyin == "xué xí",
                   "first card's meaning shows xué xí")

            let breakdown = session.words.first?.characters ?? []
            expect(breakdown.map(\.text) == ["学", "习"],
                   "per-character breakdown of 学习 (got \(breakdown.map(\.text)))")
            expect(breakdown.first?.entries.first?.traditional == "學"
                   && breakdown.last?.entries.first?.traditional == "習",
                   "traditional headwords on the first reading (got \(breakdown.map { $0.entries.first?.traditional ?? "-" }))")
            expect(breakdown.allSatisfy { !$0.entries.isEmpty },
                   "both characters resolve to pinyin entries")
            expect(breakdown.first?.entries.first?.pinyin == "xué",
                   "first character's pinyin is xué")
        } else {
            print("  skip- dictionary.db not supplied — fixture-only run")
        }

        // ---------------------------------------------------------------
        print("8) Hán-Việt readings + frequent words (dictionary.db)")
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
                                              target: .simplified,
                                              database: database,
                                              characterData: characterData)
            let china = session.words.last?.entries.first
            expect(china?.hanviet == ["trung", "quốc"],
                   "中国 Zhong1 guo2 -> [trung, quốc] (got \(china?.hanviet ?? []))")

            // -----------------------------------------------------------
            print("9) Frequent words per character (dictionary.db)")
            // -----------------------------------------------------------
            let top = database.phrases(for: "学")
            expect(top.count == 50,
                   "学 carries a fifty-word list (got \(top.count))")
            expect(top.first == "学生" && top.contains("学习"),
                   "学's list leads with 学生 and includes 学习 (got \(top))")
            expect(database.phrases(for: "学", limit: 3) == Array(top.prefix(3)),
                   "limit truncates the list (got \(database.phrases(for: "学", limit: 3)))")
            expect(database.phrases(for: "学", limit: 100) == top,
                   "a limit past the stored list returns the whole list")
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
                   "学's box carries the same fifty words (got \(characters.first?.phrases.map(\.text).count ?? 0))")
            expect(characters.first?.phrases.first?.entries.first != nil,
                   "listed words arrive pre-resolved (no lookup on tap)")
            expect(characters.first?.phrases.allSatisfy { $0.script == .simplified } == true,
                   "学 is decisively Simplified, so its words render in Simplified")

            // A character spelled the same in both scripts (狗, 中) names no
            // script of its own, so its list reads in Simplified with the
            // Traditional spelling as the alternate — even when the session's
            // fallback is Traditional. Its box carries no 简/繁 pill, so a
            // traditional list would arrive unannounced.
            let traditionalSession = LookupSession.build(sourceText: "狗",
                                                          target: .traditional,
                                                          database: database,
                                                          characterData: characterData)
            let dog = traditionalSession.words.first?.characters.first
            let dogPhrases = dog?.phrases ?? []
            expect(dog?.script == .traditional,
                   "the 狗 box itself still falls back to the session target (got \(dog?.script ?? .simplified))")
            expect(dogPhrases.allSatisfy { $0.script == .simplified },
                   "狗's frequent words read in Simplified anyway (got \(Set(dogPhrases.map(\.script))))")
            let huntingDog = dogPhrases.first { $0.text == "猎狗" }
            expect(huntingDog != nil,
                   "猎狗 is in 狗's list (got \(dogPhrases.prefix(6).map(\.text)))")
            expect(huntingDog?.entries.first?.traditional == "獵狗",
                   "its entry supplies 獵狗 as the alternate the row shows")

            let zhongSession = LookupSession.build(sourceText: "中",
                                                   target: .traditional,
                                                   database: database,
                                                   characterData: characterData)
            let zhongPhrases = zhongSession.words.first?.characters.first?.phrases ?? []
            expect(zhongPhrases.allSatisfy { $0.script == .simplified }
                   && zhongPhrases.contains { $0.text == "中国" },
                   "中's list leads with 中国 even in a traditional session (got \(zhongPhrases.prefix(3).map(\.text)))")

            let shuo = LookupSession.build(sourceText: "說",
                                           target: .traditional,
                                           database: database,
                                           characterData: characterData)
            expect(shuo.words.first?.characters.first?.phrases
                        .allSatisfy { $0.script == .traditional } == true,
                   "a traditional-only character keeps a traditional word list")

            // -----------------------------------------------------------
            print("9b) Per-box script: mixed input labels each box itself")
            // -----------------------------------------------------------
            // 学發 mixes the scripts; the segmenter splits it into single
            // character cards (neither spelling is a dictionary key), and
            // each card/box derives its own script from its own text —
            // which is what the results screen's 简/繁 pills read.
            let mixed = LookupSession.build(sourceText: "学發",
                                            target: .simplified,
                                            database: database,
                                              characterData: characterData)
            expect(mixed.words.map(\.text) == ["学", "發"],
                   "学發 splits into two cards (got \(mixed.words.map(\.text)))")
            expect(mixed.words.map(\.script) == [.simplified, .traditional],
                   "each card carries its own script (got \(mixed.words.map(\.script)))")
            expect(mixed.words.allSatisfy { !$0.entries.isEmpty },
                   "both mixed cards resolve exact matches")

            // Script-neutral text keeps the session's target, per box.
            let neutral = LookupSession.build(sourceText: "中文",
                                              target: .traditional,
                                              database: database,
                                              characterData: characterData)
            expect(neutral.words.first?.script == .traditional,
                   "中 falls back to the session target")

            // A traditional-target session still labels its own cards
            // traditional, and the simplified word resolves as an alternate.
            let traditional = LookupSession.build(sourceText: "學習",
                                                  target: .traditional,
                                                  database: database,
                                              characterData: characterData)
            expect(traditional.words.first?.script == .traditional,
                   "學習 stays traditional")
            expect(traditional.words.first?.characters.first?.script == .traditional,
                   "學's character box is traditional")

            // -----------------------------------------------------------
            print("9c) Character structure rides on the character box")
            // -----------------------------------------------------------
            // Resolved in `build` like the entries and the word lists, so the
            // box and the stroke-order sheet never touch a database.
            if characterData != nil {
                let hao = LookupSession.build(sourceText: "好",
                                              target: .simplified,
                                              database: database,
                                              characterData: characterData)
                let structure = hao.words.first?.characters.first?.structure
                expect(structure?.radical == "女",
                       "好's box carries radical 女 (got \(structure?.radical ?? "-"))")
                expect(structure?.radicalHanviet == "nữ",
                       "the radical's Hán-Việt reading is resolved (got \(structure?.radicalHanviet ?? "-"))")
                expect(structure?.parts.map(\.glyph).joined() == "女子",
                       "好's parts are 女子 (got \(structure?.parts.map(\.glyph).joined() ?? "-"))")
                expect(structure?.totalStrokes == 6, "好 is six strokes")
            } else {
                print("  skip- character_data.db not supplied — structure run skipped")
            }
            // -----------------------------------------------------------
            print("9d) The session carries the text's readings (history)")
            // -----------------------------------------------------------
            // `LookupReadings` rides on the session so the history sheet can
            // record what the lookup already resolved: one reading per card,
            // in card order, with no second dictionary pass.
            let xuexi = LookupSession.build(sourceText: "学习",
                                            target: .simplified,
                                            database: database,
                                            characterData: characterData)
            expect(xuexi.readings.pinyin == "xué xí"
                   && xuexi.readings.hanviet == "học tập",
                   "学习's readings ride on the session (got \(xuexi.readings.display))")
            expect(xuexi.readings.display == "xué xí · học tập",
                   "the display form joins pinyin and Hán-Việt like the candidate sheet")

            let phrase = LookupSession.build(sourceText: "学习中国",
                                             target: .simplified,
                                             database: database,
                                             characterData: characterData)
            expect(phrase.readings.pinyin == "xué xí Zhōng guó"
                   && phrase.readings.hanviet == "học tập trung quốc",
                   "a two-card lookup reads as one phrase (got \(phrase.readings.display))")

            // CVDICT has headwords with pinyin but no complete Hán-Việt
            // reading; the session says so instead of inventing one.
            let pinyinOnly = LookupSession.build(sourceText: "學生",
                                                 target: .traditional,
                                                 database: database,
                                                 characterData: characterData)
            expect(pinyinOnly.readings.pinyin == "xué sheng"
                   && pinyinOnly.readings.hanviet.isEmpty
                   && pinyinOnly.readings.display == "xué sheng",
                   "a headword without a Hán-Việt reading keeps the pinyin alone (got \(pinyinOnly.readings.display))")

        } else {
            print("  skip- dictionary.db not supplied — readings/frequent-word run skipped")
        }

        // ---------------------------------------------------------------
        print("10) Other-script forms: header corner vs per-reading rows")
        // ---------------------------------------------------------------
        // `AlternateForms` (LookupSession.swift) decides where a box puts its
        // spellings in the *other* script, relative to the session target:
        // the one form the entries agree on rides the header's trailing
        // corner, forms that differ per reading ride their own rows, and a
        // spelling the header already shows is never repeated.
        func entry(_ traditional: String, _ simplified: String) -> DictEntry {
            DictEntry(id: 0, traditional: traditional, simplified: simplified,
                      pinyin: "", definition: "", hanviet: [])
        }

        let agreeing = AlternateForms(
            [entry("學", "学"), entry("學", "学")], shownAs: "学",
            target: .simplified)
        expect(agreeing.shared == "學" && !agreeing.isPerReading,
               "entries agreeing on one form -> the header carries it (got \(agreeing.shared ?? "-"))")
        expect(!agreeing.showsOnRow("學"),
               "the form the header carries is never repeated on a row")

        let disagreeing = AlternateForms(
            [entry("發", "发"), entry("髮", "发")], shownAs: "发",
            target: .simplified)
        expect(disagreeing.shared == nil && disagreeing.isPerReading,
               "entries disagreeing -> every row carries its own (got \(disagreeing.values))")
        expect(disagreeing.showsOnRow("發") && disagreeing.showsOnRow("髮"),
               "every disagreeing form rides its own row")
        expect(!disagreeing.showsOnRow("发"),
               "a form equal to the header's own text stays hidden")

        // 恒: two entries are 恆/恒, the third — the "biến thể" (variant of)
        // entry — is spelled 恒 in both scripts. The header's corner carries
        // 恆, and only that one row carries its own 恒: exactly the spelling
        // a simplified box would otherwise never show.
        let variantRow = AlternateForms(
            [entry("恆", "恒"), entry("恆", "恒"), entry("恒", "恒")],
            shownAs: "恒", target: .simplified)
        expect(variantRow.shared == "恆" && !variantRow.isPerReading,
               "恒 -> 恆 at the header's corner (got \(variantRow.values))")
        expect(!variantRow.showsOnRow("恆"),
               "the row spelled like the header's corner repeats nothing")
        expect(variantRow.showsOnRow("恒"),
               "the variant entry's own 恒 rides its row even though it matches the header text")

        let identical = AlternateForms([entry("中", "中")], shownAs: "中",
                                       target: .simplified)
        expect(identical.values.isEmpty && identical.shared == nil
               && !identical.isPerReading,
               "a form equal to the header's own text -> nothing shown")
        expect(!identical.showsOnRow("中"),
               "中 shows 中 nowhere, not even on a row")

        let typedTraditionally = AlternateForms(
            [entry("學習", "学习")], shownAs: "學習", target: .simplified)
        expect(typedTraditionally.values.isEmpty,
               "input already typed traditionally -> no duplicate (got \(typedTraditionally.values))")
        expect(!typedTraditionally.showsOnRow("學習"),
               "a form equal to the header's own text stays off the row")

        let noEntries = AlternateForms([], shownAs: "发", target: .simplified)
        expect(noEntries.values.isEmpty && noEntries.shared == nil,
               "no entries -> nothing shown")

        // Traditional target: the *simplified* spelling is the alternate, so
        // two traditional headwords that share one simplified form collapse
        // to the single form the header can carry.
        let tradTarget = AlternateForms([entry("學", "学")], shownAs: "學",
                                        target: .traditional)
        expect(tradTarget.shared == "学",
               "traditional target -> 學 offers 学 (got \(tradTarget.shared ?? "-"))")

        let tradTargetShared = AlternateForms(
            [entry("發", "发"), entry("髮", "发")], shownAs: "發",
            target: .traditional)
        expect(tradTargetShared.shared == "发" && !tradTargetShared.isPerReading,
               "traditional target -> 發/髮 share one simplified form 发 (got \(tradTargetShared.values))")

        // Distinct simplified forms stay per-reading, exactly as the
        // traditional forms do in simplified mode.
        let tradTargetPerReading = AlternateForms(
            [entry("著", "着"), entry("鬍", "胡")], shownAs: "著",
            target: .traditional)
        expect(tradTargetPerReading.shared == nil
               && tradTargetPerReading.isPerReading,
               "traditional target -> distinct simplified forms stay per-reading (got \(tradTargetPerReading.values))")

        if let path = dbPath, FileManager.default.fileExists(atPath: path) {
            let database = DictionaryDatabase(path: path)

            let word = AlternateForms(database.entries(matching: "学习"),
                                      shownAs: "学习", target: .simplified)
            expect(word.shared == "學習" && !word.isPerReading,
                   "学习 -> 學習 at the header's corner (got \(word.shared ?? "-"))")

            let fa = AlternateForms(database.entries(matching: "发"),
                                    shownAs: "发", target: .simplified)
            expect(fa.shared == nil && fa.isPerReading
                   && Set(fa.values) == Set(["發", "髮"]),
                   "发 -> 發/髮 on their own rows (got \(fa.values))")
            expect(fa.showsOnRow("發") && fa.showsOnRow("髮")
                   && !fa.showsOnRow("发"),
                   "发's rows carry 發/髮 and never repeat the header text")

            // The row that cannot show its traditional spelling anywhere else:
            // 恒's "variant of" entry is 恒 in both scripts while the header's
            // corner carries 恆, so its row is the only place 恒 can appear.
            let heng = AlternateForms(database.entries(matching: "恒"),
                                      shownAs: "恒", target: .simplified)
            expect(heng.shared == "恆" && !heng.isPerReading
                   && !heng.showsOnRow("恆") && heng.showsOnRow("恒"),
                   "恒 -> 恆 at the corner, 恒 on the variant entry's own row (got \(heng.values))")

            let zhong = AlternateForms(database.entries(matching: "中"),
                                       shownAs: "中", target: .simplified)
            expect(zhong.values.isEmpty && !zhong.showsOnRow("中"),
                   "中 -> its entries are spelled simplified already (got \(zhong.values))")

            let traditionalInput = AlternateForms(
                database.entries(matching: "龜"), shownAs: "龜",
                target: .simplified)
            expect(traditionalInput.values.isEmpty,
                   "龜 input resolves through 龟 with no duplicate (got \(traditionalInput.values))")

            let traditionalTarget = AlternateForms(
                database.entries(matching: "學習"), shownAs: "學習",
                target: .traditional)
            expect(traditionalTarget.shared == "学习",
                   "學習 -> 学习 at the header's corner (got \(traditionalTarget.shared ?? "-"))")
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
