//
//  ScriptDetector.swift
//  hanviet
//
//  Which script a piece of text is written in — simplified, traditional, both
//  (ambiguous, e.g. 你好) or neither (a mixture like 学發, or a non-Chinese
//  token like "abc"/"123"/an emoji).
//
//  The app ships one recognition model per script (see RecognitionModel), and
//  the input box is freely editable, so the typed/pasted text is classified to
//  decide which script it is. `RecognitionModel.textFieldDidChange(_:)` runs
//  this on every edit that the user makes *to the text box* — typing, pasting,
//  clearing — and locks the Simplified/Traditional switch to what it finds;
//  an empty box (`.empty`) is the only state in which the switch may be moved
//  by hand. A recognized character does NOT go through it: that edit is an
//  output of the model, so letting it move the switch could only fight the
//  user. `isLookupable` gates the Look up button (`.empty` and `.invalid`
//  cannot be looked up) and `form(of:in:)` is used by `LookupSession` as a
//  display fallback.
//
//  Classification is per character, with Foundation's `CFStringTransform`
//  ("Traditional-Simplified" / "Simplified-Traditional") telling the three
//  cases apart:
//    * a simplified-only character (发) transforms to traditional (發) but is
//      unchanged by the simplified pass;
//    * a traditional-only character (發) is the mirror image;
//    * a character that is identical in both scripts (中, 人) is left alone by
//      both passes.
//  Whitespace and punctuation are ignored (the Segmenter drops them too); any
//  other non-Han token — latin, digits, symbols, emoji — makes the input
//  invalid.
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
    /// Both scripts appear inside one input (学發).
    case mixed

    /// One-line explanation for the input box's hint.
    var message: String {
        switch self {
        case .nonChinese: return "Only Chinese characters can be looked up"
        case .mixed: return "Input mixes simplified and traditional characters"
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
    /// valid whichever mode is selected.
    case ambiguous
    /// Mixed scripts, or a non-Chinese token — the Look up button stays off.
    case invalid(InputScriptProblem)

    /// The script this text is decisively written in, or nil when the input is
    /// ambiguous, empty or invalid.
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

    /// True when the input is worth looking up: not empty and not invalid. The
    /// selected mode does not enter into it — the mode is locked to the input's
    /// script, so a valid input is always in the active mode.
    var isLookupable: Bool {
        self != .empty && !isInvalid
    }

    /// True when the input locks the Simplified/Traditional switch. Any
    /// non-empty input does: its script has been detected, and the mode is
    /// pinned to it so the two scripts can never be mixed.
    var locksMode: Bool {
        self != .empty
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

        for character in text {
            if character.isWhitespace || character.isNewline { continue }
            guard Segmenter.isHan(character) else {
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

        if sawSimplifiedOnly && sawTraditionalOnly { return .invalid(.mixed) }
        if sawTraditionalOnly { return .traditional }
        if sawSimplifiedOnly { return .simplified }
        return sawHan ? .ambiguous : .empty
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
