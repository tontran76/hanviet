//
//  LookupSession.swift
//  hanviet
//
//  Everything the lookup screen needs, precomputed once on the background
//  queue: the input split into word cards, each card's exact matches, and a
//  per-character reading list (simplified/traditional header over one
//  pinyin + definition row per pronunciation).
//

import Foundation

/// One han character of a card, with every CVDICT entry for that character.
nonisolated struct WordCharacter: Identifiable, Hashable, Sendable {
    let id = UUID()
    /// Simplified spelling — the form in the input, or the dictionary's own
    /// spelling when the entry exists.
    let simplified: String
    /// Traditional counterpart; empty only when the character has no entry
    /// at all (so no known traditional form to show).
    let traditional: String
    /// One row per pronunciation, in DB order; empty = no entry at all.
    let entries: [DictEntry]
}

/// One card of the lookup screen: a segmented piece of the input plus its
/// dictionary hits.
nonisolated struct LookupWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    let text: String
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
    let words: [LookupWord]

    /// Segments `sourceText` and resolves every card. BLOCKS on SQLite and
    /// NLTokenizer — run it off the main actor (RecognitionModel's serial
    /// background queue).
    static func build(sourceText: String, database: DictionaryDatabase) -> LookupSession {
        let keys = database.words(maxLength: Segmenter.maxWordLength)
        let segments = Segmenter(words: keys).segment(sourceText)
        let words = segments.map { segment in
            LookupWord(
                text: segment.text,
                isKnown: segment.isKnown,
                entries: database.entries(matching: segment.text),
                characters: characters(of: segment.text, database: database))
        }
        return LookupSession(sourceText: sourceText, words: words)
    }

    /// One box per han character of the segment, each resolved against both
    /// Han columns (latin runs stay one card without boxes — punctuation is
    /// already gone by the time we get here).
    private static func characters(of text: String,
                                   database: DictionaryDatabase) -> [WordCharacter] {
        text.compactMap { character -> WordCharacter? in
            guard Segmenter.isHan(character) else { return nil }
            let entries = database.entries(matching: String(character))
            return WordCharacter(
                simplified: entries.first?.simplified ?? String(character),
                traditional: entries.first?.traditional ?? "",
                entries: entries)
        }
    }
}