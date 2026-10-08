//
//  LookupSession.swift
//  hanviet
//
//  Everything the lookup screen needs, precomputed once on the background
//  queue: the input split into word cards, each card's exact matches, and
//  prefix suggestions for cards that have no exact entry.
//

import Foundation

/// One card of the lookup screen: a segmented piece of the input plus its
/// dictionary hits.
nonisolated struct LookupWord: Identifiable, Hashable, Sendable {
    let id = UUID()
    let text: String
    /// `false` when the segmenter could not match `text` against CVDICT —
    /// the card is then badged "no exact entry".
    let isKnown: Bool
    /// Exact matches (`DictionaryDatabase.entries(matching:)`), in DB order.
    let entries: [DictEntry]
    /// Fallback for `entries.isEmpty`: shorter prefixes that do exist, then
    /// entries *starting with* the segment. Empty when there is nothing to
    /// suggest.
    let suggestions: [DictEntry]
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
                suggestions: suggestions(for: segment.text, database: database))
        }
        return LookupSession(sourceText: sourceText, words: words)
    }

    /// When a segment has no exact entry, offer:
    ///   1. exact matches on its *shorter* prefixes (longest first) — the
    ///      segment usually just continues a real word;
    ///   2. otherwise entries that *begin with* the whole segment.
    private static func suggestions(for text: String, database: DictionaryDatabase) -> [DictEntry] {
        let characters = Array(text)
        guard characters.count >= 2 else { return [] }
        for length in stride(from: characters.count - 1, through: 1, by: -1) {
            let prefix = String(characters.prefix(length))
            let hits = database.entries(matching: prefix)
            if !hits.isEmpty { return Array(hits.prefix(8)) }
        }
        return Array(database.entries(withPrefix: text, limit: 8))
    }
}