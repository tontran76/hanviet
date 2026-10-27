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
//      laid out by `AlternateForms`, relative to the box's own script: a
//      simplified box shows the traditional forms as alternates (学习 →
//      學習), a traditional box the simplified ones (學習 → 学习). The
//      single form the entries agree on rides the header's trailing
//      corner and never repeats itself on a row, while forms that differ per
//      reading (发 → 發 in its fa1 row, 髮 in its fa4 row) stay on those
//      rows, pushed to the box's trailing edge. A 简/繁 pill next to the
//      header names the box's script whenever its text is decisive for one,
//      and each card in the top row carries the same pill — which is what
//      makes a mixed input (学發) legible: every card and box labels itself.
//      First the selected word's own
//      entries, then (under a "Characters" header) one box per character of
//      the word. A one-character word *is* its own character box, so for
//      those the meanings list and the header are skipped entirely.
//    * Single Han character boxes replace the header's text with one
//      tappable square glyph (the character drawn statically, no web view).
//      Under it sits the character's radical — as this character writes it
//      (讠 for 说), with pinyin and Hán-Việt readings and the stroke count
//      (`StructureSummary`, fed by CharacterDataStore). The parts are left to
//      the stroke-order sheet: with the readings, the definition and the
//      frequent-word list already in the box, a row of part chips made it
//      busy. No positional information is shown anywhere: 好 is 女 + 子, never
//      "女 on the left". The radical line stays outside the tap-to-expand
//      area, so expanding the frequent words cannot be triggered by tapping
//      it.
//      Tapping the glyph presents a single large stroke-order popup — a
//      bottom sheet (`StrokeAnimationPopup`, hanziwriter-swift) that loops the
//      animation for that character until it is dismissed (drag down or
//      Close), repeats the structure there (radical *and* parts, with room to
//      breathe) and lets the sheet's other-script glyph be tapped to animate
//      that spelling instead (学 ⇄ 學). The sheet appears at once and shows a
//      spinner in the square for a beat while the web view is created: mounting
//      a WKWebView (WebKit's content process plus hanzi-writer.js) used to
//      stall the presentation by a second or more on the first open. Exactly
//      one
//      glyph per header: one character can map to 2–5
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
                                          target: character.script).shared,
                script: character.script,
                structure: character.structure)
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
            // 简/繁 — which script this card reads in. Only for text that is
            // decisive for a script: neutral cards (你好) claim nothing.
            ScriptPill(script: word.script, text: word.text)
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
                                   script: word.script)
                        }

                        if !word.characters.isEmpty {
                            Text("Characters")
                                .font(.headline)
                                .padding(.top, 4)
                        }
                    }

                    CharacterBoxList(characters: word.characters) {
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
    /// Called with the tapped character, so `LookupResultView` can present
    /// the one stroke-animation popup for it.
    let onAnimate: (WordCharacter) -> Void

    var body: some View {
        ForEach(characters) { character in
            HanBox(
                text: character.text,
                entries: character.entries,
                phrases: character.phrases,
                // Each box names its own script — a mixed input's character
                // boxes can legitimately disagree (学發: one simplified box,
                // one traditional).
                script: character.script,
                structure: character.structure,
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
/// toggling is pure view state. Between the glyph and the readings sits the
/// radical line — information, not a control, so it stays outside that tap
/// target; the parts it is made of are one tap away, in the stroke-order sheet.
private struct HanBox: View {
    /// The looked-up text: the header line's content, and what the header
    /// glyph draws.
    let text: String
    let entries: [DictEntry]
    /// The character's most frequent dictionary words, most frequent first
    /// (see `WordCharacter.phrases`); empty for word-level boxes.
    var phrases: [PhraseWord] = []
    /// The script this box renders in — decides which spelling the box
    /// treats as the headword and which as the alternate (see
    /// `AlternateForms`), and what the header's 简/繁 pill says.
    let script: ChineseScript

    /// The character's radical, stroke counts and parts (see
    /// `CharacterDataStore`); nil for word-level boxes, and for a character
    /// the database does not cover.
    var structure: CharacterStructure?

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
        let forms = AlternateForms(entries, shownAs: text, target: script)
        VStack(alignment: .leading, spacing: 8) {
            header(sharing: forms.shared)
            // Radical only here: the part list, the readings, the definition
            // and the frequent words together made the box busy — the parts
            // stay one tap away, in the stroke-order sheet.
            if animatableCharacter != nil, let structure {
                StructureSummary(structure: structure, showsParts: false)
            }
            // Everything below the header toggles the word list. The header
            // is deliberately excluded: for a single Han character it is the
            // tappable glyph, which owns its own tap, so the two gestures
            // can never fight over one touch.
            VStack(alignment: .leading, spacing: 8) {
                ReadingRows(entries: entries,
                            shownAs: text,
                            showsAlternate: forms.isPerReading,
                            script: script)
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
    /// — the plain text header everywhere else. Either way the line starts
    /// with the headword plus its 简/繁 script pill and ends at the box's
    /// trailing corner with the box's one shared spelling in the other
    /// script, when its entries have one.
    @ViewBuilder private func header(sharing alternate: String?) -> some View {
        if let character = animatableCharacter, characterID != nil {
            headerLine(alignment: .center, sharing: alternate) {
                headerGlyph(character)
                ScriptPill(script: script, text: text)
            }
        } else {
            headerLine(sharing: alternate) {
                Text(text)
                    .font(.title.weight(.semibold))
                ScriptPill(script: script, text: text)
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
        script == .traditional ? "Simplified" : "Traditional"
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
        let forms = AlternateForms(phrase.entries, shownAs: phrase.text, target: script)
        return VStack(alignment: .leading, spacing: 4) {
            headerLine(sharing: forms.shared) {
                Text(phrase.text)
                    .font(.title)
            }
            ReadingRows(entries: phrase.entries,
                        shownAs: phrase.text,
                        showsAlternate: forms.isPerReading,
                        script: script)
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
    /// The script this row's box is rendered in — the row's extra headword is
    /// the entry's spelling in the *other* script.
    var script: ChineseScript = .simplified

    /// This entry's spelling in the other script (traditional in a simplified
    /// box, simplified in a traditional one).
    private func alternate(for entry: DictEntry) -> String {
        script == .traditional ? entry.simplified : entry.traditional
    }

    /// What the row calls the other script, for accessibility labels.
    private var alternateName: String {
        script == .traditional ? "Simplified" : "Traditional"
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

/// The radical line — plus, in the stroke-order sheet, the character's part
/// chips — shared by both surfaces: same data, same wording, scaled by the
/// caller. It reads like a dictionary entry: the radical as *this* character
/// writes it (讠 for 说, 女 for 好) with its pinyin and Hán-Việt readings and
/// the character's stroke count, then (sheet only) the parts as chips, each
/// carrying its own readings. There is no positional information anywhere: the
/// list says which pieces a character is made of, never where they sit — 好 is
/// 女 + 子, not "女 on the left".
private struct StructureSummary: View {
    let structure: CharacterStructure
    /// Whether the part chips are shown. The character box asks for the
    /// radical only: it already carries the readings, the definition and the
    /// frequent-word list, and a row of part chips on top made it busy. The
    /// stroke-order sheet has the room and shows both.
    var showsParts = true
    /// Glyph size of the radical / of one part chip, and the caption size both
    /// rows use (the sheet scales all three up).
    var radicalSize: CGFloat = 22
    var partSize: CGFloat = 20
    var captionSize: CGFloat = 12
    var spacing: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if !structure.radical.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    caption("Radical")
                    Text(structure.radical)
                        .font(.system(size: radicalSize, weight: .medium))
                    if let readings = Self.readings(structure.radicalPinyin,
                                                    structure.radicalHanviet) {
                        Text(readings)
                            .font(.system(size: captionSize + 1))
                            .foregroundStyle(.secondary)
                    }
                    if let strokes = structure.strokeLabel {
                        Text("· \(strokes)")
                            .font(.system(size: captionSize))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.radicalLabel(structure))
            }

            if showsParts {
                if !structure.parts.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        caption("Parts")
                        // A wrapping layout, sized to the width it is offered —
                        // see PartFlow's note on why it must report that width
                        // rather than its content's ideal width.
                        PartFlow(spacing: spacing) {
                            ForEach(structure.parts) { part in
                                PartChip(part: part,
                                         glyphSize: partSize,
                                         captionSize: captionSize)
                            }
                            if structure.isIncomplete {
                                // Something could not be shown (a component the
                                // system font has no glyph for): say so instead
                                // of letting a partial list read as the whole
                                // answer.
                                Text("…")
                                    .font(.system(size: partSize, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .accessibilityLabel("Further parts not shown")
                            }
                        }
                    }
                } else if structure.isAtomic {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        caption("Parts")
                        Text("Single-unit character")
                            .font(.system(size: captionSize + 1))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        // Fill the width the box/sheet offers: without this the stack shrinks
        // to its ideal width and the part chips get only their own width to
        // wrap in (one per row).
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: captionSize, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: captionSize * 4.4, alignment: .leading)
    }

    /// "nǚ · nữ", dropping whichever half the sources do not have.
    static func readings(_ pinyin: String, _ hanviet: String) -> String? {
        let values = [pinyin, hanviet].filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    /// What VoiceOver reads for the radical row.
    private static func radicalLabel(_ structure: CharacterStructure) -> String {
        var parts = ["Radical", structure.radical]
        if let readings = readings(structure.radicalPinyin, structure.radicalHanviet) {
            parts.append(readings)
        }
        if let strokes = structure.strokeLabel {
            parts.append(strokes)
        }
        return parts.joined(separator: ", ")
    }
}

private extension CharacterStructure {
    /// "6 strokes" (nil when the sources have no stroke count).
    var strokeLabel: String? {
        totalStrokes > 0 ? "\(totalStrokes) strokes" : nil
    }
}

/// One part of a character: the glyph over its readings. Sized by the caller
/// (small in a box, large in the sheet); a part with no readings — 龸 in 学 —
/// simply shows the glyph, the way a component without a known sound should.
private struct PartChip: View {
    let part: CharacterPart
    var glyphSize: CGFloat = 15
    var captionSize: CGFloat = 11

    var body: some View {
        VStack(spacing: 1) {
            Text(part.glyph)
                .font(.system(size: glyphSize, weight: .medium))
            if let readings = StructureSummary.readings(part.pinyin, part.hanviet) {
                Text(readings)
                    .font(.system(size: max(9, captionSize - 1)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                // Keep every chip the same height whether or not its part has
                // a reading (龸 in 学 has none), so a mixed row stays aligned.
                Text(" ")
                    .font(.system(size: max(9, captionSize - 1)))
                    .hidden()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(minHeight: glyphSize + captionSize + 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(.tertiarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(.separator), lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(part))
    }

    /// "女, nǚ, nữ" — the glyph first, then whichever readings exist.
    private static func label(_ part: CharacterPart) -> String {
        var values = [part.glyph]
        if let readings = StructureSummary.readings(part.pinyin, part.hanviet) {
            values.append(readings)
        }
        return values.joined(separator: ", ")
    }
}

/// The part chips of one character, wrapping onto as many rows as the width
/// allows.
///
/// A wrapping `Layout` has to answer `sizeThatFits` with **the width it was
/// offered**, not with its content's ideal width: SwiftUI places a `Layout` at
/// exactly the size it reported, so reporting the ideal width would give
/// `placeSubviews` only that much room — and the chips, measured a hair wider
/// than the reported sum, would then wrap one per row inside a stack. Reporting
/// the proposal keeps sizing and placement on the same width.
private struct PartFlow: Layout {
    var spacing: CGFloat = 6

    /// One computed arrangement: each subview's offset from the flow's origin,
    /// plus the size the arrangement occupies.
    private struct Arrangement {
        var offsets: [CGPoint] = []
        var size: CGSize = .zero
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                      cache: inout Void) -> CGSize {
        let arrangement = arrange(width: proposal.width ?? .infinity,
                                  subviews: subviews)
        return CGSize(width: proposal.width ?? arrangement.size.width,
                      height: arrangement.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout Void) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated()
        where index < arrangement.offsets.count {
            let offset = arrangement.offsets[index]
            subview.place(at: CGPoint(x: bounds.minX + offset.x,
                                      y: bounds.minY + offset.y),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(subview.sizeThatFits(.unspecified)))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> Arrangement {
        var result = Arrangement()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            // Half a point of slack: a row that fits exactly must not spill
            // onto the next line because of sub-point rounding.
            if x > 0, x + size.width > width + 0.5 {
                widest = max(widest, x - spacing)
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            result.offsets.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        widest = max(widest, x - spacing)
        result.size = CGSize(width: widest, height: y + rowHeight)
        return result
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
    /// The script the animated character is written in — labels the alternate
    /// correctly.
    var script: ChineseScript = .simplified
    /// The character's radical, stroke counts and parts — shown under the
    /// animation, at the size the sheet can afford.
    var structure: CharacterStructure?

    @Environment(\.dismiss) private var dismiss
    /// Set when stroke data cannot be loaded; the popup then shows the
    /// character itself with a note instead of an empty square.
    @State private var failed = false
    /// Whether the web view is mounted. Mounting a `WKWebView` blocks the main
    /// thread while WebKit spawns its content process and parses
    /// `hanzi-writer.js` — a second or two the first time in a process, which
    /// used to delay the sheet's whole presentation. The square shows a spinner
    /// until the sheet is on screen, then the web view is created behind it.
    @State private var showsAnimation = false
    /// Whether the writer is about to draw. The web view is blank between being
    /// created and hanzi-writer parsing its data (a few seconds on a cold
    /// WebKit), so the spinner stays *over* the square until the writer reports
    /// that it has the glyph.
    @State private var animationReady = false
    /// Which of the sheet's two headwords is being animated: the one that was
    /// tapped (false) or its spelling in the other script (true) — tapping 學
    /// beside 学 plays 學's stroke order.
    @State private var showingAlternate = false
    /// Which detent the sheet is at. It opens expanded when there is a
    /// structure section to show — the animation plus the radical and part
    /// lines do not fit the medium detent — and stays draggable down to
    /// medium for a plain animation-only look.
    @State private var detent: PresentationDetent = .medium

    init(character: String,
         alternate: String? = nil,
         script: ChineseScript = .simplified,
         structure: CharacterStructure? = nil) {
        self.character = character
        self.alternate = alternate
        self.script = script
        self.structure = structure
        // Start at the detent the content needs: presenting at medium and
        // switching to large in `onAppear` made the sheet jump as it appeared.
        _detent = State(initialValue: structure == nil ? .medium : .large)
    }

    /// The character the animation is currently drawing.
    private var animated: String {
        showingAlternate ? (alternate ?? character) : character
    }

    /// The structure of the character being drawn. The lookup session only
    /// carries the character that was looked up, so the alternate's row is
    /// read here — one indexed lookup, on the tap that asked for it.
    private var animatedStructure: CharacterStructure? {
        guard showingAlternate, let alternate, alternate != character else {
            return structure
        }
        return Self.characterData?.structure(for: alternate)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let alternate, alternate != character {
                        characterButton(character, isAlternate: false)
                        characterButton(alternate, isAlternate: true)
                    } else {
                        // One form only (中, 好): nothing to switch to, so the
                        // headword stays plain text rather than a dead button.
                        Text(character)
                            .font(.largeTitle.weight(.semibold))
                    }
                    Spacer(minLength: 8)
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Close stroke order")
                }

                ZStack {
                    if showsAnimation {
                        StrokeAnimationBox(
                            character: animated,
                            edge: StrokeAnimationBox.popupSize,
                            onFailure: {
                                failed = true
                                animationReady = true
                            },
                            onReady: { animationReady = true })
                            // A fresh writer per subject: `id` tears the old web
                            // view down (which detaches it) and mounts one for
                            // the character being drawn now.
                            .id(animated)
                    }
                    // The spinner sits *above* the square: the web view is
                    // blank until hanzi-writer has the character, so the
                    // loading state has to cover it rather than the other way
                    // round.
                    if !showsAnimation || !animationReady {
                        AnimationPlaceholder(character: animated)
                            .transition(.opacity)
                    }
                    // Data-less fallback: the same glyph the sheet shows while
                    // loading, so a character outside the bundled set is still
                    // drawn.
                    if failed {
                        Text(animated)
                            .font(.system(size: 120, weight: .medium))
                    }
                }
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.18), value: animationReady)

                if failed {
                    Text("Stroke data isn't available offline for this character.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // The structure lives with the animation on purpose: stroke
                // order and "what is this character made of" are the same
                // question, and the sheet has the room the box does not.
                if let animatedStructure {
                    Divider()
                    Text("Structure")
                        .font(.headline)
                    StructureSummary(structure: animatedStructure,
                                     radicalSize: 34,
                                     partSize: 30,
                                     captionSize: 15,
                                     spacing: 10)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear {
            if Self.startsOnAlternateInTests { showingAlternate = true }
        }
        .task(id: animated) {
            // Mount the web view only once the sheet (or the switch to the other
            // script) has had a chance to render: WKWebView creation is heavy
            // enough to stall the presentation transition otherwise. The
            // placeholder stays on top until the writer reports its data
            // (AnimationPlaceholder → animationReady).
            showsAnimation = false
            animationReady = false
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { showsAnimation = true }
        }
        .onChange(of: animated) { _, _ in
            // A failed character must not leave its notice (or its idle glyph)
            // on screen for the one now being drawn.
            failed = false
        }
    }

    /// One of the sheet's two headwords. The one being animated is primary;
    /// the other is a button that switches the animation to it.
    private func characterButton(_ text: String,
                                 isAlternate: Bool) -> some View {
        let isShowing = isAlternate == showingAlternate
        return Button {
            showingAlternate = isAlternate
        } label: {
            Text(text)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(isShowing ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isAlternate
                            ? "\(script == .traditional ? "Simplified" : "Traditional") form \(text)"
                            : text)
        .accessibilityHint(isShowing ? "Currently animated"
                                     : "Plays this character's stroke order")
        .accessibilityAddTraits(isShowing ? [.isButton, .isSelected] : .isButton)
    }

    /// Resolves the bundled character database for the alternate's structure
    /// (the lookup session only carries the character that was looked up).
    private static let characterData: CharacterDataStore? = {
        guard let path = Bundle.main.path(forResource: "character_data",
                                          ofType: "db") else { return nil }
        return CharacterDataStore(path: path)
    }()

    /// DEBUG: `-HCCRStrokeAlternate` opens the sheet already showing the
    /// other-script character, so the tap-to-switch path can be captured from
    /// simctl (which cannot tap). Production always starts on the character
    /// that was tapped.
    static var startsOnAlternateInTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-HCCRStrokeAlternate")
        #else
        return false
        #endif
    }
}

/// The animation square's chrome — the fill and the orange ring — shared by the
/// live web view and the placeholder that stands in for it before it mounts.
private struct AnimationSquare: View {
    let edge: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(.tertiarySystemBackground))
            .frame(width: edge, height: edge)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(.systemOrange), lineWidth: 2)
            }
    }
}

/// What the square shows until the web view is mounted and hanzi-writer has the
/// character's data: a spinner in the same chrome, so the sheet never opens
/// onto an empty square. A static glyph was tried first, but handing over from
/// a finished-looking character to the stroke animation read as a jump.
private struct AnimationPlaceholder: View {
    let character: String

    var body: some View {
        AnimationSquare(edge: StrokeAnimationBox.popupSize)
            .overlay {
                ProgressView()
                    .controlSize(.large)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading stroke order for \(character)")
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
    /// Called once the writer holds the character's stroke data — the moment
    /// the glyph is about to be drawn. The popup keeps its static placeholder
    /// over the square until then, because the freshly created web view is
    /// blank while WebKit boots and hanzi-writer parses its data.
    var onReady: () -> Void = {}

    /// The writer behind the currently mounted `HWView`, captured in
    /// `onMount` so it can be detached when the box goes away.
    @State private var mountedWriter: HanziWriter?
    /// The guide strokes are drawn by JavaScript from a plain hex string, so
    /// they cannot be dynamic colors — the scheme is read here instead.
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        AnimationSquare(edge: edge)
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
        // the guide strokes the animation draws the character with. A single
        // fixed gray cannot serve both appearances: a light one vanishes on the
        // dark square fill, a dark one on the light fill. (Resolving a dynamic
        // system color here would depend on the trait collection in effect
        // when it is read, not on the view's.)
        options.outlineColor = colorScheme == .dark ? "#4A4A4E" : "#E5E5EA"
        // The wrapper relays hanzi-writer's own "character data loaded" event,
        // which is the first moment the square has something to draw.
        options.onLoadCharDataSuccess = { _ in
            DispatchQueue.main.async { onReady() }
        }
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

/// The 简/繁 pill that names the script one card or meanings box is rendered
/// in. It appears only when the item's own text is decisively written in a
/// script — script-neutral text (中, 你好) gets no badge rather than claiming
/// a script it doesn't assert. A mixed input (学發) is what it exists for:
/// every card and box labels itself, so the results screen stays readable
/// when the boxes disagree about the script.
private struct ScriptPill: View {
    /// The script the item renders in (its box's/card's `script`).
    let script: ChineseScript
    /// The item's text — decides whether a badge should appear at all.
    let text: String

    var body: some View {
        if ScriptDetector.classify(text).script != nil {
            Text(script == .traditional ? "繁" : "简")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color(.tertiarySystemBackground)))
                .overlay(Capsule().strokeBorder(Color(.separator), lineWidth: 1))
                .accessibilityLabel("\(script.label) script")
        }
    }
}

