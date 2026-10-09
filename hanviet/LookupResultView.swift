//
//  LookupResultView.swift
//  hanviet
//
//  Layer 1 — dictionary results screen, presented as a full-screen cover
//  when the user taps "Look up".
//
//  Layout (the agreed flow):
//    * Top: horizontally scrolling word cards — one per segmented piece of
//      the input, badged with its match count (or "no entry"). Tapping a
//      card only changes the selection: every card's results were resolved
//      up front in LookupSession.build, so switching is instant. The whole
//      section (cards and divider) is skipped when the input segments into
//      a single word — there would be nothing to switch between.
//    * Below: everything as identical "meanings boxes" — a header line
//      with the looked-up text, then one row per reading: the pinyin, the
//      Hán-Việt reading and the definition. Traditional spellings are laid
//      out by `TraditionalForms`: the single form the entries agree on
//      (学习 → 學習) rides the header's trailing corner and never repeats
//      itself on a row, while forms that differ per reading (发 → 發 in its
//      fa1 row, 髮 in its fa4 row) stay on those rows, pushed to the box's
//      trailing edge. First the selected word's own entries, then (under a
//      "Characters" header) one box per character of the word. A
//      one-character word *is* its own character box, so for those the
//      meanings list and the header are skipped entirely.
//    * Single Han character boxes replace the header's text with one
//      stroke-order animation box (hanziwriter-swift) drawing the input
//      character itself. Exactly one box: a simplified character can map
//      to 2–5 traditional forms (790 of 10,995 in CVDICT), so a second
//      "traditional" box could only ever show one arbitrary variant — the
//      header's corner or the reading rows carry them instead, by the rule
//      above. A character box also lists that character's most frequent
//      dictionary words — the top few visible, the rest revealed by tapping
//      the box (the animation square keeps its own tap) — so compounds can
//      be explored without typing them. Focus drives the boxes,
//      exclusively and one at a time:
//      tapping a box focuses it and starts its looping animation (orange
//      strokes over a gray outline, with an orange ring), tapping it
//      again — or anything else taking focus, like another box or a word
//      card — stops it. Stroke geometry comes from the bundled
//      stroke_data.db, so animation needs no network.
//
//  The input is capped at 8 characters (RecognitionModel.maxInputCharacters),
//  which keeps the card row from ever overwhelming the screen.
//

import SwiftUI
import HanziWriter
import UIKit
import WebKit

struct LookupResultView: View {
    let session: LookupSession

    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: LookupWord.ID?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // One segmented word means one card: the row and its
                // divider would only push the results down.
                if session.words.count > 1 {
                    wordCards
                    Divider()
                }
                matchArea
            }
            .navigationTitle(session.sourceText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark.circle")
                    }
                    .accessibilityLabel("Close results")
                }
            }
        }
        .onAppear { revalidateSelection() }
        .onChange(of: session.id) { _, _ in revalidateSelection() }
    }

    /// Auto-selects the first card when nothing is selected, or when the
    /// session was swapped underneath the view (the full-screen cover can
    /// be reused across rapid lookups, leaving a stale selection id).
    private func revalidateSelection() {
        if selectedID == nil || !session.words.contains(where: { $0.id == selectedID }) {
            selectedID = session.words.first?.id
        }
    }

    // MARK: - Sections

    private var selectedWord: LookupWord? {
        session.words.first { $0.id == selectedID } ?? session.words.first
    }

    private var wordCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(session.words) { word in
                    Button {
                        selectedID = word.id
                    } label: {
                        card(for: word, isSelected: word.id == selectedID)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(word.text), \(cardBadge(word))")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
    }

    private func card(for word: LookupWord, isSelected: Bool) -> some View {
        VStack(spacing: 4) {
            Text(word.text)
                .font(.system(size: 26, weight: .semibold))
                .lineLimit(1)
            Text(cardBadge(word))
                .font(.caption2)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .foregroundStyle(.primary)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14)
                                 : Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color(.separator),
                              lineWidth: isSelected ? 2 : 1)
        )
    }

    private func cardBadge(_ word: LookupWord) -> String {
        guard !word.entries.isEmpty else { return "no entry" }
        return word.entries.count == 1 ? "1 meaning" : "\(word.entries.count) meanings"
    }

    private var matchArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let word = selectedWord {
                    // A one-character word *is* its own character box: skip
                    // the duplicate meanings box and the section header.
                    let singleCharacter = isSingleCharacter(word)

                    if !singleCharacter {
                        if word.entries.isEmpty {
                            emptyState(word)
                        } else {
                            HanBox(text: word.text, entries: word.entries)
                        }

                        if !word.characters.isEmpty {
                            Text("Characters")
                                .font(.headline)
                                .padding(.top, 4)
                        }
                    }

                    CharacterBoxList(characters: word.characters)
                } else {
                    ContentUnavailableView(
                        "Nothing to look up",
                        systemImage: "text.magnifyingglass",
                        description: Text("Draw or type characters, then tap Look up."))
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func isSingleCharacter(_ word: LookupWord) -> Bool {
        word.characters.count == 1
    }

    private func emptyState(_ word: LookupWord) -> some View {
        ContentUnavailableView {
            Label("No exact entry", systemImage: "questionmark.circle")
        } description: {
            Text("CVDICT has nothing for “\(word.text)”.")
        }
    }
}

/// The per-character breakdown — one `HanBox` per character, and the owner
/// of the exclusive focus that drives stroke animation. Tapping the
/// animation box focuses it and starts its animation; tapping it again,
/// or any other box taking focus (or a word card, which swaps the
/// character list out), clears focus and the running animation stops.
/// Exactly one animation box can be focused at a time.
private struct CharacterBoxList: View {
    let characters: [WordCharacter]

    /// The focused animation box's character; `nil` = nothing focused
    /// (every animation stopped).
    @State private var focus: WordCharacter.ID?

    init(characters: [WordCharacter]) {
        self.characters = characters
        _focus = State(initialValue: Self.initialFocus(for: characters))
    }

    /// -HCCRStrokeTest focuses the first character's box as soon as the
    /// list appears, so each phase autoplays for screenshots; production
    /// starts with nothing focused.
    private static func initialFocus(
        for characters: [WordCharacter]
    ) -> WordCharacter.ID? {
        guard StrokeAnimationBox.autoplayInTests else { return nil }
        return characters.first?.id
    }

    var body: some View {
        ForEach(characters) { character in
            HanBox(
                text: character.text,
                entries: character.entries,
                phrases: character.phrases,
                characterID: character.id,
                focus: focus,
                onFocus: { focus = focus == character.id ? nil : character.id })
        }
        .onChange(of: characters) { _, _ in
            // A different word (or session — the cover is reused) means
            // focus is gone; the test flag re-focuses the first box instead.
            focus = Self.initialFocus(for: characters)
        }
    }
}

/// One meanings box: header line with the looked-up text, then one row per
/// pronunciation (traditional headword + pinyin over its definition) as
/// full-width rows underneath. Renders both the selected word's own
/// entries and each of its characters — the two layouts are deliberately
/// identical.
///
/// For a single Han character the header's text is replaced by one
/// stroke-order animation box (hanziwriter-swift) drawing the input
/// character itself — never a second box for the traditional form: a
/// simplified character can map to several traditional ones, so
/// `TraditionalForms` decides where they go — the one form the entries
/// share at the header's trailing corner, forms that differ per reading on
/// their own rows. Focus (owned by `CharacterBoxList`) drives the box: a
/// focused box plays its strokes, an unfocused one shows the idle glyph.
///
/// A single Han character box also carries that character's most frequent
/// dictionary words: the top few stay visible and tapping the box anywhere
/// but the animation square (which keeps its own tap) expands the full
/// list and collapses it again. The words arrive resolved on
/// `WordCharacter`, so toggling is pure view state.
private struct HanBox: View {
    /// The looked-up text: the header line's content, and the character
    /// the animation box draws.
    let text: String
    let entries: [DictEntry]
    /// The character's most frequent dictionary words, most frequent first
    /// (see `WordCharacter.phrases`); empty for word-level boxes.
    var phrases: [PhraseWord] = []

    /// How many words the collapsed list shows — enough to be useful at a
    /// glance, short enough to keep the box compact.
    private static let collapsedPhraseCount = 3

    /// Expansion state of the frequent-words list.
    @State private var isExpanded = false

    /// Identity of the character this box breaks down; nil for the
    /// word-level box, which never has an animation box.
    var characterID: WordCharacter.ID?
    /// The list's exclusive animation-box focus.
    var focus: WordCharacter.ID?
    /// Called when the animation box was tapped (or its stroke data failed
    /// to load) — `CharacterBoxList` toggles focus with it.
    var onFocus: (() -> Void)?

    /// The single Han character whose stroke order this box can animate,
    /// if any — multi-character words and latin text cannot be animated.
    private var animatableCharacter: String? {
        guard text.count == 1,
              let character = text.first,
              Segmenter.isHan(character) else { return nil }
        return text
    }

    var body: some View {
        // The entries' traditional spellings, resolved once: the header's
        // trailing corner shows the one form they agree on, and the reading
        // rows take over when they disagree (see `TraditionalForms`).
        let forms = TraditionalForms(entries, shownAs: text)
        VStack(alignment: .leading, spacing: 8) {
            header(sharing: forms.shared)
            // Everything below the header toggles the word list. The header
            // is deliberately excluded: for a single Han character it is the
            // animation square, which owns its own tap, so the two gestures
            // can never fight over one touch.
            VStack(alignment: .leading, spacing: 8) {
                ReadingRows(entries: entries,
                            shownAs: text,
                            showsTraditional: forms.isPerReading)
                if !phrases.isEmpty {
                    phraseList
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { toggleExpanded() }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    /// Animation-box header for single Han characters (see the type
    /// comment) — the plain text header everywhere else. Either way the line
    /// ends at the box's trailing corner with the box's one shared
    /// traditional spelling, when its entries have one.
    @ViewBuilder private func header(sharing traditional: String?) -> some View {
        if let character = animatableCharacter, let characterID {
            headerLine(alignment: .center, sharing: traditional) {
                animationBox(character, isPlaying: focus == characterID)
            }
        } else {
            headerLine(sharing: traditional) {
                Text(text)
                    .font(.title.weight(.semibold))
            }
        }
    }

    /// One header line: `content` on the left and, when every entry agreed on
    /// a single traditional spelling, that spelling pushed to the trailing
    /// corner. It keeps the header's size (dense traditional strokes need
    /// the room) but stays secondary: the corner is the headword's
    /// counterpart, not a second headword.
    private func headerLine<Content: View>(
        alignment: VerticalAlignment = .firstTextBaseline,
        sharing traditional: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: alignment, spacing: 8) {
            content()
            if let traditional {
                Spacer(minLength: 8)
                Text(traditional)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("Traditional form \(traditional)")
            }
        }
    }

    private func animationBox(
        _ character: String,
        isPlaying: Bool
    ) -> some View {
        StrokeAnimationBox(
            character: character,
            isPlaying: isPlaying,
            onFailure: { onFocus?() })
            .frame(width: StrokeAnimationBox.size,
                   height: StrokeAnimationBox.size)
            .contentShape(Rectangle())
            .onTapGesture { onFocus?() }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(character), stroke order")
            .accessibilityHint("Plays the stroke animation. Tap again to stop.")
    }

    /// The frequent-word list: a Divider and a small header (the tap target
    /// is the whole content area — see `body`), then up to
    /// `collapsedPhraseCount` words until expanded, each resolved exactly
    /// like a meanings box.
    private var phraseList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 6) {
                Text("Frequent words")
                    .font(.subheadline.weight(.semibold))
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(visiblePhrases) { phrase in
                phraseRow(phrase)
            }
            if phrases.count > Self.collapsedPhraseCount {
                Text(isExpanded
                     ? "Tap to show fewer"
                     : "Tap to show all \(phrases.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var visiblePhrases: [PhraseWord] {
        isExpanded ? phrases
                   : Array(phrases.prefix(Self.collapsedPhraseCount))
    }

    /// One frequent word: a mini meanings box, laid out by exactly the rules
    /// the box around it follows — the word's own entries decide where its
    /// traditional spelling goes.
    private func phraseRow(_ phrase: PhraseWord) -> some View {
        let forms = TraditionalForms(phrase.entries, shownAs: phrase.text)
        return VStack(alignment: .leading, spacing: 4) {
            headerLine(sharing: forms.shared) {
                Text(phrase.text)
                    .font(.title)
            }
            ReadingRows(entries: phrase.entries,
                        shownAs: phrase.text,
                        showsTraditional: forms.isPerReading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleExpanded() {
        guard !phrases.isEmpty else { return }
        withAnimation(.snappy) { isExpanded.toggle() }
    }
}

/// The reading rows shared by meanings boxes and frequent-word rows: one row
/// per pronunciation — the pinyin and the Hán-Việt reading over the
/// definition — plus, when the box's entries disagree about it (发: 發 in its
/// fa1 row, 髮 in its fa4 row), that entry's own traditional headword, pushed
/// to the box's trailing edge. A note stands in when nothing matched.
private struct ReadingRows: View {
    let entries: [DictEntry]
    /// The spelling the box's header already shows (the looked-up text): a
    /// row never repeats it, and it is what `TraditionalForms` measures the
    /// entries against.
    let shownAs: String
    /// `TraditionalForms.isPerReading` — the entries disagree on their
    /// traditional spelling, so each row carries its own form at the box's
    /// trailing edge. When they agree, the box shows that one form in its
    /// header instead and the rows leave it out.
    var showsTraditional = false

    var body: some View {
        if entries.isEmpty {
            Text("No pinyin entry in CVDICT")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Pinyin.display(entry.pinyin))
                            .font(.body.weight(.semibold))
                        // Sino-Vietnamese reading for this headword's
                        // pinyin (học for 學, trung vs trúng for 中's
                        // two tones) — secondary so the pinyin stays the
                        // line's anchor; omitted when the list has none.
                        // Slots are syllables, so they join with a space
                        // like the pinyin does (học tập); a comma inside
                        // a slot still marks alternative readings of one
                        // syllable (phật, phất for one fu2).
                        if !entry.hanviet.isEmpty {
                            Text("· " + entry.hanviet.joined(separator: " "))
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                        // The entry's own traditional spelling, when the
                        // forms differ per reading — its only unambiguous
                        // home (發 vs 髮 for 发), pushed to the box's
                        // trailing edge so the pinyin column stays flush
                        // left down the box. At the header's size, not the
                        // row's body size: dense traditional strokes need
                        // the room to stay comfortable.
                        if showsTraditional,
                           !entry.traditional.isEmpty,
                           entry.traditional != shownAs {
                            Spacer(minLength: 8)
                            Text(entry.traditional)
                                .font(.title.weight(.semibold))
                                .accessibilityLabel("Traditional form \(entry.traditional)")
                        }
                    }
                    Text(entry.definition)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A small square box that draws the stroke order of `character` using
/// hanziwriter-swift (a WKWebView hosting the bundled hanzi-writer.js).
/// Idle it shows the character itself; while playing (focused) it shows a
/// light stroke outline that bright orange strokes are drawn over — plus a
/// matching orange ring on the box — so an active animation is obvious at
/// a glance. The strokes replay on a loop while focus lasts; tapping the
/// box drops focus and stops it. Stroke geometry comes from the bundled
/// stroke_data.db — no network — with the CDN only as a safety net for
/// characters that set does not cover.
///
/// Stopping simply unmounts the web view — which is also why `detach()`
/// removes the library's script message handlers first: HanziWriter
/// retains its WKWebView, and the web view's message controller retains
/// the writer, so without breaking that cycle every play would leak a
/// web view.
private struct StrokeAnimationBox: View {
    /// Edge length of the square box, in points.
    static let size: CGFloat = 64

    let character: String
    let isPlaying: Bool
    /// Called when stroke data cannot be loaded (a character outside the
    /// bundled set, offline): fall back to the idle glyph.
    let onFailure: () -> Void

    /// The writer behind the currently mounted `HWView`, captured in
    /// `onMount` so it can be detached when playback stops.
    @State private var mountedWriter: HanziWriter?

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(.tertiarySystemBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isPlaying
                            ? Color(.systemOrange)
                            : Color(.separator),
                        lineWidth: isPlaying ? 2 : 1)
            }
            .overlay {
                if isPlaying {
                    HWView(options: options, character: character) { writer in
                        mountedWriter = writer
                        // Replay on a loop while focus lasts (hanzi-writer
                        // pauses delayBetweenLoops, 2 s, between rounds).
                        writer.loopCharacterAnimation()
                    }
                    // The web view only ever renders: if it claimed touches,
                    // WKWebView would swallow the tap before the box's own
                    // gesture saw it — and tapping again is how a running
                    // animation is stopped.
                    .allowsHitTesting(false)
                    .onDisappear { detach() }
                } else {
                    Text(character)
                        .font(.system(size: 34, weight: .medium))
                }
            }
    }

    private var options: HWOptions {
        var options = HWOptions()
        options.width = Double(Self.size)
        options.height = Double(Self.size)
        options.padding = 4
        options.showOutline = true
        options.showCharacter = false
        options.strokeColor = Self.hexString(from: .systemOrange)
        // Opaque only — hexString drops alpha, so pick a pre-blended color:
        // the light-gray guide strokes the animation draws over.
        options.outlineColor = Self.hexString(from: .systemGray5)
        // The wrapper's own failure path never reaches onLoadCharDataError,
        // so intercept the loader itself: bundled stroke_data.db first (no
        // network at all), then one CDN attempt for characters outside the
        // bundle, and finally the idle glyph via onFailure.
        options.charDataLoader = { character, onComplete in
            if let local = Self.strokeStore?.charData(for: character) {
                onComplete(.success(local))
                return
            }
            #if DEBUG
            // -HCCRStrokeOffline forbids the CDN step, so screenshot runs
            // prove the bundled database alone drives the animation.
            if ProcessInfo.processInfo.arguments
                .contains("-HCCRStrokeOffline") {
                DispatchQueue.main.async { onFailure() }
                onComplete(.failure(HWCharDataLoaderError
                    .failedToFetchAndParse))
                return
            }
            #endif
            HWDefaultCharDataLoader(character: character) { result in
                if case .failure = result {
                    DispatchQueue.main.async { onFailure() }
                }
                onComplete(result)
            }
        }
        return options
    }

    /// Resolves the bundled stroke database once (see `StrokeDataStore`).
    private static let strokeStore: StrokeDataStore? = {
        guard let path = Bundle.main.path(forResource: "stroke_data",
                                          ofType: "db") else { return nil }
        return StrokeDataStore(path: path)
    }()

    /// Removes HanziWriter's script message handlers to break the
    /// writer ↔ web view retain cycle (see the type comment).
    private func detach() {
        guard let writer = mountedWriter else { return }
        for name in Self.scriptMessageHandlers {
            writer.view.configuration.userContentController
                .removeScriptMessageHandler(forName: name)
        }
        mountedWriter = nil
    }

    private static func hexString(from color: UIColor) -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02X%02X%02X",
                      Int(round(red * 255)),
                      Int(round(green * 255)),
                      Int(round(blue * 255)))
    }

    /// Every handler name `HanziWriter.injectJavaScriptFunctionHandlers`
    /// registers (hanziwriter-swift 0.1.0).
    private static let scriptMessageHandlers: [String] = [
        "console.log", "console.warn", "console.error",
        "charDataLoader", "onLoadCharDataSuccess", "onLoadCharDataError",
        "event.resize", "event.touchstart", "event.touchmove",
        "event.touchend", "event.touchcancel",
        "showCharacter.onComplete", "hideCharacter.onComplete",
        "showOutline.onComplete", "hideOutline.onComplete",
        "updateColor.onComplete", "animateCharacter.onComplete",
        "animateStroke.onComplete", "highlightStroke.onComplete",
        "quiz.onComplete", "quiz.onCorrectStroke", "quiz.onMistake",
    ]

    /// DEBUG: `-HCCRStrokeTest` focuses the first character box as soon as
    /// its list appears (see `CharacterBoxList`), so the animation can be
    /// verified from simctl (which cannot tap). Production never autoplays.
    static var autoplayInTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-HCCRStrokeTest")
        #else
        return false
        #endif
    }
}

