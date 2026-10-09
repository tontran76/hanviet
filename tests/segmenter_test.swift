//
//  segmenter_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/Segmenter.swift, hanviet/Pinyin.swift,
//  hanviet/DictionaryDatabase.swift and hanviet/LookupSession.swift
//  unchanged and verifies segmentation, tone-mark conversion and — when
//  dictionary.db is present — real CVDICT queries.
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
        let dbPath = CommandLine.arguments.dropFirst().first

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

        if failures > 0 {
            print("SEGMENTER TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL SEGMENTER TESTS PASSED")
    }
}
