//
//  segmenter_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift, hanviet/Pinyin.swift,
//  hanviet/DictionaryDatabase.swift, hanviet/HanVietStore.swift and
//  hanviet/LookupSession.swift unchanged and verifies segmentation,
//  tone-mark conversion and — when dictionary.db / hanviet.db are present —
//  real CVDICT queries and Hán-Việt readings.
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
        // Positional args: [0] dictionary.db, [1] hanviet.db — either may
        // be an empty string (missing database).
        let arguments = Array(CommandLine.arguments.dropFirst())
        let dbPath: String? = (arguments.indices.contains(0)
            && !arguments[0].isEmpty) ? arguments[0] : nil
        let hanvietPath: String? = (arguments.indices.contains(1)
            && !arguments[1].isEmpty) ? arguments[1] : nil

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
            let database = DictionaryDatabase(path: path, hanvietPath: hanvietPath)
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
        print("9) Hán-Việt readings (hanviet.db)")
        // ---------------------------------------------------------------
        if let hanvietPath, FileManager.default.fileExists(atPath: hanvietPath) {
            let hanViet = HanVietStore(path: hanvietPath)

            // Store-level: exact rows, wildcard rows, normalization.
            expect(hanViet.readings(for: "學", pinyin: "xue2") == ["học"],
                   "學 xue2 -> [học] (wildcard)")
            expect(hanViet.readings(for: "習", pinyin: "xi2") == ["tập"],
                   "習 xi2 -> [tập] (wildcard)")
            expect(hanViet.readings(for: "習", pinyin: "Xi2") == ["tập"],
                   "pinyin normalized before lookup (got \(hanViet.readings(for: "習", pinyin: "Xi2")))")
            expect(hanViet.readings(for: "中", pinyin: "zhong1") == ["trung"],
                   "中 zhong1 -> [trung]")
            expect(hanViet.readings(for: "中", pinyin: "zhong4") == ["trúng"],
                   "中 zhong4 -> [trúng] (tone decides the reading)")
            expect(hanViet.readings(for: "一", pinyin: "yi1") == ["nhất"],
                   "一 yi1 -> [nhất] (wildcard)")
            expect(hanViet.readings(for: "好", pinyin: "hao3") == ["hảo"],
                   "好 hao3 -> [hảo] (exact row)")
            expect(hanViet.readings(for: "龟", pinyin: "gui1").isEmpty,
                   "simplified-only key -> no reading")
            expect(HanVietStore.normalize("le5") == "le"
                   && HanVietStore.normalize("Zhong1") == "zhong1"
                   && HanVietStore.normalize("nu:3") == "nu:3",
                   "normalize: lowercase + neutral-tone digit stripped")

            // Entry-level: DictEntry.hanviet filled by DictionaryDatabase.
            if let path = dbPath, FileManager.default.fileExists(atPath: path) {
                let database = DictionaryDatabase(path: path,
                                                  hanvietPath: hanvietPath)
                let word = database.entries(matching: "学习").first
                expect(word?.hanviet == ["học", "tập"],
                       "word 學習 xue2 xi2 -> [học, tập] (got \(word?.hanviet ?? []))")
                expect(database.entries(matching: "学").first?.hanviet == ["học"],
                       "single 學 xue2 -> [học] (got \(database.entries(matching: "学").first?.hanviet ?? []))")

                let zhong = database.entries(matching: "中")
                expect(zhong.contains { $0.hanviet == ["trung"] },
                       "中 zhong1 row carries [trung]")
                expect(zhong.contains { $0.hanviet == ["trúng"] },
                       "中 zhong4 row carries [trúng]")

                // 兛's pinyin is two syllables for one character — the
                // syllable count must refuse to guess.
                let mismatched = database.entries(matching: "兛")
                expect(!mismatched.isEmpty
                       && mismatched.allSatisfy { $0.hanviet.isEmpty },
                       "syllable-count mismatch -> no readings")

                let session = LookupSession.build(sourceText: "学习中国",
                                                  database: database)
                let china = session.words.last?.entries.first
                expect(china?.hanviet == ["trung", "quốc"],
                       "word 中國 Zhong1 guo2 -> [trung, quốc] (got \(china?.hanviet ?? []))")

                let withoutHanViet = DictionaryDatabase(path: path)
                expect(withoutHanViet.entries(matching: "学习").first?
                        .hanviet.isEmpty ?? false,
                       "hanviet.db optional -> empty readings, pinyin alone")
            } else {
                print("  skip- dictionary.db not supplied — store-only run")
            }
        } else {
            print("  skip- hanviet.db not supplied (scripts/fetch_hanviet.sh)")
        }

        if failures > 0 {
            print("SEGMENTER TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL SEGMENTER TESTS PASSED")
    }
}
