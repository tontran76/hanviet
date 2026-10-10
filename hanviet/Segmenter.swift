//
//  Segmenter.swift
//  hanviet
//
//  Splits the (max 8 character) input text into dictionary-word cards.
//
//  Strategy — NLTokenizer boundaries, dictionary repair (the hybrid):
//    1. Whitespace is dropped; the text is split into maximal runs of
//       CJK ideographs / other characters / punctuation-and-symbols.
//       Punctuation runs never become cards; a non-han run (latin, digits)
//       stays one card.
//    2. Each CJK run is tokenized with NaturalLanguage's NLTokenizer, whose
//       language follows the session's script (`zh-Hans` for simplified,
//       `zh-Hant` for traditional), supplying plausible word boundaries.
//    3. Every token is *repaired* against the CVDICT key set: an exact hit
//       becomes one card; otherwise forward maximum matching inside the
//       token splits it into the longest dictionary words available, with
//       leftover characters kept as single-character cards (flagged unknown)
//       so the cards still account for every han character of the input.
//
//  NLTokenizer is Apple black-box, which is why the tokenizer stage can be
//  switched off (`useTokenizer = false`): the repair stage alone then
//  degenerates into plain forward maximum matching. Both paths are
//  host-testable via scripts/segmenter_test.sh.
//  Pure Foundation + NaturalLanguage — no UI types, host-compilable.
//

import Foundation
import NaturalLanguage

/// One card of the segmented input, in original order.
nonisolated struct WordSegment: Hashable, Sendable {
    let text: String
    /// `true` when `text` is itself a CVDICT key — the lookup screen uses
    /// this to badge segments that need prefix suggestions instead.
    let isKnown: Bool
}

nonisolated struct Segmenter: Sendable {
    /// CVDICT keys (both Han columns), capped at `maxWordLength` characters —
    /// see `DictionaryDatabase.words(maxLength:)`.
    let words: Set<String>

    /// Longest string the matcher ever tries. The input itself is capped at
    /// `RecognitionModel.maxInputCharacters` (8), so 8 is also the deepest
    /// window the matcher can ever need.
    static let maxWordLength = 8

    /// Script the input is written in — selects the `NLTokenizer` language
    /// (`zh-Hans` vs `zh-Hant`). Defaults to simplified so the existing
    /// fixtures keep working.
    var script: ChineseScript = .simplified

    /// Set to false to fall back to pure forward maximum matching (A/B for
    /// the tokenizer's contribution).
    var useTokenizer = true

    func segment(_ text: String) -> [WordSegment] {
        let cleaned = String(text.filter { !$0.isWhitespace && !$0.isNewline })
        guard !cleaned.isEmpty else { return [] }

        var segments: [WordSegment] = []
        for run in Self.runs(of: cleaned) {
            switch run {
            case .ignored:
                continue  // punctuation / symbols — never become cards
            case .plain(let value):
                // Latin / digits: the whole run is one card (CVDICT does hold
                // entries like "OK"; anything else shows up as unknown).
                segments.append(WordSegment(text: value, isKnown: words.contains(value)))
            case .han(let value):
                segments.append(contentsOf: segmentHanRun(value))
            }
        }
        return segments
    }

    // MARK: - Stage 1: run splitting

    private enum Run {
        case han(String)    // CJK ideographs
        case plain(String)  // letters, digits, anything else kept
        case ignored        // punctuation, symbols
    }

    /// Splits into maximal runs of the three scalar classes.
    private static func runs(of text: String) -> [Run] {
        var runs: [Run] = []
        var current: [Character] = []
        var currentClass: Int?

        func flush() {
            guard !current.isEmpty, let klass = currentClass else { return }
            let value = String(current)
            switch klass {
            case 0: runs.append(.han(value))
            case 2: runs.append(.ignored)
            default: runs.append(.plain(value))
            }
            current.removeAll(keepingCapacity: false)
        }

        for character in text {
            let klass = scalarClass(of: character)
            if klass == currentClass, klass != 2 {
                current.append(character)
                continue
            }
            flush()
            if klass == 2 {
                // Ignored scalars never merge into a neighbouring run.
                runs.append(.ignored)
                currentClass = nil
            } else {
                currentClass = klass
                current.append(character)
            }
        }
        flush()
        return runs
    }

    /// True for CJK ideographs — the only characters that get their own box
    /// in the lookup screen's per-character breakdown.
    static func isHan(_ character: Character) -> Bool {
        scalarClass(of: character) == 0
    }

    /// 0 = CJK ideograph, 2 = punctuation/symbol (dropped), 1 = anything else.
    private static func scalarClass(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x3400...0x4DBF,   // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0x20000...0x2FA1F: // Extensions B..F + compatibility supplement
            return 0
        case 0x00B7,            // "·" name separator
             0x2010...0x201F,   // dashes and quotes
             0x3000...0x303F,   // CJK symbols and punctuation (、。《》…)
             0xFF01...0xFF0F,   // fullwidth punctuation block
             0xFF1A...0xFF20,
             0xFF3B...0xFF40,
             0xFF5B...0xFF65:
            return 2
        default:
            let category = scalar.properties.generalCategory
            return Self.droppedCategories.contains(category) ? 2 : 1
        }
    }

    private static let droppedCategories: Set<Unicode.GeneralCategory> = [
        .connectorPunctuation, .dashPunctuation, .openPunctuation,
        .closePunctuation, .initialPunctuation, .finalPunctuation,
        .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol,
        .otherSymbol,
    ]

    // MARK: - Stage 2: tokenizer boundaries

    /// One CJK run: exact-hit fast path, else tokenize, else repair whole run.
    private func segmentHanRun(_ run: String) -> [WordSegment] {
        if words.contains(run) { return [WordSegment(text: run, isKnown: true)] }
        let ranges = tokenRanges(in: run)
        guard !ranges.isEmpty else { return repair(run) }

        var segments: [WordSegment] = []
        var cursor = run.startIndex
        for range in ranges where range.lowerBound >= cursor && range.upperBound <= run.endIndex {
            if range.lowerBound > cursor {
                segments.append(contentsOf: repair(String(run[cursor..<range.lowerBound])))
            }
            segments.append(contentsOf: repair(String(run[range])))
            cursor = range.upperBound
        }
        if cursor < run.endIndex {
            segments.append(contentsOf: repair(String(run[cursor...])))
        }
        return segments
    }

    private func tokenRanges(in run: String) -> [Range<String.Index>] {
        guard useTokenizer else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(script.tokenizerLanguage)
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: run.startIndex..<run.endIndex) { range, _ in
            ranges.append(range)
            return true
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }

    // MARK: - Stage 3: dictionary repair

    /// Forward maximum matching inside one token: the longest dictionary
    /// word first, single characters (flagged with their own lookup status)
    /// as the fallback.
    private func repair(_ token: String) -> [WordSegment] {
        guard !token.isEmpty else { return [] }
        if words.contains(token) { return [WordSegment(text: token, isKnown: true)] }

        var segments: [WordSegment] = []
        var index = token.startIndex
        while index < token.endIndex {
            let remaining = token.distance(from: index, to: token.endIndex)
            let longest = min(Self.maxWordLength, remaining)
            var advanced = false
            if longest >= 2 {
                for length in stride(from: longest, through: 2, by: -1) {
                    let end = token.index(index, offsetBy: length)
                    let candidate = String(token[index..<end])
                    if words.contains(candidate) {
                        segments.append(WordSegment(text: candidate, isKnown: true))
                        index = end
                        advanced = true
                        break
                    }
                }
            }
            if !advanced {
                let end = token.index(after: index)
                let single = String(token[index..<end])
                segments.append(WordSegment(text: single, isKnown: words.contains(single)))
                index = end
            }
        }
        return segments
    }
}
