//
//  LookupSession.swift
//  hanviet
//
//  Everything the lookup screen needs, precomputed once on the background
//  queue: the input split into word cards, each card's exact matches, a
//  per-character reading list (the input character as header over one
//  pinyin + Hán-Việt + definition row per pronunciation), each character's
//  most frequent dictionary words, its structure (radical, stroke counts,
//  parts — see CharacterDataStore), the text's own pronunciation
//  (`LookupReadings` — what the history sheet records), already resolved, and
//  the rule that places a box's other-script spellings (`AlternateForms`).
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
///     at the header's trailing corner, and no reading row repeats it. A row
///     whose entry is spelled differently from that one form still carries
///     its own (see `showsOnRow`): 恒's first two entries are 恆/恒, but its
///     "variant of" entry is spelled 恒 in both scripts, so the header shows
///     恆 and that one row keeps 恒;
///   * **several forms** (发 → 發 vs 髮): `isPerReading` — each reading row
///     carries its own form, pushed to the box's trailing edge, because no
///     single form could stand for all of them;
///   * **nothing beyond the header's own text** (中 → 中, or an input already
///     typed in the target script): neither, so no spelling is shown twice.
nonisolated struct AlternateForms: Hashable, Sendable {
    /// The distinct other-script spellings on offer, in database order.
    let values: [String]

    /// The spelling the box's header already shows (the looked-up text) —
    /// `showsOnRow` keeps a row from repeating it when the header's corner
    /// carries nothing.
    private let shownAs: String

    /// - Parameters:
    ///   - entries: the box's entries, in database order.
    ///   - shownAs: the spelling the box's header already shows (the
    ///     looked-up text). A form equal to it is not a second spelling, so
    ///     it is dropped from `values` — but not from `showsOnRow`: when the
    ///     corner carries another form, the entry really is spelled this way
    ///     (恒 against the header's 恆).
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
        self.shownAs = shownAs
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

    /// Whether one entry's other-script spelling belongs on that entry's own
    /// reading row. The header's corner has room for exactly one form, so any
    /// spelling that is not the one shown there rides its row instead: the
    /// entries disagree (发 → 發 / 髮), or this entry alone differs from the
    /// form the header carries (恒 → 恆 in the header, 恒 on the "variant of"
    /// row). When the corner carries nothing, a form equal to the header's own
    /// text would only repeat it, so it stays hidden — 中 shows 中 nowhere.
    func showsOnRow(_ form: String) -> Bool {
        guard !form.isEmpty else { return false }
        if let shared { return form != shared }
        return form != shownAs
    }
}

/// One frequent word listed under a character box. Resolved up front like
/// everything else, so expanding the list is pure UI and never blocks.
nonisolated struct PhraseWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// The word spelled in `script` — the spelling the row leads with.
    let text: String
    /// The script `text` is written in: the owning character box's own script
    /// when that character names one (說 → 說話), else Simplified — a
    /// character spelled the same in both scripts (狗, 中) gives its list no
    /// script to inherit, so the list reads Simplified with the Traditional
    /// spelling as the alternate instead of following the session's fallback.
    let script: ChineseScript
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
    /// the frequency list has none. Each word carries the script it is
    /// spelled in (`PhraseWord.script`), which is this character's own when it
    /// names one and Simplified for a character written the same in both
    /// scripts.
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

/// How the looked-up text is pronounced: its pinyin and its Hán-Việt reading,
/// card by card (学习 → "xué xí" / "học tập", 学习汉字 → "xué xí hàn zì" /
/// "học tập hán tự"). One card contributes the reading of the first entry that
/// carries one — the row the results screen leads with — so a whole lookup
/// reads as a phrase and never mixes one card's pinyin with another's.
///
/// Nothing is looked up again to fill this in: it is derived while `build`
/// already holds every entry, and rides on the session so the history sheet can
/// record (and later show) the pronunciations of a lookup
/// (`LookupHistoryStore.record`). Empty halves are honest — a latin run has no
/// reading at all, and CVDICT has headwords with pinyin but no Hán-Việt
/// (学生 → "xué sheng").
nonisolated struct LookupReadings: Hashable, Sendable {
    /// Display pinyin, diacritics included ("xué xí"); "" when unknown.
    let pinyin: String
    /// Hán-Việt syllables, one run per card ("học tập"); "" when unknown.
    let hanviet: String

    /// "xué xí · học tập" — whichever halves the lookup has ("" when neither),
    /// the same order and separator the candidate sheet uses
    /// (`InputCandidate.readings`).
    var display: String {
        [pinyin, hanviet].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Reads the session's cards in order. A card with no entry, or with no
    /// readings on any entry, contributes nothing rather than a gap.
    static func derive(from words: [LookupWord]) -> LookupReadings {
        var pinyin: [String] = []
        var hanviet: [String] = []
        for word in words {
            guard let entry = word.entries.first(where: {
                !$0.pinyin.isEmpty || !$0.hanviet.isEmpty
            }) else { continue }
            if !entry.pinyin.isEmpty { pinyin.append(entry.pinyin) }
            if !entry.hanviet.isEmpty {
                hanviet.append(entry.hanviet.joined(separator: " "))
            }
        }
        return LookupReadings(pinyin: pinyin.joined(separator: " "),
                              hanviet: hanviet.joined(separator: " "))
    }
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
    /// The text's own pronunciation, card by card — what the history sheet
    /// records for this lookup (see `LookupReadings`).
    let readings: LookupReadings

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
        return LookupSession(sourceText: sourceText, target: target, words: words,
                             readings: LookupReadings.derive(from: words))
    }

    /// One box per han character of the segment, each resolved against both
    /// Han columns (latin runs stay one card without boxes — punctuation is
    /// already gone by the time we get here). Each character also gets its
    /// frequent-word list and its structure row, resolved here so the box can
    /// expand without touching a database. Logographic phrases are keyed by
    /// simplified internally; the displayed spelling follows the character's
    /// own script (not the box's fallback — see `PhraseWord.script`), which is
    /// derived per box so a mixed input's boxes can disagree.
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
            // The list's own script: the character's when it names one, else
            // Simplified. A character written the same in both scripts (狗,
            // 中) must not inherit the session's fallback here — its box
            // carries no 简/繁 pill, so a traditional word list would arrive
            // unannounced; 狗's list reads 猎狗 with 獵狗 as the alternate
            // whichever script the session fell back to.
            let phraseScript = ScriptDetector.classify(String(character)).script
                ?? .simplified
            let phrases = database.phrases(for: key).map { word -> PhraseWord in
                let wordEntries = database.entries(matching: word)
                return PhraseWord(
                    text: phraseScript == .traditional
                            ? (wordEntries.first?.traditional
                                ?? ScriptDetector.form(of: word, in: .traditional))
                            : word,
                    script: phraseScript,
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