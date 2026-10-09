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
//      up front in LookupSession.build, so switching is instant.
//    * Below: everything as identical "meanings boxes" — header row with
//      simplified left / traditional right, then one pinyin + definition
//      row per reading. First the selected word's own entries, then (under
//      a "Characters" header) one box per character of the word. A
//      one-character word *is* its own character box, so for those the
//      meanings list and the header are skipped entirely.
//    * Single Han character boxes replace the header's static characters
//      with stroke-order animation boxes (hanziwriter-swift): the
//      simplified form's box on the left, the traditional form's box on
//      the right — one left box only when both spellings match. The
//      readings render underneath as full-width rows. Focus drives the
//      boxes, exclusively and one at a time: tapping a box focuses it and
//      starts its looping animation (orange strokes over a gray outline,
//      with an orange ring), tapping it again — or anything else taking
//      focus, like another box or a word card — stops it. Stroke geometry
//      comes from the bundled stroke_data.db, so animation needs no network.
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
                wordCards
                Divider()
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
                            HanBox(
                                simplified: word.entries.first?.simplified ?? word.text,
                                traditional: word.entries.first?.traditional ?? "",
                                entries: word.entries)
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

/// Which of a character box's two header animation boxes holds focus.
private enum AnimationBoxPart: Hashable {
    case simplified
    case traditional
}

/// One exclusive focus target: a single animation box in the whole list.
private struct AnimationBoxFocus: Hashable {
    let characterID: WordCharacter.ID
    let part: AnimationBoxPart
}

/// The per-character breakdown — one `HanBox` per character, and the owner
/// of the exclusive focus that drives stroke animation. Tapping an animation
/// box focuses it and starts its animation; tapping it again, or any other
/// box taking focus (or a word card, which swaps the character list out),
/// clears focus and the running animation stops. Exactly one animation box
/// can be focused at a time.
private struct CharacterBoxList: View {
    let characters: [WordCharacter]

    /// `nil` = nothing focused (every animation stopped).
    @State private var focus: AnimationBoxFocus?

    init(characters: [WordCharacter]) {
        self.characters = characters
        _focus = State(initialValue: Self.initialFocus(for: characters))
    }

    /// -HCCRStrokeTest focuses the first character's simplified box as soon
    /// as the list appears, so each phase autoplays for screenshots;
    /// production starts with nothing focused.
    private static func initialFocus(
        for characters: [WordCharacter]
    ) -> AnimationBoxFocus? {
        guard StrokeAnimationBox.autoplayInTests,
              let first = characters.first else { return nil }
        return AnimationBoxFocus(characterID: first.id, part: .simplified)
    }

    var body: some View {
        ForEach(characters) { character in
            HanBox(
                simplified: character.simplified,
                traditional: character.traditional,
                entries: character.entries,
                characterID: character.id,
                focus: focus,
                onFocus: { target in
                    focus = focus == target ? nil : target
                })
        }
        .onChange(of: characters) { _, _ in
            // A different word (or session — the cover is reused) means
            // focus is gone; the test flag re-focuses the first box instead.
            focus = Self.initialFocus(for: characters)
        }
    }
}

/// One meanings box: header row, then one row per pronunciation (pinyin
/// over its definition) as full-width rows underneath. Renders both the
/// selected word's own entries and each of its characters — the two
/// layouts are deliberately identical.
///
/// For a single Han character the header's static characters are replaced
/// by stroke-order animation boxes (hanziwriter-swift): simplified on the
/// left, traditional on the right — or just the left one when the two
/// spellings are identical. Focus (owned by `CharacterBoxList`) drives each
/// box individually: a focused box plays its strokes, an unfocused one
/// shows the idle glyph.
private struct HanBox: View {
    let simplified: String
    /// Empty when there is no known traditional counterpart to show.
    let traditional: String
    let entries: [DictEntry]

    /// Identity of the character this box breaks down; nil for the
    /// word-level box, which never has animation boxes.
    var characterID: WordCharacter.ID?
    /// The list's exclusive animation-box focus.
    var focus: AnimationBoxFocus?
    /// Called with the animation box that was tapped (or whose stroke data
    /// failed to load) — `CharacterBoxList` toggles focus with it.
    var onFocus: (AnimationBoxFocus) -> Void = { _ in }

    /// The single Han character whose stroke order this box can animate,
    /// if any — multi-character words and latin text cannot be animated.
    private var animatableCharacter: String? {
        guard simplified.count == 1,
              let character = simplified.first,
              Segmenter.isHan(character) else { return nil }
        return simplified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            readings
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    /// Animation-box header for single Han characters (see the type
    /// comment) — the plain text header everywhere else.
    @ViewBuilder private var header: some View {
        if let character = animatableCharacter, let characterID {
            HStack(alignment: .top, spacing: 12) {
                animationBox(
                    character,
                    target: AnimationBoxFocus(
                        characterID: characterID, part: .simplified))
                Spacer(minLength: 12)
                if !traditional.isEmpty, traditional != simplified {
                    if traditional.count == 1,
                       let traditionalCharacter = traditional.first,
                       Segmenter.isHan(traditionalCharacter) {
                        animationBox(
                            traditional,
                            target: AnimationBoxFocus(
                                characterID: characterID,
                                part: .traditional))
                    } else {
                        Text(traditional)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(simplified)
                    .font(.title3.weight(.semibold))
                Spacer(minLength: 12)
                if !traditional.isEmpty {
                    Text(traditional)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func animationBox(
        _ character: String,
        target: AnimationBoxFocus
    ) -> some View {
        StrokeAnimationBox(
            character: character,
            isPlaying: focus == target,
            onFailure: { onFocus(target) })
            .frame(width: StrokeAnimationBox.size,
                   height: StrokeAnimationBox.size)
            .contentShape(Rectangle())
            .onTapGesture { onFocus(target) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(character), stroke order")
            .accessibilityHint("Plays the stroke animation. Tap again to stop.")
    }

    @ViewBuilder private var readings: some View {
        if entries.isEmpty {
            Text("No pinyin entry in CVDICT")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Pinyin.display(entry.pinyin))
                        .font(.subheadline.weight(.semibold))
                    Text(entry.definition)
                        .font(.footnote)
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

