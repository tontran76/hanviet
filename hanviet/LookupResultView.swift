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
//    * Single Han character boxes carry a small right-aligned stroke-order
//      animation box (hanziwriter-swift); the readings column narrows
//      around it. Tapping the character box plays the animation, tapping
//      again stops it.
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

                    ForEach(word.characters) { character in
                        HanBox(
                            simplified: character.simplified,
                            traditional: character.traditional,
                            entries: character.entries)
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

/// One meanings box: header row with the simplified form left and the
/// traditional form right, then one row per pronunciation (pinyin over its
/// definition). Renders both the selected word's own entries and each of
/// its characters — the two layouts are deliberately identical.
///
/// Boxes holding a single Han character also show a small right-aligned
/// stroke-order animation box, with the readings column flowing around it
/// to the left. Tapping anywhere on such a box plays the animation;
/// tapping again stops it.
private struct HanBox: View {
    let simplified: String
    /// Empty when there is no known traditional counterpart to show.
    let traditional: String
    let entries: [DictEntry]

    @State private var isAnimating = StrokeAnimationBox.autoplayInTests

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

            if let character = animatableCharacter {
                HStack(alignment: .top, spacing: 12) {
                    readings
                    Spacer(minLength: 8)
                    StrokeAnimationBox(
                        character: character,
                        isPlaying: isAnimating,
                        onFailure: { isAnimating = false })
                        .frame(width: StrokeAnimationBox.size,
                               height: StrokeAnimationBox.size)
                }
            } else {
                readings
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard animatableCharacter != nil else { return }
            isAnimating.toggle()
        }
        .accessibilityAddTraits(animatableCharacter != nil ? .isButton : [])
        .accessibilityHint(
            animatableCharacter != nil
                ? "Plays the stroke order animation. Tap again to stop."
                : "")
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
/// Idle it shows the character itself; while playing it shows a light
/// stroke outline that the strokes are drawn over, then stays on screen
/// until playback is stopped.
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
    /// Called when stroke data cannot be loaded (offline, or a character
    /// hanzi-writer-data does not cover): fall back to the idle glyph.
    let onFailure: () -> Void

    /// The writer behind the currently mounted `HWView`, captured in
    /// `onMount` so it can be detached when playback stops.
    @State private var mountedWriter: HanziWriter?

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(.tertiarySystemBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(.separator), lineWidth: 1)
            }
            .overlay {
                if isPlaying {
                    HWView(options: options, character: character) { writer in
                        mountedWriter = writer
                        writer.animateCharacter()
                    }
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
        options.strokeColor = Self.hexString(from: .label)
        options.outlineColor = Self.hexString(from: .tertiaryLabel)
        // The wrapper's own failure path never reaches onLoadCharDataError,
        // so intercept the loader itself and fall back to the idle glyph.
        options.charDataLoader = { character, onComplete in
            HWDefaultCharDataLoader(character: character) { result in
                if case .failure = result {
                    DispatchQueue.main.async { onFailure() }
                }
                onComplete(result)
            }
        }
        return options
    }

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

    /// DEBUG: `-HCCRStrokeTest` starts every character box playing as soon
    /// as it appears, so the animation can be verified from simctl (which
    /// cannot tap). Production builds never autoplay.
    static var autoplayInTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-HCCRStrokeTest")
        #else
        return false
        #endif
    }
}

