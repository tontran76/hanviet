//
//  LookupSession.swift
//  hanviet
//
//  Everything the lookup screen needs, precomputed once on the background
//  queue: the input split into word cards, each card's exact matches, a
//  per-character reading list (the input character as header over one
//  pinyin + Hán-Việt + definition row per pronunciation), each character's
//  most frequent dictionary words, its structure (radical, stroke counts,
//  parts — see CharacterDataStore), already resolved, and the rule that
//  places a box's other-script spellings (`AlternateForms`).
//

import Foundation

/// Where a box's *other-script* spellings go — the rule the results screen
/// lays its headers and its reading rows out by. "Other script" is relative to
/// the box's own script (see `LookupWord.script` / `WordCharacter.script`): a
/// simplified box shows the traditional spellings as alternates (学习 → 學習),
/// a traditional box the simplified ones (學習 → 学习). A mixed input (学發)
/// therefore renders each box in its own script, and the badge next to the
/// header says which. It lives here rather than in the view because it is a
/// statement about the `entries`, not about SwiftUI.
///
/// One character can map to several forms in the other script (发 reads 發
/// in its fa1 row and 髮 in its fa4 row; 790 of CVDICT's 10,995 single
/// characters do), while a box has exactly one header line. So the entry
/// list decides:
///
///   * **one form** (学习 → 學習, 学 → 學): `shared` — the box shows it once,
///     at the header's trailing corner, and no reading row repeats it;
///   * **several forms** (发 → 發 vs 髮): `isPerReading` — each reading row
///     carries its own form, pushed to the box's trailing edge, because no
///     single form could stand for all of them;
///   * **nothing beyond the header's own text** (中 → 中, or an input already
///     typed in the target script): neither, so no spelling is shown twice.
nonisolated struct AlternateForms: Hashable, Sendable {
    /// The distinct other-script spellings on offer, in database order.
    let values: [String]

    /// - Parameters:
    ///   - entries: the box's entries, in database order.
    ///   - shownAs: the spelling the box's header already shows (the
    ///     looked-up text). A form equal to it is not a second spelling, so
    ///     it is dropped.
    ///   - target: the script the session is working in — the *other* script's
    ///     spelling is the alternate this box offers.
    init(_ entries: [DictEntry], shownAs: String, target: ChineseScript) {
        var seen: Set<String> = []
        var values: [String] = []
        for entry in entries {
            let form = target == .traditional ? entry.simplified
                                              : entry.traditional
            guard !form.isEmpty, form != shownAs else { continue }
            if seen.insert(form).inserted {
                values.append(form)
            }
        }
        self.values = values
    }

    /// The one form every entry agrees on: the header's trailing corner.
    var shared: String? {
        values.count == 1 ? values[0] : nil
    }

    /// `true` when the entries disagree, so every reading row carries its own
    /// form instead of the header carrying one for all of them.
    var isPerReading: Bool {
        values.count > 1
    }
}

/// One frequent word listed under a character box. Resolved up front like
/// everything else, so expanding the list is pure UI and never blocks.
nonisolated struct PhraseWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// The word spelled in the owning box's script (see `WordCharacter.script`).
    let text: String
    /// Exact matches (`DictionaryDatabase.entries(matching:)`), DB order.
    let entries: [DictEntry]
}

/// One han character of a card, with every CVDICT entry for that character.
nonisolated struct WordCharacter: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// The character exactly as it appeared in the input — the header's
    /// animation box draws this spelling. The other script's form is not a
    /// per-character property (one character can map to several forms in the
    /// other script), so it lives on each reading row instead, where every
    /// entry carries its own counterpart spelling.
    let text: String
    /// The script this box renders in: the one `text` is decisively written
    /// in, or the session's target when it names none (中, or a latin run).
    /// Precomputed in `build`, like everything else on this type.
    let script: ChineseScript
    /// One row per pronunciation, in DB order; empty = no entry at all.
    let entries: [DictEntry]
    /// This character's most frequent CVDICT words, most frequent first — the
    /// list the box expands (up to 50, see scripts/gen_sqlite.py). Empty when
    /// the frequency list has none.
    let phrases: [PhraseWord]
    /// The character's radical, stroke counts and parts, resolved up front
    /// like everything else (nil when character_data.db has no row for it).
    /// Deliberately position-free: which parts the character has, never where
    /// they sit.
    let structure: CharacterStructure?
}

/// One card of the lookup screen: a segmented piece of the input plus its
/// dictionary hits.
nonisolated struct LookupWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    let text: String
    /// The script this card renders in — its own decisive one, else the
    /// session's target (see `WordCharacter.script`). Cards of a mixed input
    /// (学發) can legitimately disagree, which is what the per-box script
    /// badges on the results screen show.
    let script: ChineseScript
    /// `false` when the segmenter could not match `text` against CVDICT —
    /// the card is then badged "no entry".
    let isKnown: Bool
    /// Exact matches (`DictionaryDatabase.entries(matching:)`), in DB order.
    let entries: [DictEntry]
    /// Reading breakdown: one box per han character of `text` (empty for a
    /// pure latin/digit segment).
    let characters: [WordCharacter]
}

/// A completed lookup: the source text and its cards, in original order.
nonisolated struct LookupSession: Identifiable, Hashable, Sendable {
    let id = UUID()
    let sourceText: String
    /// The session's base script — what `RecognitionModel` derived from the
    /// whole input. Only a *fallback* now: every card carries its own script
    /// (its own decisive one, else this), so this mainly picks the
    /// `NLTokenizer` language for segmentation and the rendering of
    /// script-neutral text.
    let target: ChineseScript
    let words: [LookupWord]

    /// Segments `sourceText` and resolves every card. BLOCKS on SQLite and
    /// NLTokenizer — run it off the main actor (RecognitionModel's serial
    /// background queue).
    ///
    /// `characterData` is optional so the host tests (and any caller that only
    /// needs the dictionary) can skip the second database; without it every
    /// `WordCharacter.structure` is nil and the boxes simply show no radical
    /// or part line.
    static func build(sourceText: String,
                      target: ChineseScript,
                      database: DictionaryDatabase,
                      characterData: CharacterDataStore? = nil) -> LookupSession {
        let keys = database.words(maxLength: Segmenter.maxWordLength)
        let segments = Segmenter(words: keys, script: target).segment(sourceText)
        let words = segments.map { segment in
            LookupWord(
                text: segment.text,
                script: ScriptDetector.derivedScript(for: segment.text,
                                                     fallback: target),
                isKnown: segment.isKnown,
                entries: database.entries(matching: segment.text),
                characters: characters(of: segment.text,
                                       target: target,
                                       database: database,
                                       characterData: characterData))
        }
        return LookupSession(sourceText: sourceText, target: target, words: words)
    }

    /// One box per han character of the segment, each resolved against both
    /// Han columns (latin runs stay one card without boxes — punctuation is
    /// already gone by the time we get here). Each character also gets its
    /// frequent-word list and its structure row, resolved here so the box can
    /// expand without touching a database. Logographic phrases are keyed by
    /// simplified internally; the displayed spelling follows the character
    /// box's own script, which is derived per box (a mixed input's boxes can
    /// disagree).
    private static func characters(of text: String,
                                   target: ChineseScript,
                                   database: DictionaryDatabase,
                                   characterData: CharacterDataStore?) -> [WordCharacter] {
        text.compactMap { character -> WordCharacter? in
            guard Segmenter.isHan(character) else { return nil }
            let entries = database.entries(matching: String(character))
            // The lists are keyed by the simplified spelling (a traditional
            // input character resolves through its entry's `simplified`);
            // fall back to the input character when nothing matched at all.
            let key = entries.first?.simplified ?? String(character)
            let script = ScriptDetector.derivedScript(for: String(character),
                                                      fallback: target)
            let phrases = database.phrases(for: key).map { word -> PhraseWord in
                let wordEntries = database.entries(matching: word)
                return PhraseWord(text: script == .traditional
                                        ? (wordEntries.first?.traditional
                                            ?? ScriptDetector.form(of: word, in: .traditional))
                                        : word,
                                  entries: wordEntries)
            }
            return WordCharacter(text: String(character),
                                 script: script,
                                 entries: entries,
                                 phrases: phrases,
                                 structure: characterData?.structure(
                                     for: String(character)))
        }
    }
}