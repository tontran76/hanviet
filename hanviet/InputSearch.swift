//
//  InputSearch.swift
//  hanviet
//
//  Typed pinyin / Hán-Việt → candidate headwords: the data side of the
//  candidate sheet. Everything here is Foundation-only and host-testable; the
//  SQL lives in DictionaryDatabase.candidates(matching:kind:).
//
//  A romanised query is normalised to the same key the build writes into
//  `entries.pinyin_key` / `entries.hanviet_key` (scripts/gen_sqlite.py's
//  `search_key` — keep the two in step): lowercase, no tone marks, no spaces,
//  no apostrophes. Pinyin additionally folds the ü spellings (nu:, nv, nǚ →
//  "nu") and drops tone digits, so xuexi / xué xí / xue2 xi2 are one key.
//  Hán-Việt keeps its v, which is a letter there (việt → "viet").
//
//  Why a list and not a match: a bare syllable is genuinely ambiguous — the
//  shipped dictionary has 194 single characters behind "yi", 101 behind "shi",
//  26 behind Hán-Việt "ma" — which is why typed romanisation opens a sheet of
//  candidates rather than a single result.
//

import Foundation

/// Which romanisation a typed query is matched against.
nonisolated enum InputKind: String, CaseIterable, Sendable, Identifiable {
    case pinyin
    case hanviet

    var id: String { rawValue }

    /// Section title in the candidate sheet.
    var label: String {
        switch self {
        case .pinyin: return "Pinyin"
        case .hanviet: return "Hán-Việt"
        }
    }

    /// The `entries` column holding this kind's search key.
    var keyColumn: String {
        switch self {
        case .pinyin: return "pinyin_key"
        case .hanviet: return "hanviet_key"
        }
    }
}

/// One headword offered for a typed pinyin / Hán-Việt query.
nonisolated struct InputCandidate: Identifiable, Hashable, Sendable {
    /// The `entries` row id.
    let id: Int64
    let simplified: String
    let traditional: String
    /// Display pinyin, diacritics included, straight from the database.
    let pinyin: String
    /// Hán-Việt syllables, one per character (empty when the entry has none).
    let hanviet: [String]
    let definition: String
    /// Which key matched — the sheet groups by it.
    let kind: InputKind

    /// The spelling to write into the text box and show in the sheet.
    func spelling(in script: ChineseScript) -> String {
        script == .traditional ? traditional : simplified
    }

    /// "xué xí · học tập" — whichever halves the entry has.
    var readings: String {
        var values = [pinyin]
        let syllables = hanviet.joined(separator: " ")
        if !syllables.isEmpty { values.append(syllables) }
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One Look up on romanised input: what was typed, the key it normalised to,
/// and the candidates each romanisation found. `Identifiable` so it can drive
/// the candidate sheet; sections are only listed when they have hits.
nonisolated struct InputCandidateRequest: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// The text as typed — the sheet's title, and what the empty state quotes.
    let query: String
    let pinyin: [InputCandidate]
    let hanviet: [InputCandidate]

    var isEmpty: Bool { pinyin.isEmpty && hanviet.isEmpty }

    /// The sections to show, in display order — only the kinds that matched.
    var sections: [(kind: InputKind, candidates: [InputCandidate])] {
        [(.pinyin, pinyin), (.hanviet, hanviet)].filter { !$0.1.isEmpty }
    }
}

/// Which romanisation a typed query can belong to, judged by the marks it
/// carries. `both` is the honest answer for unmarked input ("hai", "hoc tap")
/// and for the marks the two systems share (acute á, grave à) — there the sheet
/// lists both, since nothing in the text says which language was meant.
nonisolated enum Romanization: Sendable, Equatable {
    case pinyin
    case hanviet
    case both

    var kinds: [InputKind] {
        switch self {
        case .pinyin: return [.pinyin]
        case .hanviet: return [.hanviet]
        case .both: return [.pinyin, .hanviet]
        }
    }

    /// Compact label for logs and tests.
    var label: String {
        switch self {
        case .pinyin: return "pinyin"
        case .hanviet: return "hanviet"
        case .both: return "both"
        }
    }
}

/// Normalisation shared by the query and (mirrored at build time) the keys.
nonisolated enum InputSearch {
    /// Shortest query that is searched at all — one letter matches nearly the
    /// whole dictionary and is never useful.
    static let minimumLength = 2

    /// The key a typed query normalises to for `kind` — the same rule the build
    /// applies to `entries.pinyin_key` / `entries.hanviet_key`
    /// (scripts/gen_sqlite.py's `search_key`, which this must stay in step
    /// with): lowercase, every mark folded away (đ → d included, since Unicode
    /// decomposition leaves it alone) and only letters and digits kept. Pinyin
    /// additionally folds the ü spellings onto u (nu:, nv, nǚ → "nu") and drops
    /// tone digits; Hán-Việt keeps its v, a letter there (việt → "viet").
    /// Returns "" for a query that cannot name any key.
    static func key(for query: String, kind: InputKind) -> String {
        let prepared = query.lowercased().replacingOccurrences(of: "đ", with: "d")
        let folded = prepared.folding(options: [.diacriticInsensitive], locale: nil)
        var key = folded.filter { $0.isLetter || $0.isNumber }
        if kind == .pinyin {
            key = key.replacingOccurrences(of: "v", with: "u")
            key.removeAll(where: \.isNumber)
        }
        return key
    }

    /// Whether `query` is long enough to search for `kind`.
    static func isSearchable(_ query: String, kind: InputKind) -> Bool {
        key(for: query, kind: kind).count >= minimumLength
    }

    /// Which romanisation(s) a query can be, judged by its marks:
    ///
    ///   * **Hán-Việt only** — đ, ơ/ư (the horn), â/ê/ô (circumflex), ă (breve),
    ///     and the marks pinyin never uses: tilde (ã), hook above (ả), dot
    ///     below (ạ). "hải", "học", "đạo", "việt" are unambiguously Vietnamese.
    ///   * **Pinyin only** — macron (ā), diaeresis (ü), caron (ǎ ǐ ǒ ǔ ǚ), and
    ///     **tone digits**: "guan4li4" is pinyin, since Vietnamese is never
    ///     written with them. "nǚ", "hǎo", "xue2xi2" are unambiguously pinyin.
    ///   * **Both** — no marks at all ("hai", "hoc tap") or only the shared acute
    ///     and grave (xué). Both are then searched, because nothing in the text
    ///     decides it.
    ///
    /// A query carrying marks from both systems is nonsense; it stays `both`
    /// rather than silently dropping half of what was typed.
    static func romanization(for query: String) -> Romanization {
        var vietnamese = false
        var pinyin = false
        for scalar in query.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.value {
            case 0x0031...0x0035:       // tone digits: a pinyin convention
                pinyin = true
            case 0x0110, 0x0111,        // Đ đ — no canonical decomposition
                 0x031B,                // horn (ơ, ư)
                 0x0302, 0x0306,        // circumflex (â ê ô), breve (ă)
                 0x0303, 0x0309, 0x0323: // tilde (ã), hook above (ả), dot below (ạ)
                vietnamese = true
            case 0x0304,                // macron (ā)
                 0x0308,                // diaeresis (ü)
                 0x030C:                // caron (ǎ ǐ ǒ ǔ)
                pinyin = true
            default:
                continue
            }
        }
        if vietnamese && pinyin { return .both }
        if vietnamese { return .hanviet }
        if pinyin { return .pinyin }
        return .both
    }

    /// True when `query` carries any mark at all — one half of the switch
    /// between tone-preserving matching and the toneless "every variant" search.
    /// The test is "folding the marks away changes the text", so it catches
    /// precomposed (hải), decomposed (ha + U+0309 + i) and ü alike. Tone
    /// *digits* are the other half — see `isToned(_:kind:)`.
    static func isAccented(_ query: String) -> Bool {
        query.folding(options: [.diacriticInsensitive], locale: nil) != query
    }

    /// True when the query states tones: marks for either romanisation, or the
    /// pinyin tone digits (1–5) — Vietnamese is never written with digits, so
    /// `guan4li4` is a toned pinyin query even though it carries no diacritics.
    static func isToned(_ query: String, kind: InputKind) -> Bool {
        if isAccented(query) { return true }
        guard kind == .pinyin else { return false }
        return query.contains { character in
            guard let digit = character.wholeNumberValue else { return false }
            return (1...5).contains(digit)
        }
    }

    /// The tone-preserving key for a toned query: case-folded, separators
    /// stripped and **marks kept** — "hải" stays "hải", "học tập" becomes
    /// "họctập", and numbered pinyin is converted first ("guan4li4" →
    /// "guànlì"). The build keeps the same form on the other side by folding
    /// the stored reading's separators away at query time
    /// (DictionaryDatabase.tonedExpression).
    static func tonedKey(for query: String, kind: InputKind) -> String {
        let marked = kind == .pinyin ? numberedToDiacritics(query) : query
        return marked.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// "guan4li4" → "guànlì", "lv4" → "lǜ", "gui3" → "guǐ", "ma5" → "ma".
    /// A tone digit closes the syllable it follows and moves onto that
    /// syllable's vowel; 0 and 5 (neutral tone) leave it unmarked. Separators
    /// close a syllable without a tone, and `v` / `u:` become ü so the result
    /// matches the dictionary's own spelling.
    static func numberedToDiacritics(_ text: String) -> String {
        // Fold the ü spellings first: "nu:3" must become one syllable ("nü3"),
        // not "nu" + a stray separator + an empty syllable.
        let normalized = text.lowercased().replacingOccurrences(of: "u:", with: "ü")
        var result = ""
        var syllable = ""
        for character in normalized {
            if let digit = character.wholeNumberValue {
                if (0...5).contains(digit) {
                    result += marked(syllable, tone: digit == 0 || digit == 5 ? nil : digit)
                    syllable = ""
                }
            } else if character.isLetter {
                syllable.append(character)
            } else {
                result += marked(syllable, tone: nil)
                syllable = ""
            }
        }
        return result + marked(syllable, tone: nil)
    }

    /// One syllable with the tone mark on the vowel pinyin orthography puts it
    /// on: a, else e, else o, else the last of i/u/ü (which covers both iu → iú
    /// and ui → uǐ).
    private static func marked(_ syllable: String, tone: Int?) -> String {
        var letters = Array(syllable.replacingOccurrences(of: "u:", with: "ü")
                                      .replacingOccurrences(of: "v", with: "ü"))
        guard let tone, (1...4).contains(tone) else { return String(letters) }
        let index = letters.firstIndex { $0 == "a" }
            ?? letters.firstIndex { $0 == "e" }
            ?? letters.firstIndex { $0 == "o" }
            ?? letters.lastIndex { "iuü".contains($0) }
        guard let target = index, let markedForms = toneMarks[letters[target]] else {
            return String(letters)
        }
        letters[target] = markedForms[tone - 1]
        return String(letters)
    }

    /// Tone 1 (macron) … tone 4 (grave), per vowel.
    private static let toneMarks: [Character: [Character]] = [
        "a": ["ā", "á", "ǎ", "à"],
        "e": ["ē", "é", "ě", "è"],
        "i": ["ī", "í", "ǐ", "ì"],
        "o": ["ō", "ó", "ǒ", "ò"],
        "u": ["ū", "ú", "ǔ", "ù"],
        "ü": ["ǖ", "ǘ", "ǚ", "ǜ"],
    ]
}
