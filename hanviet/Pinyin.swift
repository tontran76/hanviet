//
//  Pinyin.swift
//  hanviet
//
//  Converts CVDICT's number-tone pinyin ("xue2 xi2", "nu:4") into the
//  diacritic form shown in the dictionary UI ("xué xǐ", "nǜ"). Pure string
//  manipulation, no platform frameworks — host-tested by
//  scripts/segmenter_test.sh exactly as the app compiles it.
//

import Foundation

nonisolated enum Pinyin {
    /// "yi1 ge5 - tian1" -> "yī ge - tiān".
    ///
    /// Syllable tone rules (standard pinyin orthography):
    ///   * `a` carries the mark if present, else `e`, else the `o` of `ou`,
    ///     else the *last* vowel of the syllable;
    ///   * tone 5 (or no digit) leaves the vowels untouched;
    ///   * `u:` / `v` spell ü — CVDICT uses `u:` (e.g. `nu:4`).
    /// Anything that is not a letter+digit syllable (commas, hyphens, plain
    /// latin like "AA") passes through with its digits stripped.
    static func display(_ numeric: String) -> String {
        numeric.split(separator: " ", omittingEmptySubsequences: true)
            .map(displaySyllable)
            .joined(separator: " ")
    }

    private static func displaySyllable(_ token: Substring) -> String {
        var syllable = String(token)

        // Trailing digits are tone numbers (1-4 marked, 0/5 unmarked). A token
        // with no letters at all ("2019", ",") is not a syllable — keep it as is.
        guard syllable.contains(where: { $0.isLetter }) else { return syllable }
        var tone = 0
        while syllable.count > 1,
              let last = syllable.last,
              let digit = last.wholeNumberValue {
            tone = digit
            syllable.removeLast()
        }

        // u: and v are both spellings of ü in CVDICT/CC-CEDICT.
        if syllable.contains("u:") || syllable.contains("v") {
            syllable = syllable.replacingOccurrences(of: "u:", with: "ü")
                .replacingOccurrences(of: "v", with: "ü")
        }

        guard tone >= 1, tone <= 4,
              let markIndex = toneMarkIndex(in: syllable),
              let marked = applyTone(syllable, at: markIndex, tone: tone) else {
            return syllable
        }
        return marked
    }

    /// Index (in `Character`s) of the vowel that takes the tone mark.
    private static func toneMarkIndex(in syllable: String) -> String.Index? {
        let characters = Array(syllable)
        func firstIndex(of candidates: Set<Character>) -> Int? {
            characters.firstIndex { candidates.contains($0) }
        }
        func offset(_ intIndex: Int) -> String.Index {
            syllable.index(syllable.startIndex, offsetBy: intIndex)
        }
        if let index = firstIndex(of: ["a"]) { return offset(index) }
        if let index = firstIndex(of: ["e"]) { return offset(index) }
        // "ou": the o is marked (ou -> ǒu, never óu).
        if let o = characters.firstIndex(of: "o"),
           o + 1 < characters.count, characters[o + 1] == "u" {
            return offset(o)
        }
        // Otherwise the last vowel of i / u / ü (when both i and u are present
        // the later one wins — gui -> guì, liu -> liú).
        if let index = characters.lastIndex(where: { "iuü".contains($0) }) {
            return offset(index)
        }
        // A lone o with no i/u/ü around it (yo -> yō).
        if let o = characters.firstIndex(of: "o") { return offset(o) }
        return nil
    }

    private static func applyTone(_ syllable: String, at index: String.Index, tone: Int) -> String? {
        // tone 1..4 -> columns 0..3 of each marked-vowel row.
        let rows: [Character: [Character]] = [
            "a": ["ā", "á", "ǎ", "à"],
            "e": ["ē", "é", "ě", "è"],
            "o": ["ō", "ó", "ǒ", "ò"],
            "i": ["ī", "í", "ǐ", "ì"],
            "u": ["ū", "ú", "ǔ", "ù"],
            "ü": ["ǖ", "ǘ", "ǚ", "ǜ"],
        ]
        let character = syllable[index]
        guard let row = rows[character], (1...4).contains(tone) else { return nil }
        var result = syllable
        result.replaceSubrange(index...index, with: String(row[tone - 1]))
        return result
    }
}

private extension String {
    /// Character at `offset` from the start (small strings only).
    func index(atOffset offset: Int) -> String.Index {
        index(startIndex, offsetBy: offset)
    }
}
