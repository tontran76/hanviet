//
//  ScriptDetector.swift
//  hanviet
//
//  Which script a piece of text is written in — simplified, traditional, both
//  (mixed, e.g. 學發), neither (a non-Chinese token like an emoji or Cyrillic)
//  — or whether it is romanised input (pinyin / Hán-Việt: `xuexi`, `hoc tap`),
//  which Look up turns into a sheet of candidate headwords (InputSearch).
//  Text spelled identically in both scripts (你好) is `ambiguous`.
//
//  The app ships ONE recognition model that reads both scripts (see
//  RecognitionModel), so there is no script switch to drive anymore: the text
//  itself decides how a lookup is rendered. `RecognitionModel.lookup()` derives
//  the session's target script from the input with `derivedScript(for:fallback:)`
//  (decisive script wins; neutral/mixed/empty falls back to the last decisive
//  one), and `LookupSession` reuses the same rule per word card, so each box on
//  the results screen carries its own script. `isLookupable` gates the Look up
//  button (`.empty` and `.invalid` cannot be looked up) and `form(of:in:)` is
//  used as a display fallback.
//
//  Classification is per character, with Foundation's `CFStringTransform`
//  ("Traditional-Simplified" / "Simplified-Traditional") telling the three
//  cases apart:
//    * a simplified-only character (发) transforms to traditional (發) but is
//      unchanged by the simplified pass;
//    * a traditional-only character (發) is the mirror image;
//    * a character that is identical in both scripts (中, 人) is left alone by
//      both passes.
//  Whitespace and punctuation are ignored (the Segmenter drops them too); ASCII
//  letters spell romanised input (pinyin or Hán-Việt, tone digits allowed), and
//  any other non-Han token — Cyrillic, kana, symbols, emoji — makes the input
//  invalid. Mixing scripts in one input is fine: with one model reading both,
//  drawing 学 then 發 is a normal flow, and the results screen labels each box
//  with its own script. Han mixed with Latin ("学xi") is not a query at all and
//  stays invalid.
//
//  Pure Foundation — no UI types, host-compilable, exercised by
//  scripts/script_detector_test.sh.
//

import Foundation
import NaturalLanguage

/// The two Chinese scripts the app recognizes and looks up.
/// `Codable` so history entries (`LookupHistory`) can persist the script a
/// word was looked up in.
nonisolated enum ChineseScript: String, CaseIterable, Sendable, Identifiable, Codable {
    case simplified
    case traditional

    var id: String { rawValue }

    /// Human-readable name for the Simplified/Traditional switch.
    var label: String {
        switch self {
        case .simplified: return "Simplified"
        case .traditional: return "Traditional"
        }
    }

    /// The `NLTokenizer` language used to segment text written in this script.
    var tokenizerLanguage: NLLanguage {
        switch self {
        case .simplified: return .simplifiedChinese
        case .traditional: return .traditionalChinese
        }
    }
}

/// Why an input cannot be looked up (see `InputScript.invalid`).
nonisolated enum InputScriptProblem: Equatable, Sendable {
    /// A token that is not a Han character — a latin letter, digit, emoji…
    case nonChinese

    /// One-line explanation for the input box's hint.
    var message: String {
        switch self {
        case .nonChinese:
            return "Only Chinese characters, pinyin or Hán-Việt can be looked up"
        }
    }
}

/// What a piece of typed/pasted text is, script-wise.
nonisolated enum InputScript: Equatable, Sendable {
    /// No Han characters at all (empty, whitespace or punctuation only).
    case empty
    /// Every Han character is simplified (at least one is simplified-only).
    case simplified
    /// Every Han character is traditional (at least one is traditional-only).
    case traditional
    /// Only characters that are spelled the same in both scripts (你好, 中):
    /// valid, but they don't say which script the input is in.
    case ambiguous
    /// Both scripts appear in the input (學發). Valid — one model reads both —
    /// but, like `.ambiguous`, it names no single script.
    case mixed
    /// Latin letters: pinyin or Hán-Việt (`xuexi`, `xué xí`, `xue2xi2`,
    /// `hoc tap`). Valid input, but it names no script — Look up opens the
    /// candidate sheet instead of the dictionary results (see InputSearch).
    case romanized
    /// A non-Chinese token — the Look up button stays off.
    case invalid(InputScriptProblem)

    /// The script this text is decisively written in, or nil when the input is
    /// ambiguous, mixed, romanised, empty or invalid.
    var script: ChineseScript? {
        switch self {
        case .simplified: return .simplified
        case .traditional: return .traditional
        default: return nil
        }
    }

    /// True while the input cannot be looked up (empty/invalid).
    var isInvalid: Bool {
        if case .invalid = self { return true }
        return false
    }

    /// True when the input is romanised — pinyin or Hán-Việt — rather than Han.
    var isRomanized: Bool {
        if case .romanized = self { return true }
        return false
    }

    /// True when the input is worth looking up: not empty and not invalid.
    var isLookupable: Bool {
        self != .empty && !isInvalid
    }

    /// The validation problem behind an `.invalid` input, if any.
    var problem: InputScriptProblem? {
        if case .invalid(let problem) = self { return problem }
        return nil
    }
}

nonisolated enum ScriptDetector {
    /// How one Han character relates to the two scripts.
    private enum CharacterScript {
        /// Simplified-only: the traditional pass changes it (发 -> 發).
        case simplifiedOnly
        /// Traditional-only: the simplified pass changes it (發 -> 发).
        case traditionalOnly
        /// Spelled the same in both scripts (中, 人).
        case common
    }

    /// Punctuation the detector ignores — same intent as the Segmenter, which
    /// never turns punctuation into a card. Symbols are deliberately *not*
    /// ignored: an emoji or a currency sign is a non-Chinese token.
    private static let ignorableCategories: Set<Unicode.GeneralCategory> = [
        .connectorPunctuation, .dashPunctuation, .openPunctuation,
        .closePunctuation, .initialPunctuation, .finalPunctuation,
        .otherPunctuation,
    ]

    /// Classifies `text` (see `InputScript`). Cheap enough to run on every
    /// keystroke for the 8-character input cap.
    static func classify(_ text: String) -> InputScript {
        var sawSimplifiedOnly = false
        var sawTraditionalOnly = false
        var sawHan = false
        var sawLetter = false
        var sawDigit = false

        for character in text {
            if character.isWhitespace || character.isNewline { continue }
            guard Segmenter.isHan(character) else {
                if isRomanizedCharacter(character) {
                    if character.isLetter { sawLetter = true } else { sawDigit = true }
                    continue
                }
                let category = character.unicodeScalars.first?
                    .properties.generalCategory ?? .unassigned
                if ignorableCategories.contains(category) { continue }
                return .invalid(.nonChinese)
            }
            sawHan = true
            switch characterScript(character) {
            case .simplifiedOnly: sawSimplifiedOnly = true
            case .traditionalOnly: sawTraditionalOnly = true
            case .common: break
            }
        }

        if sawHan {
            // Han mixed with Latin is a typo, not a query: "学xi" is neither a
            // word to look up nor a pinyin string to search.
            if sawLetter || sawDigit { return .invalid(.nonChinese) }
            // Mixed is not an error: one model reads both scripts, so drawing
            // 学 then 發 (or pasting a cross-script quote) is a normal input.
            if sawSimplifiedOnly && sawTraditionalOnly { return .mixed }
            if sawTraditionalOnly { return .traditional }
            if sawSimplifiedOnly { return .simplified }
            return .ambiguous
        }
        // Latin letters only: pinyin or Hán-Việt. Digits alone (a stray "123")
        // stay invalid — they name nothing to search for.
        if sawLetter { return .romanized }
        if sawDigit { return .invalid(.nonChinese) }
        return .empty
    }

    /// Characters that can spell a romanised query: ASCII letters and digits
    /// (pinyin and Hán-Việt written plainly, tone digits included), plus the
    /// Latin letters that carry the marks a user may type — xué xí, việt, đạo.
    /// Separators (spaces, the apostrophe in Xi'an) are skipped earlier as
    /// whitespace/punctuation, and any other script's letter (Cyrillic, kana…)
    /// falls through to `.invalid`.
    private static func isRomanizedCharacter(_ character: Character) -> Bool {
        if character.isASCII { return character.isLetter || character.isNumber }
        return character.unicodeScalars.allSatisfy(isLatinScalar)
    }

    /// The code-point ranges a romanised query may use: ASCII, Latin-1
    /// Supplement + Latin Extended-A/B (é, ü, đ, ư…) and Latin Extended
    /// Additional (the Vietnamese ạ ả ấ … block), with combining marks allowed
    /// because a keyboard or paste may hand us decomposed text.
    private static func isLatinScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0041...0x005A, 0x0061...0x007A, 0x0030...0x0039,
             0x00C0...0x024F, 0x0300...0x036F, 0x1E00...0x1EFF:
            return true
        default:
            return false
        }
    }

    /// The script to segment and render `text` in: the script the text is
    /// decisively written in, or `fallback` when it names none (neutral 你好,
    /// mixed 學發, or empty). The single place the session-level default is
    /// applied — `RecognitionModel.lookup()` keeps the fallback sticky (last
    /// decisive script) so an ambiguous input doesn't flip the results screen
    /// back to simplified between lookups.
    static func derivedScript(for text: String, fallback: ChineseScript) -> ChineseScript {
        classify(text).script ?? fallback
    }

    /// Classifies one Han character against the two scripts.
    private static func characterScript(_ character: Character) -> CharacterScript {
        let text = String(character)
        let simplified = text.applyingTransform(
            StringTransform("Traditional-Simplified"), reverse: false) ?? text
        let traditional = text.applyingTransform(
            StringTransform("Simplified-Traditional"), reverse: false) ?? text
        if simplified == text && traditional == text { return .common }
        if simplified == text { return .simplifiedOnly }
        if traditional == text { return .traditionalOnly }
        // Neither pass round-trips: treat as common so it never blocks input.
        return .common
    }

    /// Whole-string conversion used for display fallbacks (a stroke-popup
    /// subtitle, an entry with no counterpart) — never to derive a headword,
    /// since one simplified character can map to several traditional forms
    /// (`DictEntry.traditional` on each entry stays the authority).
    static func form(of text: String, in script: ChineseScript) -> String {
        let transform = script == .traditional ? "Simplified-Traditional"
                                               : "Traditional-Simplified"
        return text.applyingTransform(StringTransform(transform), reverse: false) ?? text
    }
}
