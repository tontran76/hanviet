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
//      Hán-Việt reading and the definition. The other script's spellings are
//      laid out by `AlternateForms`, relative to the session's target: in
//      simplified mode the traditional forms are the alternates (学习 →
//      學習) and in traditional mode the simplified ones are (學習 → 学习).
//      The single form the entries agree on rides the header's trailing
//      corner and never repeats itself on a row, while forms that differ per
//      reading (发 → 發 in its fa1 row, 髮 in its fa4 row) stay on those
//      rows, pushed to the box's trailing edge. First the selected word's own
//      entries, then (under a "Characters" header) one box per character of
//      the word. A one-character word *is* its own character box, so for
//      those the meanings list and the header are skipped entirely.
//    * Single Han character boxes replace the header's text with one
//      tappable square glyph (the character drawn statically, no web view).
//      Tapping it presents a single large stroke-order popup — a bottom
//      sheet (`StrokeAnimationPopup`, hanziwriter-swift) that loops the
//      animation for that character until it is dismissed (drag down or
//      Close). Exactly one glyph per header: one character can map to 2–5
//      forms in the other script (790 of 10,995 in CVDICT), so a second
//      "alternate" box could only ever show one arbitrary variant — the
//      header's corner or the reading rows carry them instead, by the rule
//      above. A character box also lists that character's most frequent
//      dictionary words — the top few visible, the rest revealed by tapping
//      the box (the glyph keeps its own tap) — so compounds can be explored
//      without typing them. Stroke geometry comes from the bundled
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

    /// The character whose stroke-animation sheet is presented; nil = none.
    /// One at a time: the whole screen shares this single large popup
    /// instead of mounting a web view in every character box.
    @State private var animatedCharacter: WordCharacter?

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
        .onAppear {
            revalidateSelection()
            revalidateAnimation()
        }
        .onChange(of: session.id) { _, _ in
            revalidateSelection()
            revalidateAnimation()
        }
        .onChange(of: selectedID) { _, _ in revalidateAnimation() }
        .sheet(item: $animatedCharacter) { character in
            StrokeAnimationPopup(
                character: character.text,
                alternate: AlternateForms(character.entries,
                                          shownAs: character.text,
                                          target: session.target).shared,
                target: session.target)
        }
    }

    /// Auto-selects the first card when nothing is selected, or when the
    /// session was swapped underneath the view (the full-screen cover can
    /// be reused across rapid lookups, leaving a stale selection id).
    private func revalidateSelection() {
        if selectedID == nil || !session.words.contains(where: { $0.id == selectedID }) {
            selectedID = session.words.first?.id
        }
    }

    /// Clears the stroke-animation sheet whenever the selection changes (the
    /// word cards swap the character list out). Under `-HCCRStrokeTest` it
    /// *presents* the first character instead, so each scripted lookup phase
    /// opens the popup for screenshots.
    private func revalidateAnimation() {
        if StrokeAnimationBox.autoplayInTests,
           let first = selectedWord?.characters.first {
            animatedCharacter = first
        } else {
            animatedCharacter = nil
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
                            HanBox(text: word.text,
                                   entries: word.entries,
                                   target: session.target)
                        }

                        if !word.characters.isEmpty {
                            Text("Characters")
                                .font(.headline)
                                .padding(.top, 4)
                        }
                    }

                    CharacterBoxList(characters: word.characters,
                                     target: session.target) {
                        animatedCharacter = $0
                    }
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

/// The per-character breakdown — one `HanBox` per character. Tapping a
/// character's header glyph reports it upward through `onAnimate`, which is
/// how the single shared stroke-animation popup gets its subject; the list
/// itself owns no animation state.
private struct CharacterBoxList: View {
    let characters: [WordCharacter]
    /// The script the session is working in — decides which spelling each box
    /// treats as the headword and which as the alternate.
    let target: ChineseScript
    /// Called with the tapped character, so `LookupResultView` can present
    /// the one stroke-animation popup for it.
    let onAnimate: (WordCharacter) -> Void

    var body: some View {
        ForEach(characters) { character in
            HanBox(
                text: character.text,
                entries: character.entries,
                phrases: character.phrases,
                target: target,
                characterID: character.id,
                onAnimate: { onAnimate(character) })
        }
    }
}

/// One meanings box: header line with the looked-up text, then one row per
/// pronunciation (traditional headword + pinyin over its definition) as
/// full-width rows underneath. Renders both the selected word's own
/// entries and each of its characters — the two layouts are deliberately
/// identical.
///
/// For a single Han character the header's text is replaced by one tappable
/// square glyph drawing the input character itself — never a second glyph
/// for the other script: one character can map to several forms in the other
/// script, so `AlternateForms` decides where they go — the one form the
/// entries share at the header's trailing corner, forms that differ per
/// reading on their own rows. The glyph draws the character statically
/// (no web view); tapping it reports up through `onAnimate`, and the single
/// shared popup plays the strokes.
///
/// A single Han character box also carries that character's most frequent
/// dictionary words: the top few stay visible and tapping the box anywhere
/// but the glyph (which keeps its own tap) expands the full list and
/// collapses it again. The words arrive resolved on `WordCharacter`, so
/// toggling is pure view state.
private struct HanBox: View {
    /// The looked-up text: the header line's content, and what the header
    /// glyph draws.
    let text: String
    let entries: [DictEntry]
    /// The character's most frequent dictionary words, most frequent first
    /// (see `WordCharacter.phrases`); empty for word-level boxes.
    var phrases: [PhraseWord] = []
    /// The script the session is working in — decides which spelling the box
    /// treats as the headword and which as the alternate (see
    /// `AlternateForms`).
    let target: ChineseScript

    /// How many words the collapsed list shows — enough to be useful at a
    /// glance, short enough to keep the box compact.
    private static let collapsedPhraseCount = 3

    /// Edge length of the header's square glyph, in points — the same
    /// footprint the inline animation box used to take.
    private static let glyphSize: CGFloat = 64

    /// Expansion state of the frequent-words list.
    @State private var isExpanded = false

    /// Identity of the character this box breaks down; nil for the
    /// word-level box, which never has a header glyph.
    var characterID: WordCharacter.ID?
    /// Called when the header glyph was tapped — `CharacterBoxList` reports
    /// it up so the single stroke-animation popup can be presented.
    var onAnimate: (() -> Void)?

    /// The single Han character whose stroke order this box can animate,
    /// if any — multi-character words and latin text cannot be animated.
    private var animatableCharacter: String? {
        guard text.count == 1,
              let character = text.first,
              Segmenter.isHan(character) else { return nil }
        return text
    }

    var body: some View {
        // The entries' spellings in the other script, resolved once: the
        // header's trailing corner shows the one form they agree on, and the
        // reading rows take over when they disagree (see `AlternateForms`).
        let forms = AlternateForms(entries, shownAs: text, target: target)
        VStack(alignment: .leading, spacing: 8) {
            header(sharing: forms.shared)
            // Everything below the header toggles the word list. The header
            // is deliberately excluded: for a single Han character it is the
            // tappable glyph, which owns its own tap, so the two gestures
            // can never fight over one touch.
            VStack(alignment: .leading, spacing: 8) {
                ReadingRows(entries: entries,
                            shownAs: text,
                            showsAlternate: forms.isPerReading,
                            target: target)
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

    /// Header-glyph header for single Han characters (see the type comment)
    /// — the plain text header everywhere else. Either way the line ends at
    /// the box's trailing corner with the box's one shared spelling in the
    /// other script, when its entries have one.
    @ViewBuilder private func header(sharing alternate: String?) -> some View {
        if let character = animatableCharacter, characterID != nil {
            headerLine(alignment: .center, sharing: alternate) {
                headerGlyph(character)
            }
        } else {
            headerLine(sharing: alternate) {
                Text(text)
                    .font(.title.weight(.semibold))
            }
        }
    }

    /// One header line: `content` on the left and, when every entry agreed on
    /// a single spelling in the other script, that spelling pushed to the
    /// trailing corner. It keeps the header's size (dense traditional strokes
    /// need the room) but stays secondary: the corner is the headword's
    /// counterpart, not a second headword.
    private func headerLine<Content: View>(
        alignment: VerticalAlignment = .firstTextBaseline,
        sharing alternate: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: alignment, spacing: 8) {
            content()
            if let alternate {
                Spacer(minLength: 8)
                Text(alternate)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("\(alternateName) form \(alternate)")
            }
        }
    }

    /// What the box calls the other script, for accessibility labels.
    private var alternateName: String {
        target == .traditional ? "Simplified" : "Traditional"
    }

    /// The header's tappable square glyph for a single Han character: the
    /// character drawn statically (no web view — the animation lives in the
    /// shared popup). Tapping it presents that popup, so stroke order is one
    /// tap away without mounting one web view per character box.
    private func headerGlyph(_ character: String) -> some View {
        Text(character)
            .font(.system(size: 34, weight: .medium))
            .frame(width: Self.glyphSize, height: Self.glyphSize)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.tertiarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(.separator), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { onAnimate?() }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(character), stroke order")
            .accessibilityHint("Opens the animated stroke-order view.")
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
    /// other-script spelling goes.
    private func phraseRow(_ phrase: PhraseWord) -> some View {
        let forms = AlternateForms(phrase.entries, shownAs: phrase.text, target: target)
        return VStack(alignment: .leading, spacing: 4) {
            headerLine(sharing: forms.shared) {
                Text(phrase.text)
                    .font(.title)
            }
            ReadingRows(entries: phrase.entries,
                        shownAs: phrase.text,
                        showsAlternate: forms.isPerReading,
                        target: target)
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
/// fa1 row, 髮 in its fa4 row), that entry's own headword in the other
/// script, pushed to the box's trailing edge. A note stands in when nothing
/// matched.
private struct ReadingRows: View {
    let entries: [DictEntry]
    /// The spelling the box's header already shows (the looked-up text): a
    /// row never repeats it, and it is what `AlternateForms` measures the
    /// entries against.
    let shownAs: String
    /// `AlternateForms.isPerReading` — the entries disagree on their spelling
    /// in the other script, so each row carries its own form at the box's
    /// trailing edge. When they agree, the box shows that one form in its
    /// header instead and the rows leave it out.
    var showsAlternate = false
    /// The script the session is working in — the row's extra headword is the
    /// entry's spelling in the *other* script.
    var target: ChineseScript = .simplified

    /// This entry's spelling in the other script (traditional in simplified
    /// mode, simplified in traditional mode).
    private func alternate(for entry: DictEntry) -> String {
        target == .traditional ? entry.simplified : entry.traditional
    }

    /// What the row calls the other script, for accessibility labels.
    private var alternateName: String {
        target == .traditional ? "Simplified" : "Traditional"
    }

    var body: some View {
        if entries.isEmpty {
            Text("No pinyin entry in CVDICT")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(entry.pinyin)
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
                        // The entry's own spelling in the other script, when
                        // the forms differ per reading — its only unambiguous
                        // home (發 vs 髮 for 发), pushed to the box's
                        // trailing edge so the pinyin column stays flush
                        // left down the box. At the header's size, not the
                        // row's body size: dense traditional strokes need
                        // the room to stay comfortable.
                        if showsAlternate,
                           !alternate(for: entry).isEmpty,
                           alternate(for: entry) != shownAs {
                            Spacer(minLength: 8)
                            Text(alternate(for: entry))
                                .font(.title.weight(.semibold))
                                .accessibilityLabel("\(alternateName) form \(alternate(for: entry))")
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

/// The single stroke-order popup: a large square that animates
/// `character`'s stroke order, presented as a bottom sheet for whichever
/// character glyph was tapped. Exactly one ever exists (owned by
/// `LookupResultView`), so the app mounts one web view per animation
/// instead of one per character box. The animation loops while the sheet is
/// up; drag down or tap Done to dismiss, which unmounts the web view.
private struct StrokeAnimationPopup: View {
    /// The Han character to animate.
    let character: String
    /// The character's one shared spelling in the other script, when its
    /// entries have one — shown beside the title, as the box header does.
    var alternate: String?
    /// The script the session is working in — labels the alternate correctly.
    var target: ChineseScript = .simplified

    @Environment(\.dismiss) private var dismiss
    /// Set when stroke data cannot be loaded; the popup then shows the
    /// character itself with a note instead of an empty square.
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(character)
                        .font(.largeTitle.weight(.semibold))
                    if let alternate {
                        Text(alternate)
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(target == .traditional ? "Simplified" : "Traditional") form \(alternate)")
                    }
                    Spacer(minLength: 8)
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Close stroke order")
                }

                ZStack {
                    StrokeAnimationBox(character: character,
                                       edge: StrokeAnimationBox.popupSize,
                                       onFailure: { failed = true })
                    // Data-less fallback: the same glyph the header shows,
                    // so a character outside the bundled set is still drawn.
                    if failed {
                        Text(character)
                            .font(.system(size: 120, weight: .medium))
                    }
                }
                .frame(maxWidth: .infinity)

                if failed {
                    Text("Stroke data isn't available offline for this character.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// The stroke-order animation canvas: a square that draws `character` with
/// hanziwriter-swift (a WKWebView hosting the bundled hanzi-writer.js). The
/// strokes replay on a loop over a light guide outline — orange, with a
/// matching orange ring — so an active animation is obvious at a glance.
/// The square is sized by `edge`; only `StrokeAnimationPopup` uses it, and
/// it renders it large.
///
/// While the popup is up the web view is mounted; dismissing the popup
/// unmounts it — which is also why `detach()` removes the library's script
/// message handlers first: HanziWriter retains its WKWebView, and the web
/// view's message controller retains the writer, so without breaking that
/// cycle every play would leak a web view.
private struct StrokeAnimationBox: View {
    /// Edge length of the popup's animation square, in points.
    static let popupSize: CGFloat = 240

    let character: String
    /// Edge length of the square, in points.
    let edge: CGFloat
    /// Called when stroke data cannot be loaded (a character outside the
    /// bundled set, offline): the popup falls back to the idle glyph.
    let onFailure: () -> Void

    /// The writer behind the currently mounted `HWView`, captured in
    /// `onMount` so it can be detached when the box goes away.
    @State private var mountedWriter: HanziWriter?

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(.tertiarySystemBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(.systemOrange), lineWidth: 2)
            }
            .overlay {
                HWView(options: options, character: character) { writer in
                    mountedWriter = writer
                    // Replay on a loop for as long as the popup is up
                    // (hanzi-writer pauses delayBetweenLoops, 2 s, between
                    // rounds).
                    writer.loopCharacterAnimation()
                }
                // The web view only ever renders: if it claimed touches,
                // WKWebView would swallow the popup's controls.
                .allowsHitTesting(false)
                .onDisappear { detach() }
            }
            .frame(width: edge, height: edge)
    }

    private var options: HWOptions {
        var options = HWOptions()
        options.width = Double(edge)
        options.height = Double(edge)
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

    /// DEBUG: `-HCCRStrokeTest` opens the first character's stroke-order
    /// popup as soon as a lookup resolves (see `LookupResultView`), so the
    /// animation can be verified from simctl (which cannot tap). Production
    /// never presents it automatically.
    static var autoplayInTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-HCCRStrokeTest")
        #else
        return false
        #endif
    }
}

