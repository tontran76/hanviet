//
//  ContentView.swift
//  hanviet
//
//  Layer 1 — main screen: drawing canvas + live recognition results.
//
//  Flow (all UI stays on the main actor; the model never blocks it):
//    finger lift -> 200 ms debounce -> rasterize strokes to UIImage
//      -> background DispatchQueue (QoS .userInitiated)
//         -> HandwrittenEngineWrapper.recognizeCharacter(from:)
//            (UIImage -> gray -> preprocess.c -> NCNN -> softmax/top-k)
//      -> hop back to MainActor -> publish candidates + latency (ms)
//      -> user taps a candidate -> it is appended to the text box and the
//         canvas is cleared, ready for the next character.
//

import Combine
import SwiftUI

/// One model candidate, Sendable so it can safely cross the queue boundary.
struct Candidate: Identifiable, Hashable, Sendable {
    let id = UUID()
    let character: String
    let probability: Float

    var percentText: String { String(format: "%.0f%%", probability * 100) }
}

/// Owns the native engine and the async recognition pipeline.
/// Default actor isolation for this target is MainActor (see build settings).
final class RecognitionModel: ObservableObject {
    /// Ink width in points. Used both when drawing the stroke on the canvas and
    /// when rasterizing it for the model — the two must match so that what you
    /// see is exactly what gets recognized. Change it in one place only.
    static let strokeWidth: CGFloat = 14

    /// Hard cap on the input text: keeps the lookup screen's card row (one
    /// card per segmented word) a reasonable width — see LookupResultView.
    static let maxInputCharacters = 8

    @Published var collector = StrokeCollector()
    @Published var candidates: [Candidate] = []
    @Published var latencyMs: Double?
    @Published var preprocessMs: Double?
    @Published var inferenceMs: Double?
    @Published var isRecognizing = false
    @Published var status: String = "Draw a Chinese character"

    /// Content of the editable text box. Candidates are appended here when the
    /// user taps one; the field itself stays a plain, freely editable TextField.
    @Published var typedText: String = ""

    /// True while a lookup runs — disables the Look up button.
    @Published var isLookingUp = false
    /// Set when a lookup completes; ContentView presents it as the dictionary
    /// results screen (full-screen cover).
    @Published var lookupSession: LookupSession?

    /// Where the character most recently taken from the candidate row sits in
    /// `typedText`, and what it was. While the same row is still on screen a
    /// second tap *swaps* that character (the user changed their mind about the
    /// card) instead of appending a second one. Reset whenever a new candidate
    /// list arrives or the text is edited away from under it.
    private var lastSelection: (offset: Int, text: String)?

    /// Logical canvas size, reported by ContentView's GeometryReader.
    var canvasSize: CGSize = .zero

    /// Serial background queue: one inference at a time, never on the main thread.
    private let queue = DispatchQueue(label: "com.tontran76.hanviet.inference",
                                      qos: .userInitiated)
    private let engine: HandwrittenEngineWrapper?

    init() {
        let bundle = Bundle.main
        guard let paramPath = bundle.path(forResource: "model.ncnn", ofType: "param"),
              let binPath = bundle.path(forResource: "model.ncnn", ofType: "bin"),
              let charsetPath = bundle.path(forResource: "charset", ofType: "json") else {
            engine = nil
            status = "Model assets missing from app bundle"
            return
        }
        engine = HandwrittenEngineWrapper(paramPath: paramPath,
                                          binPath: binPath,
                                          charsetPath: charsetPath)
        if engine == nil {
            status = "Engine failed to load"
        } else {
            status = "Draw a Chinese character"
        }
    }

    // MARK: - Actions

    /// Clears the canvas and the candidate row — the text box is left untouched.
    func clear() {
        collector.clear()
        setCandidates([])
        latencyMs = nil
        preprocessMs = nil
        inferenceMs = nil
        status = "Draw a Chinese character"
    }

    /// Clears the text box only — the canvas is left untouched.
    func clearText() {
        typedText = ""
        lastSelection = nil
    }

    /// Enforces `maxInputCharacters` after *any* edit to the text box
    /// (candidate taps are capped inside `select`, so this mainly catches
    /// typing and pasting). Truncation drops the re-selection bookkeeping
    /// because the offsets it stores may no longer line up.
    func enforceInputLimit() {
        guard typedText.count > Self.maxInputCharacters else { return }
        typedText = String(typedText.prefix(Self.maxInputCharacters))
        lastSelection = nil
        status = "Input capped at \(Self.maxInputCharacters) characters"
    }

    /// Splits the text box into word cards and resolves them against CVDICT,
    /// then publishes the results screen. Segmentation (NLTokenizer) and all
    /// SQLite work run on the background queue — the main actor only ever
    /// receives the finished session.
    func lookup() {
        let text = String(typedText.prefix(Self.maxInputCharacters))
        guard !text.isEmpty else {
            status = "Draw or type characters first"
            return
        }
        guard !isLookingUp else { return }
        guard let path = Bundle.main.path(forResource: "dictionary", ofType: "db") else {
            status = "Dictionary missing — run scripts/fetch_dictionary.sh"
            return
        }

        let previousStatus = status
        isLookingUp = true
        status = "Looking up…"
        let database = DictionaryDatabase(path: path)
        queue.async { [weak self] in
            let session = LookupSession.build(sourceText: text, database: database)
            #if DEBUG
            NSLog("[HCCR-LOOKUP] text=%@ cards=%d", text, session.words.count)
            for word in session.words {
                NSLog("[HCCR-LOOKUP]   %@ known=%@ hits=%d chars=%d first=%@",
                      word.text, word.isKnown ? "yes" : "no",
                      word.entries.count, word.characters.count,
                      word.entries.first?.definition ?? "-")
            }
            #endif
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLookingUp = false
                if session.words.isEmpty {
                    self.status = "Nothing to look up in \"\(text)\""
                } else {
                    self.status = previousStatus
                    self.lookupSession = session
                }
            }
        }
    }

    /// User tapped a candidate: put it in the text box and reset the canvas so
    /// the next character can be drawn immediately. The candidate row is *kept*
    /// so a mis-tapped card can still be corrected — a second tap on the same
    /// row replaces the character just inserted instead of appending another.
    func select(_ candidate: Candidate) {
        let offset: Int
        if let last = lastSelection,
           let current = typedSubstring(at: last.offset, count: last.text.count),
           current == last.text {
            // Same row, character untouched since: swap it in place.
            offset = last.offset
            let start = typedText.index(typedText.startIndex, offsetBy: offset)
            let end = typedText.index(start, offsetBy: last.text.count)
            typedText.replaceSubrange(start..<end, with: candidate.character)
        } else {
            // Appending must respect the input cap. Swapping the character
            // that is already in the box never grows the text, so it stays
            // allowed even at the cap.
            guard typedText.count < Self.maxInputCharacters else {
                status = "Input capped at \(Self.maxInputCharacters) characters"
                return
            }
            offset = typedText.count
            typedText += candidate.character
        }
        lastSelection = (offset, candidate.character)
        // The ink has been consumed; the candidate row deliberately stays.
        collector.clear()
    }

    /// Installs a fresh candidate row, dropping the re-selection bookkeeping of
    /// the list it replaces.
    private func setCandidates(_ newCandidates: [Candidate]) {
        candidates = newCandidates
        lastSelection = nil
    }

    /// The `count` characters of `typedText` starting at `offset`, or nil when
    /// the text no longer reaches that far (edited away by the user).
    private func typedSubstring(at offset: Int, count: Int) -> String? {
        guard offset >= 0, count > 0, offset + count <= typedText.count else { return nil }
        let start = typedText.index(typedText.startIndex, offsetBy: offset)
        return String(typedText[start..<typedText.index(start, offsetBy: count)])
    }

    /// Called by DrawingCanvas after the debounce window elapses.
    func recognizeSettled() {
        guard let engine else { return }
        guard !collector.strokes.isEmpty else {
            setCandidates([])
            latencyMs = nil
            status = "Draw a Chinese character"
            return
        }
        guard let image = CanvasRenderer.image(for: collector.strokes,
                                               size: canvasSize,
                                               strokeWidth: Self.strokeWidth) else {
            return
        }

        isRecognizing = true
        status = "Recognizing…"
        queue.async { [weak self] in
            // Layer 2 call — blocks only this background queue (< 5 ms target).
            let result = engine.recognizeCharacter(from: image)
            let outcome = Self.makeOutcome(from: result)
            Task { @MainActor [weak self] in
                self?.apply(outcome)
            }
        }
    }

    // MARK: - Private

    /// Convert the ObjC result into Sendable value types on the background
    /// queue, so only plain Swift values hop back to the main actor.
    private struct Outcome: Sendable {
        let candidates: [Candidate]
        let latencyMs: Double
        let preprocessMs: Double
        let inferenceMs: Double
        let hasInk: Bool
        let success: Bool
        let error: String
    }

    private static func makeOutcome(from result: PredictionResult) -> Outcome {
        Outcome(candidates: result.candidates.map {
            Candidate(character: $0.character, probability: $0.probability)
        },
        latencyMs: result.latencyMs,
        preprocessMs: result.preprocessMs,
        inferenceMs: result.inferenceMs,
        hasInk: result.hasInk,
        success: result.isSuccess,
        error: "")
    }

    private func apply(_ outcome: Outcome) {
        isRecognizing = false
        // The canvas may have been cleared while inference was in flight (the
        // user picked a candidate, or hit Clear). Such a result is stale — drop
        // it instead of repopulating the candidate row for an empty canvas.
        guard !collector.strokes.isEmpty else { return }
        guard outcome.success else {
            status = "Recognition failed"
            setCandidates([])
            return
        }
        latencyMs = outcome.latencyMs
        preprocessMs = outcome.preprocessMs
        inferenceMs = outcome.inferenceMs

        guard outcome.hasInk else {
            setCandidates([])
            status = "Canvas is blank"
            return
        }
        setCandidates(outcome.candidates)
        if let top = outcome.candidates.first {
            status = "Top result: \(top.character)"
        }
        #if DEBUG
        NSLog("[HCCR] result top=%@ count=%d latency=%.2f ms",
              outcome.candidates.first?.character ?? "-",
              outcome.candidates.count, outcome.latencyMs)
        #endif
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRAutoStrokeTest")

    static let autoTestArgument = "-HCCRAutoStrokeTest"

    /// Simulates two separate strokes (horizontal + vertical = 十) through the
    /// exact StrokeCollector code path the gesture handler uses, asserts they
    /// stay separated, then runs the real recognition pipeline. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoStrokeTest
    /// and scrape the console for "[HCCR-AUTO]" / "[HCCR] result".
    func runAutomatedStrokeTest() {
        let w = canvasSize.width > 0 ? canvasSize.width : 360
        let h = canvasSize.height > 0 ? canvasSize.height : 360

        collector.clear()
        // Stroke 1: horizontal bar.
        for i in stride(from: 0.0, to: 1.0, by: 0.05) {
            collector.add(CGPoint(x: 0.15 * w + i * 0.7 * w, y: 0.35 * h))
        }
        collector.endStroke()
        // Stroke 2: vertical bar crossing stroke 1 — starts a hair after an
        // endStroke, which is precisely the sequence that used to merge.
        for i in stride(from: 0.0, to: 1.0, by: 0.05) {
            collector.add(CGPoint(x: 0.5 * w, y: 0.15 * h + i * 0.7 * h))
        }
        collector.endStroke()

        let count = collector.strokes.count
        let firstCount = collector.strokes.first?.points.count ?? 0
        let secondCount = collector.strokes.last?.points.count ?? 0
        NSLog("[HCCR-AUTO] strokes=%d (first=%d second=%d) -> %@",
              count, firstCount, secondCount,
              (count == 2 && firstCount > 1 && secondCount > 1)
                ? "PASS (separated)" : "FAIL (merged or empty)")

        recognizeSettled()
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRAutoSelectTest")

    static let autoSelectTestArgument = "-HCCRAutoSelectTest"

    /// Runs the stroke self-test, waits for the candidates to arrive, then
    /// simulates the user tapping cards. Asserts that the first tap lands the
    /// character in the text box, clears the canvas and *keeps* the candidate
    /// row — and that a second, different tap on that same row swaps the
    /// character in place instead of appending a second one. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoSelectTest
    /// and scrape the console for "[HCCR-SELECT]".
    func runAutomatedSelectTest() {
        runAutomatedStrokeTest()

        Task { @MainActor in
            // Inference is normally done in < 5 ms; allow up to 5 s of slack.
            for _ in 0..<50 where candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let top = candidates.first else {
                NSLog("[HCCR-SELECT] FAIL (no candidates to select)")
                return
            }
            let expected = top.character
            let retainedCount = candidates.count
            select(top)
            let passFirst = typedText == expected
                && collector.strokes.isEmpty
                && candidates.count == retainedCount
            NSLog("[HCCR-SELECT] tap1 expected=%@ typed=%@ strokes=%d row=%d -> %@",
                  expected, typedText,
                  collector.strokes.count, candidates.count,
                  passFirst ? "PASS (inserted, canvas cleared, row kept)"
                            : "FAIL (text box, canvas or candidate row wrong)")

            // A different card of the still-visible row must replace the
            // character, not stack another one on top of it.
            let second = candidates.first { $0.character != expected } ?? top
            select(second)
            let passSwap = typedText == second.character
                && candidates.count == retainedCount
            NSLog("[HCCR-SELECT] tap2 expected=%@ typed=%@ -> %@",
                  second.character, typedText,
                  passSwap ? "PASS (replaced in place, row kept)"
                           : "FAIL (re-selection appended or row lost)")
        }
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRALookupTest")

    static let lookupTestArgument = "-HCCRALookupTest"

    /// Sets a known two-word input and runs a real lookup (segmentation +
    /// SQLite + results screen), then a single-character lookup — the two
    /// results-screen layouts (meanings box + Characters header vs. the lone
    /// character box) — and finally a character whose entries disagree on
    /// their traditional form (发 → 發 / 髮), which is the per-reading-row
    /// layout. Combine with `-HCCRStrokeTest` to focus the first character
    /// box automatically (its stroke animation autoplays). Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRALookupTest
    /// and scrape the console for "[HCCR-LOOKUP]". Each phase stays on
    /// screen for 8 s, in that order, for scripted screenshots.
    func runAutomatedLookupTest() {
        showLookupResult(of: "学习")

        Task { @MainActor in
            // Wait for the first session, leave it on screen long enough to
            // inspect, then swap to the next case.
            for _ in 0..<50 where lookupSession == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            for text in ["学", "发"] {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                showLookupResult(of: text)
            }
        }
    }

    /// Points the app at `text` and looks it up — the DEBUG helper behind
    /// `runAutomatedLookupTest` (clearing the session first so the results
    /// cover swaps rather than being reused).
    private func showLookupResult(of text: String) {
        lookupSession = nil
        typedText = text
        enforceInputLimit()
        lookup()
    }
}

struct ContentView: View {
    @StateObject private var model = RecognitionModel()
    /// Focus of the text box. While it is true the canvas is locked (see
    /// `DrawingCanvas.isLocked`): a tap only dismisses the keyboard.
    @FocusState private var textFocused: Bool

    /// Measured width of the candidate cards (excluding the centering inset).
    @State private var candidateRowWidth: CGFloat = 0
    /// Measured width of the horizontal scroll view that hosts them.
    @State private var candidateHostWidth: CGFloat = 0

    /// Equal side insets that center the cards inside their host. Collapses to
    /// zero when the row is too wide, so an overflowing row still scrolls from
    /// the very edge instead of being pushed off screen.
    private var candidateInset: CGFloat {
        max(0, (candidateHostWidth - candidateRowWidth) / 2)
    }

    #if DEBUG
    /// Launch argument for the keyboard focus self-test (see `onAppear`).
    static let keyboardTestArgument = "-HCCRKeyboardTest"
    #endif

    var body: some View {
        VStack(spacing: 16) {
            header
            textInput
            canvas
            resultPanel
            Spacer(minLength: 0)
            controls
        }
        .padding()
        .background(
            // Tap anywhere outside the text box (header, gaps, empty space)
            // dismisses the keyboard. Lives in the background layer so it can
            // never steal a tap from the TextField, the buttons or the canvas.
            Color(.systemGroupedBackground)
                .onTapGesture { textFocused = false }
        )
        // Keep the layout independent of the keyboard: showing or hiding it must
        // never resize the square canvas, otherwise already-drawn strokes would
        // be re-interpreted in a different coordinate space (and a stroke in
        // flight would be split across two geometries and land misaligned).
        .ignoresSafeArea(.keyboard)
        // Cap the text box at maxInputCharacters no matter how it grows
        // (typing, pasting — candidate taps are capped inside `select`).
        .onChange(of: model.typedText) { _, _ in
            model.enforceInputLimit()
        }
        // Dictionary results screen: word cards on top, matches below.
        .fullScreenCover(item: $model.lookupSession) { session in
            LookupResultView(session: session)
        }
        .onAppear {
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains(RecognitionModel.autoSelectTestArgument) {
                // Give GeometryReader time to publish the canvas size first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedSelectTest()
                }
            } else if arguments.contains(RecognitionModel.autoTestArgument) {
                // Give GeometryReader time to publish the canvas size first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedStrokeTest()
                }
            } else if arguments.contains(RecognitionModel.lookupTestArgument) {
                // Real end-to-end lookup: segmentation + SQLite + results
                // screen (scrape the console for "[HCCR-LOOKUP]").
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedLookupTest()
                }
            } else if arguments.contains(Self.keyboardTestArgument) {
                // Focus the text box (keyboard rises + dismiss chevron shows),
                // then resign it. The canvas size must be identical at all three
                // samples — that is the regression test for keyboard-driven
                // canvas resizes. Screenshot at ~2 s (locked) / ~6 s (unlocked).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    NSLog("[HCCR-KEYBOARD] canvas before focus: %.1f x %.1f",
                          model.canvasSize.width, model.canvasSize.height)
                    textFocused = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        NSLog("[HCCR-KEYBOARD] after focus -> focused=%@ canvas: %.1f x %.1f",
                              textFocused ? "yes" : "no",
                              model.canvasSize.width, model.canvasSize.height)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        textFocused = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            NSLog("[HCCR-KEYBOARD] after resign -> focused=%@ canvas: %.1f x %.1f",
                                  textFocused ? "yes" : "no",
                                  model.canvasSize.width, model.canvasSize.height)
                        }
                    }
                }
            }
            #endif
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(" hanviet")
                    .font(.title2.weight(.semibold))
                Text("Offline HCCR · NCNN · INT8")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            latencyChip
        }
    }

    @ViewBuilder
    private var latencyChip: some View {
        if let latency = model.latencyMs {
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.2f ms", latency))
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(latency < 5 ? Color.green : Color.orange)
                if let pre = model.preprocessMs, let inf = model.inferenceMs {
                    Text(String(format: "prep %.2f · ncnn %.2f", pre, inf))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
        } else {
            Text("latency —")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    /// Editable output text box: tapped candidates land here and the user can
    /// freely correct the result afterwards (normal TextField behaviour).
    /// The keyboard can be dismissed with the chevron button, the Return/done
    /// key, by tapping the background, or by tapping the canvas (which is
    /// locked while the keyboard is up).
    private var textInput: some View {
        HStack(spacing: 8) {
            TextField("Edit recognized text", text: $model.typedText)
                .textFieldStyle(.plain)
                .font(.system(size: 26))
                .lineLimit(1)
                .focused($textFocused)
                .submitLabel(.done)
                .onSubmit { textFocused = false }

            if textFocused {
                Button {
                    textFocused = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss keyboard")
            }

            if !model.typedText.isEmpty {
                Button {
                    model.clearText()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
            }

            // Input budget — the lookup screen shows one card per word, so
            // the text box (and with it the card row) is capped at 8.
            Text("\(model.typedText.count)/\(RecognitionModel.maxInputCharacters)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(
                    model.typedText.count >= RecognitionModel.maxInputCharacters
                        ? Color.orange : Color.secondary)
                .accessibilityLabel(
                    "\(model.typedText.count) of \(RecognitionModel.maxInputCharacters) characters")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 520)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator), lineWidth: 1)
        )
    }

    private var canvas: some View {
        GeometryReader { geo in
            DrawingCanvas(collector: $model.collector,
                          strokeWidth: RecognitionModel.strokeWidth,
                          onSettled: {
                              model.canvasSize = geo.size
                              model.recognizeSettled()
                          },
                          isLocked: textFocused,
                          onRequestUnlock: { textFocused = false })
            .contentShape(Rectangle())
            .onAppear { model.canvasSize = geo.size }
            .onChange(of: geo.size) { _, newSize in model.canvasSize = newSize }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 520)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(.separator), lineWidth: 1)
        )
        .clipped()
    }

    /// Single row of candidate cards — character over its percentage, centered
    /// in the panel (or left-aligned when too wide to fit, in which case the
    /// row scrolls). Tapping one puts it in the text box and clears the canvas,
    /// but the row stays put so a different card can still be tapped (which
    /// swaps the character). While there is nothing to show, the status line
    /// takes the same place.
    private var resultPanel: some View {
        HStack(spacing: 10) {
            if model.isRecognizing {
                ProgressView()
                    .controlSize(.small)
            }

            if model.candidates.isEmpty {
                Text(model.status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(model.candidates) { candidate in
                            Button {
                                model.select(candidate)
                            } label: {
                                VStack(spacing: 8) {
                                    Text(candidate.character)
                                        .font(.system(size: 34))
                                    Text(candidate.percentText)
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 14)
                                .contentShape(RoundedRectangle(cornerRadius: 14))
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(Color(.secondarySystemBackground))
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(candidate.character), \(candidate.percentText)")
                        }
                    }
                    // Measure the cards *before* the centering inset is added,
                    // so the inset itself can never change the measurement.
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { candidateRowWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, w in candidateRowWidth = w }
                        }
                    )
                    .padding(.horizontal, candidateInset)
                }
                // …and measure the host to derive the inset from the two.
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { candidateHostWidth = geo.size.width }
                            .onChange(of: geo.size.width) { _, w in candidateHostWidth = w }
                    }
                )
                .frame(maxWidth: .infinity)
            }
        }
        .padding()
        .frame(maxWidth: 520)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.systemBackground))
        )
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                model.clear()
            } label: {
                Label("Clear", systemImage: "eraser")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                model.lookup()
            } label: {
                if model.isLookingUp {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Label("Look up", systemImage: "book")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isLookingUp
                || model.typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(maxWidth: 520)
    }
}

#Preview {
    ContentView()
}


