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

    /// UserDefaults key of the default Simplified/Traditional mode (settings →
    /// Character). Read here for the launch value and written by SettingsView's
    /// picker via `@AppStorage`.
    static let defaultScriptDefaultsKey = "defaultCharacterScript"

    /// The persisted default mode — `.simplified` until the user picks
    /// otherwise in settings.
    static var storedDefaultScript: ChineseScript {
        guard let raw = UserDefaults.standard.string(forKey: defaultScriptDefaultsKey),
              let script = ChineseScript(rawValue: raw) else { return .simplified }
        return script
    }

    /// The idle status prompt, phrased for `script` — the single place the
    /// default "Draw a … Chinese character" string is assembled. Reused by the
    /// initial value, `init`, and `setCandidates` (when it installs an empty
    /// row), so every empty-canvas state reads the same way and always names
    /// the current Simplified/Traditional mode.
    static func drawPrompt(for script: ChineseScript) -> String {
        "Draw a \(script.label) Chinese character"
    }

    @Published var collector = StrokeCollector()
    @Published var candidates: [Candidate] = []
    @Published var latencyMs: Double?
    @Published var preprocessMs: Double?
    @Published var inferenceMs: Double?
    @Published var isRecognizing = false
    @Published var status: String = drawPrompt(for: .simplified)

    /// Content of the editable text box. Candidates are appended here when the
    /// user taps one; the field itself stays a plain, freely editable TextField.
    @Published var typedText: String = ""

    /// True while a lookup runs — disables the Look up button.
    @Published var isLookingUp = false
    /// Set when a lookup completes; ContentView presents it as the dictionary
    /// results screen (full-screen cover).
    @Published var lookupSession: LookupSession?

    /// The last 50 successful lookups, recorded by `lookup()` and shown on
    /// the settings screen (`SettingsView` observes this store directly).
    let history = LookupHistoryStore()

    /// Which script the handwriting model and the results screen work in.
    ///
    /// The mode follows the text box: typing or pasting auto-detects the script
    /// (see `textFieldDidChange`) and sets this, and the Simplified/Traditional
    /// switch is manual only while the box is empty (`canToggleMode`). A
    /// recognized character never moves it — that edit is an *output* of the
    /// model, not user input.
    ///
    /// The **starting** value is the default mode chosen on the settings
    /// screen (`storedDefaultScript`); typing/pasting then overrides it as
    /// before, and with an empty box the picker and the settings default
    /// decide it.
    @Published var script: ChineseScript = .simplified

    /// What the text box currently holds, script-wise (`ScriptDetector`).
    /// Recomputed on every edit; it drives the mode lock (`canToggleMode`) and
    /// the Look up button (`canLookup`).
    @Published private(set) var inputScript: InputScript = .empty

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
    /// One engine per script — the two asset sets bundled side by side
    /// (`model.ncnn.*` + `charset.json` for simplified, `model-trad.ncnn.*` +
    /// `charset-trad.json` for traditional). Only the selected one is used for
    /// a given recognition, so their weights just sit alongside each other.
    private let simplifiedEngine: HandwrittenEngineWrapper?
    private let traditionalEngine: HandwrittenEngineWrapper?

    /// The engine for the currently selected script.
    private var engine: HandwrittenEngineWrapper? {
        script == .traditional ? traditionalEngine : simplifiedEngine
    }

    /// Monotonic id of the most recently issued recognition. Switching the
    /// Simplified/Traditional mode re-runs recognition on the strokes already on
    /// the canvas, and the slower in-flight pass must not land on top of the
    /// newer one — `recognizeSettled` stamps each pass and `apply` drops any
    /// result that is not the latest.
    private var recognitionGeneration = 0

    init() {
        // The default mode persisted on the settings screen decides which
        // model reads the first drawing of the session.
        script = Self.storedDefaultScript
        simplifiedEngine = Self.makeEngine(prefix: nil, charset: "charset")
        traditionalEngine = Self.makeEngine(prefix: "model-trad",
                                            charset: "charset-trad")
        if simplifiedEngine == nil && traditionalEngine == nil {
            status = "Model assets missing from app bundle"
        } else if simplifiedEngine == nil {
            status = "Simplified model failed to load"
        } else if traditionalEngine == nil {
            status = "Traditional model failed to load"
        } else {
            status = Self.drawPrompt(for: script)
        }
    }

    /// Loads one engine from the app bundle's flat asset names (the
    /// synchronized group copies every `hanviet/**` file to the bundle root,
    /// so the traditional pair must be uniquely named — see docs/BUILD.md).
    private static func makeEngine(prefix: String?,
                                   charset: String) -> HandwrittenEngineWrapper? {
        let bundle = Bundle.main
        let model = prefix.map { "\($0).ncnn" } ?? "model.ncnn"
        guard let paramPath = bundle.path(forResource: model, ofType: "param"),
              let binPath = bundle.path(forResource: model, ofType: "bin"),
              let charsetPath = bundle.path(forResource: charset, ofType: "json") else {
            NSLog("[HCCR] model assets missing for %@", model)
            return nil
        }
        let engine = HandwrittenEngineWrapper(paramPath: paramPath,
                                              binPath: binPath,
                                              charsetPath: charsetPath)
        if engine == nil {
            NSLog("[HCCR] engine failed to load: %@", model)
        }
        return engine
    }

    // MARK: - Actions

    /// Clears the canvas and the candidate row — the text box is left untouched.
    func clear() {
        collector.clear()
        setCandidates([])
        latencyMs = nil
        preprocessMs = nil
        inferenceMs = nil
    }

    /// Clears the text box only — the canvas is left untouched. The box is now
    /// empty, so the Simplified/Traditional switch is unlocked again.
    func clearText() {
        typedText = ""
        lastSelection = nil
        refreshInputScript()
    }

    /// Runs when the user edits the text box **itself** — typing, pasting, or
    /// the keyboard's clear. Caps the input, reclassifies it (`ScriptDetector`)
    /// and, when the text is decisively simplified or traditional, sets the
    /// mode to match.
    ///
    /// Handwriting does NOT come through here: a recognized character is an
    /// *output* of the selected model, so letting it move the switch could only
    /// fight the user — tapping 乾 (which `CFStringTransform` reads as
    /// traditional) would jump a simplified session to Traditional, whose
    /// model cannot read simplified glyph shapes.
    func textFieldDidChange(_ newValue: String) {
        typedText = newValue
        enforceInputLimit()
        refreshInputScript()
        if let detected = inputScript.script {
            script = detected
        }
    }

    /// Caps the text box at `maxInputCharacters` after *any* edit
    /// (candidate taps are capped inside `select`, so this mainly catches
    /// typing and pasting). Truncation drops the re-selection bookkeeping
    /// because the offsets it stores may no longer line up.
    func enforceInputLimit() {
        guard typedText.count > Self.maxInputCharacters else { return }
        typedText = String(typedText.prefix(Self.maxInputCharacters))
        lastSelection = nil
        status = "Input capped at \(Self.maxInputCharacters) characters"
    }

    /// Reclassifies the text box. Runs after every edit — including the ones
    /// that are not typing (a candidate tap, the clear button, the DEBUG
    /// helper) — so the mode lock and the Look up button always reflect what is
    /// actually in the box.
    private func refreshInputScript() {
        inputScript = ScriptDetector.classify(typedText)
    }

    /// True while the Simplified/Traditional switch may be moved by hand: only
    /// on an empty box. As soon as there is text its script has been detected
    /// and the mode is locked to it, so the two scripts can never be mixed —
    /// clear the box to change modes.
    var canToggleMode: Bool {
        !inputScript.locksMode
    }

    /// True when the text box holds something worth looking up: non-empty and
    /// not mixed/non-Chinese. The selected mode does not enter into it — the
    /// mode is locked to the input's script.
    var canLookup: Bool {
        !isLookingUp && inputScript.isLookupable
    }

    /// Why the current input cannot be looked up, for the hint under the text
    /// box; nil when there is nothing to say.
    var inputHint: String? {
        inputScript.problem?.message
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
        let target = script
        isLookingUp = true
        status = "Looking up…"
        let database = DictionaryDatabase(path: path)
        queue.async { [weak self] in
            let session = LookupSession.build(sourceText: text,
                                              target: target,
                                              database: database)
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
                    // A lookup that produced a results screen is what the
                    // settings screen's history lists (newest first, capped).
                    self.history.record(text: text, script: target)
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
        // A recognized character never moves the mode (only typing/pasting
        // does), but it does become the new input, so re-validate: the box is
        // now non-empty, which locks the switch and re-checks the Look up
        // button.
        refreshInputScript()
        // The ink has been consumed; the candidate row deliberately stays.
        collector.clear()
    }

    /// Installs a fresh candidate row, dropping the re-selection bookkeeping of
    /// the list it replaces. An empty row also resets the status to the idle
    /// draw prompt for the current script (see `drawPrompt`); callers that need
    /// a different empty-state message set `status` after this call.
    private func setCandidates(_ newCandidates: [Candidate]) {
        candidates = newCandidates
        lastSelection = nil
        if newCandidates.isEmpty {
            status = Self.drawPrompt(for: script)
        }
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
        #if DEBUG
        NSLog("[HCCR] recognize script=%@ usingSimplifiedEngine=%@",
              script.rawValue, engine === simplifiedEngine ? "yes" : "no")
        #endif
        guard !collector.strokes.isEmpty else {
            setCandidates([])
            latencyMs = nil
            return
        }
        guard let image = CanvasRenderer.image(for: collector.strokes,
                                               size: canvasSize,
                                               strokeWidth: Self.strokeWidth) else {
            return
        }

        isRecognizing = true
        status = "Recognizing…"
        recognitionGeneration += 1
        let generation = recognitionGeneration
        queue.async { [weak self] in
            // Layer 2 call — blocks only this background queue (< 5 ms target).
            let result = engine.recognizeCharacter(from: image)
            let outcome = Self.makeOutcome(from: result)
            Task { @MainActor [weak self] in
                guard let self, generation == self.recognitionGeneration else { return }
                self.apply(outcome)
            }
        }
    }

    /// Called when the Simplified/Traditional switch moves. The candidate row
    /// is always cleared first: its characters were read by the *other*
    /// model, so keeping them selectable would let a simplified candidate
    /// land in a traditional session (and vice versa) — exactly the
    /// inconsistency the mode lock exists to prevent. If strokes are still
    /// on the canvas they are then re-run through the newly selected model,
    /// so drawing a character in one mode and switching to the other yields
    /// that model's reading of the same strokes — no need to draw the
    /// character again. An empty canvas has nothing to re-read (and its
    /// candidate row was already consumed into the text box).
    func scriptDidChange() {
        setCandidates([])
        guard !collector.strokes.isEmpty else { return }
        recognizeSettled()
    }

    /// Applies a new default mode (settings → Character) right away instead
    /// of only at the next launch. Same rule as the on-screen picker: only
    /// while the text box leaves the switch unlocked — with text on screen
    /// the mode is pinned to the input's script and must not be moved.
    func applyDefaultScript(_ newDefault: ChineseScript) {
        guard canToggleMode else { return }
        script = newDefault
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
            setCandidates([])
            status = "Recognition failed"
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
    /// simulates the user tapping cards. Asserts that the canvas did **not**
    /// resize when the results row appeared (it must stay a constant square),
    /// that the first tap lands the character in the text box, clears the
    /// canvas and *keeps* the candidate row — and that a second, different tap
    /// on that same row swaps the character in place instead of appending a
    /// second one. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoSelectTest
    /// and scrape the console for "[HCCR-SELECT]".
    func runAutomatedSelectTest() {
        let canvasBefore = canvasSize
        runAutomatedStrokeTest()

        Task { @MainActor in
            // Inference is normally done in < 5 ms; allow up to 5 s of slack.
            for _ in 0..<50 where candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // The candidate row is now on screen. The canvas must be exactly the
            // size it was before it appeared: a resize re-interprets the strokes
            // already on the canvas, and the fractional size it used to produce
            // rasterized a garbage edge (see `RecognitionModel.resultSlotHeight`).
            let canvasAfter = canvasSize
            NSLog("[HCCR-SELECT] canvas %.1fx%.1f -> %.1fx%.1f -> %@",
                  canvasBefore.width, canvasBefore.height,
                  canvasAfter.width, canvasAfter.height,
                  canvasBefore == canvasAfter ? "PASS (constant)"
                                              : "FAIL (resized by the results row)")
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

    // MARK: - DEBUG self-test (launch argument "-HCCRModeSwitchTest")

    static let modeSwitchTestArgument = "-HCCRModeSwitchTest"

    /// Draws the stroke self-test, waits for the candidates, then flips the
    /// Simplified/Traditional mode exactly as the picker binding does and
    /// asserts recognition ran again on the *same* strokes — the console shows
    /// two "[HCCR] recognize" lines with different scripts. Phase 2 then taps
    /// a candidate into the box, empties the box and flips again: the kept
    /// candidate row must be cleared, or a character read by the old model
    /// could still be tapped into the new mode's session. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRModeSwitchTest
    /// and scrape the console for "[HCCR-MODESWITCH]".
    func runAutomatedModeSwitchTest() {
        runAutomatedStrokeTest()

        Task { @MainActor in
            for _ in 0..<50 where candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let before = candidates.first?.character ?? "-"
            let strokesBefore = collector.strokes.count

            // Flip the mode the way the picker does; ContentView's
            // `.onChange(of: model.script)` is what re-runs recognition.
            let target: ChineseScript = script == .simplified ? .traditional : .simplified
            script = target
            try? await Task.sleep(nanoseconds: 600_000_000)
            let after = candidates.first?.character ?? "-"

            NSLog("[HCCR-MODESWITCH] strokes=%d -> script=%@ before=%@ after=%@ -> %@",
                  strokesBefore, target.rawValue, before, after,
                  (strokesBefore > 0 && !candidates.isEmpty)
                    ? "PASS (re-ran on same strokes)"
                    : "FAIL (no re-run)")

            // Phase 2 — the stale-row bug: tap a candidate (it lands in the
            // box, the canvas empties, the row deliberately stays), clear the
            // box so the switch unlocks, then flip. The row must not survive
            // the flip: its characters were read by the other model.
            if let top = candidates.first {
                select(top)
            }
            clearText()
            let rowBefore = candidates.count
            script = script == .simplified ? .traditional : .simplified
            try? await Task.sleep(nanoseconds: 500_000_000)
            NSLog("[HCCR-MODESWITCH] empty canvas row=%d -> after flip %d -> %@",
                  rowBefore, candidates.count,
                  candidates.isEmpty ? "PASS (stale row cleared)"
                                     : "FAIL (old-mode candidates still tappable)")
        }
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRSmallInkTest")

    static let smallInkTestArgument = "-HCCRSmallInkTest"

    /// Regression test for the reported "simplified mode gets 中 wrong" bug: a
    /// character written at about a third of the canvas must come back as 中 in
    /// both scripts. (The cause turned out to be the raster bitmap's unpainted
    /// last row/column — see `RasterCanvas` — not the pen width, which is why
    /// the drawn pen is rasterized as-is.)
    /// Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRSmallInkTest
    /// and scrape the console for "[HCCR-SMALLINK]".
    func runAutomatedSmallInkTest() {
        script = .simplified
        drawSmallZhong()
        recognizeSettled()

        Task { @MainActor in
            for _ in 0..<50 where candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let pen = Self.strokeWidth
            let simplifiedTop = candidates.first?.character ?? "-"
            NSLog("[HCCR-SMALLINK] simplified top=%@ (%.1f pt pen on %.0f pt of ink) -> %@",
                  simplifiedTop, pen, inkLongestSide,
                  simplifiedTop == "中" ? "PASS" : "FAIL (used to read 申)")
            logCandidates("simplified")

            // Same strokes in Traditional: it happened to survive the thick pen,
            // so it must still pass with the thinner one.
            script = .traditional
            try? await Task.sleep(nanoseconds: 600_000_000)
            let traditionalTop = candidates.first?.character ?? "-"
            NSLog("[HCCR-SMALLINK] traditional top=%@ -> %@",
                  traditionalTop, traditionalTop == "中" ? "PASS" : "FAIL")
            logCandidates("traditional")
        }
    }

    /// Longest side of the ink drawn by `drawSmallZhong`, in canvas points.
    private var inkLongestSide: CGFloat {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for stroke in collector.strokes {
            for point in stroke.points {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        guard minX <= maxX, minY <= maxY else { return 0 }
        return max(maxX - minX, maxY - minY)
    }

    private func logCandidates(_ mode: String) {
        let list = candidates
            .map { String(format: "%@ %.1f%%", $0.character, $0.probability * 100) }
            .joined(separator: "  ")
        NSLog("[HCCR-SMALLINK] %@ top5: %@", mode, list)
    }

    /// Draws 中 at about a third of the canvas, with the proportions of the
    /// bundled hanzi-writer medians (box spanning the full width, vertical
    /// running past it) — i.e. how a user writes one simple character.
    private func drawSmallZhong() {
        let w = canvasSize.width > 0 ? canvasSize.width : 370
        let h = canvasSize.height > 0 ? canvasSize.height : 370

        let inkW = 0.21 * w
        let inkH = 0.30 * h
        let left = 0.5 * w - inkW / 2
        let top = 0.35 * h
        let right = left + inkW
        let boxTop = top + 0.218 * inkH
        let boxBottom = top + 0.600 * inkH
        let barX = left + 0.523 * inkW

        collector.clear()
        func line(_ from: CGPoint, _ to: CGPoint) {
            for step in 0...10 {
                let t = CGFloat(step) / 10
                collector.add(CGPoint(x: from.x + (to.x - from.x) * t,
                                      y: from.y + (to.y - from.y) * t))
            }
            collector.endStroke()
        }
        line(CGPoint(x: left, y: boxTop), CGPoint(x: right, y: boxTop))       // 口 top
        line(CGPoint(x: right, y: boxTop), CGPoint(x: right, y: boxBottom))   // 口 right
        line(CGPoint(x: right, y: boxBottom), CGPoint(x: left, y: boxBottom)) // 口 bottom
        line(CGPoint(x: left, y: boxBottom), CGPoint(x: left, y: boxTop))     // 口 left
        line(CGPoint(x: barX, y: top), CGPoint(x: barX, y: top + inkH))        // 丨
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRDetectionTest")

    static let detectionTestArgument = "-HCCRDetectionTest"

    /// Headless check of the text-box rules — script detection, the mode lock
    /// and the Look up gate — with no drawing involved. Each case pushes a
    /// string through the same entry point the TextField binding uses
    /// (`textFieldDidChange`) and asserts the resulting state; the last case
    /// drives `select` to prove a recognized character locks the box *without*
    /// moving the mode. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRDetectionTest
    /// and scrape the console for "[HCCR-DETECT]".
    func runAutomatedDetectionTest() {
        var failures = 0

        func check(_ label: String,
                   text: String,
                   script expectedScript: ChineseScript,
                   input expectedInput: InputScript,
                   togglable: Bool,
                   lookupable: Bool) {
            textFieldDidChange(text)
            var wrong: [String] = []
            if inputScript != expectedInput { wrong.append("input=\(inputScript)") }
            if script != expectedScript { wrong.append("script=\(script.rawValue)") }
            if canToggleMode != togglable { wrong.append("canToggle=\(canToggleMode)") }
            if canLookup != lookupable { wrong.append("canLookup=\(canLookup)") }
            if wrong.isEmpty {
                NSLog("[HCCR-DETECT] %@ \"%@\" -> PASS", label, text)
            } else {
                failures += 1
                NSLog("[HCCR-DETECT] %@ \"%@\" -> FAIL (%@)",
                      label, text, wrong.joined(separator: ", "))
            }
        }

        // Start from Traditional so input that changes nothing cannot be
        // mistaken for the default mode.
        script = .traditional

        // Decisive input sets the mode and locks the switch.
        check("simplified sets + locks", text: "学习",
              script: .simplified, input: .simplified,
              togglable: false, lookupable: true)
        check("traditional sets + locks", text: "學習",
              script: .traditional, input: .traditional,
              togglable: false, lookupable: true)
        // Script-neutral text is valid but leaves the mode where it was.
        check("ambiguous keeps mode", text: "你好",
              script: .traditional, input: .ambiguous,
              togglable: false, lookupable: true)
        // Mixed / non-Chinese cannot be looked up (and still locks).
        check("mixed blocks lookup", text: "学發",
              script: .traditional, input: .invalid(.mixed),
              togglable: false, lookupable: false)
        check("latin blocks lookup", text: "abc",
              script: .traditional, input: .invalid(.nonChinese),
              togglable: false, lookupable: false)
        // Empty — and punctuation/whitespace only — unlocks the switch.
        check("empty unlocks", text: "",
              script: .traditional, input: .empty,
              togglable: true, lookupable: false)
        check("punctuation is empty", text: "。，",
              script: .traditional, input: .empty,
              togglable: true, lookupable: false)

        // The hint under the text box explains the invalid cases — and only
        // them.
        textFieldDidChange("学發")
        if let hint = inputHint {
            NSLog("[HCCR-DETECT] hint for mixed input -> PASS (\"%@\")", hint)
        } else {
            failures += 1
            NSLog("[HCCR-DETECT] hint for mixed input -> FAIL (nil)")
        }
        textFieldDidChange("abc")
        if let hint = inputHint {
            NSLog("[HCCR-DETECT] hint for latin input -> PASS (\"%@\")", hint)
        } else {
            failures += 1
            NSLog("[HCCR-DETECT] hint for latin input -> FAIL (nil)")
        }
        textFieldDidChange("学习")
        if let hint = inputHint {
            failures += 1
            NSLog("[HCCR-DETECT] hint for valid input -> FAIL (\"%@\")", hint)
        } else {
            NSLog("[HCCR-DETECT] hint for valid input -> PASS (none)")
        }

        // A tapped candidate is model *output*: it fills the box (which locks
        // the switch) but must never move the mode.
        textFieldDidChange("")
        script = .simplified
        select(Candidate(character: "學", probability: 1))
        if script != .simplified {
            failures += 1
            NSLog("[HCCR-DETECT] tap moved the mode -> FAIL (script=%@)",
                  script.rawValue)
        } else if canToggleMode || !canLookup {
            failures += 1
            NSLog("[HCCR-DETECT] tap state -> FAIL (canToggle=%@ canLookup=%@)",
                  canToggleMode ? "yes" : "no", canLookup ? "yes" : "no")
        } else {
            NSLog("[HCCR-DETECT] tap \"學\" -> PASS (mode kept, box locked, lookupable)")
        }

        // Leave a clean slate for the screenshots.
        textFieldDidChange("")
        script = .simplified

        NSLog("[HCCR-DETECT] summary failures=%d -> %@",
              failures, failures == 0 ? "PASS" : "FAIL")
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRDetectHintTest")

    static let detectHintTestArgument = "-HCCRDetectHintTest"

    /// Leaves a mixed-script input in the box and nothing else, so a scripted
    /// screenshot can capture all three new UI states at once: the hint line
    /// under the text box, the locked Simplified/Traditional picker and the
    /// disabled Look up button. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRDetectHintTest
    func runAutomatedDetectHintTest() {
        textFieldDidChange("学發")
        NSLog("[HCCR-DETECT] hint demo text=%@ canToggle=%@ canLookup=%@ hint=%@",
              typedText, canToggleMode ? "yes" : "no",
              canLookup ? "yes" : "no", inputHint ?? "-")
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
        textFieldDidChange(text)
        lookup()
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRTraditionalLookupTest")

    static let traditionalLookupTestArgument = "-HCCRTraditionalLookupTest"

    /// Traditional counterpart of `runAutomatedLookupTest`: selects the
    /// Traditional mode and looks up a traditional word, a single character
    /// and a character the entries spell several ways — the traditional-target
    /// results layouts (the traditional spelling is the headword, the
    /// simplified one the alternate). Combine with `-HCCRStrokeTest` to focus
    /// the first character box. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRTraditionalLookupTest
    /// and scrape the console for "[HCCR-LOOKUP]". Each phase stays on screen
    /// for 8 s, in that order, for scripted screenshots.
    func runAutomatedTraditionalLookupTest() {
        script = .traditional
        showLookupResult(of: "學習")

        Task { @MainActor in
            for _ in 0..<50 where lookupSession == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            for text in ["學", "發"] {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                showLookupResult(of: text)
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var model = RecognitionModel()
    /// Focus of the text box. While it is true the canvas is locked (see
    /// `DrawingCanvas.isLocked`): a tap only dismisses the keyboard.
    @FocusState private var textFocused: Bool

    /// Presents the settings sheet (history, default mode, diagnostics).
    @State private var showSettings = false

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
        // The spacing is deliberately tight: the canvas is the app, and the
        // result panel now reserves a full card's height in every state (see
        // `resultPanel`), so the gaps are what keep it at full size.
        VStack(spacing: 10) {
            header
            scriptPicker
            // The hint rides in the text box's group so its fixed-height slot
            // costs only the tight inner spacing: the canvas below must never
            // resize (see `inputHintView`).
            VStack(spacing: 4) {
                textInput
                inputHintView
            }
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
        // Switching the Simplified/Traditional mode clears the candidate row
        // (its characters were read by the other model) and re-runs
        // recognition on the strokes already on the canvas, so the same
        // drawing is read by the other model without having to draw the
        // character again.
        .onChange(of: model.script) { _, _ in
            model.scriptDidChange()
        }
        // Dictionary results screen: word cards on top, matches below.
        .fullScreenCover(item: $model.lookupSession) { session in
            LookupResultView(session: session)
        }
        // Settings: lookup history, default character mode, diagnostics.
        .sheet(isPresented: $showSettings) {
            SettingsView(
                history: model.history,
                onSelect: { entry in
                    // Restore the lookup exactly as it was recorded: the text
                    // (which auto-detects the script when decisive), the
                    // stored script for ambiguous input, then the lookup.
                    model.textFieldDidChange(entry.text)
                    model.script = entry.script
                    model.lookup()
                },
                onDefaultScriptChanged: { script in
                    model.applyDefaultScript(script)
                },
                latencyMs: model.latencyMs,
                preprocessMs: model.preprocessMs,
                inferenceMs: model.inferenceMs)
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
            } else if arguments.contains(RecognitionModel.modeSwitchTestArgument) {
                // Draw, then flip the mode and confirm recognition re-runs on
                // the same strokes (scrape for "[HCCR-MODESWITCH]").
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedModeSwitchTest()
                }
            } else if arguments.contains(RecognitionModel.smallInkTestArgument) {
                // A character written small must still be recognized (the
                // reported "中 → 申 in Simplified mode" bug; scrape for
                // "[HCCR-SMALLINK]").
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedSmallInkTest()
                }
            } else if arguments.contains(RecognitionModel.detectionTestArgument) {
                // Text-box rules: auto-detection sets the mode, a non-empty box
                // locks the switch and mixed/non-Chinese text disables Look up
                // (scrape for "[HCCR-DETECT]"). No drawing involved.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedDetectionTest()
                }
            } else if arguments.contains(RecognitionModel.lookupTestArgument) {
                // Real end-to-end lookup: segmentation + SQLite + results
                // screen (scrape the console for "[HCCR-LOOKUP]").
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedLookupTest()
                }
            } else if arguments.contains(RecognitionModel.traditionalLookupTestArgument) {
                // Same, but in Traditional mode: the traditional spelling is the
                // headword and the simplified one the alternate.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedTraditionalLookupTest()
                }
            } else if arguments.contains(RecognitionModel.detectHintTestArgument) {
                // Leave a mixed-script input on screen for a scripted
                // screenshot (hint line + locked picker + disabled Look up).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedDetectHintTest()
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
                Text("Offline HCCR · NCNN · INT8 · 简/繁")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            settingsButton
        }
    }

    /// Simplified/Traditional switch: which model recognizes the drawn
    /// character and which script the results screen treats as the headword.
    /// Manual only while the text box is empty — once there is text its script
    /// has been detected and the mode is locked to it, so the two scripts can
    /// never be mixed (see `RecognitionModel.canToggleMode`).
    private var scriptPicker: some View {
        Picker("Character script", selection: $model.script) {
            ForEach(ChineseScript.allCases) { script in
                Text(script.label).tag(script)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 520)
        .disabled(!model.canToggleMode)
        .accessibilityHint(model.canToggleMode
            ? ""
            : "Clear the text box to change the character script.")
    }

    /// Fixed-height slot under the text box for the input hint (mixed scripts,
    /// non-Chinese text). The blank placeholder keeps the canvas geometry
    /// constant whether or not the hint is showing — the drawing surface must
    /// never resize under the pen.
    private var inputHintView: some View {
        Text(model.inputHint ?? " ")
            .font(.caption)
            .foregroundStyle(model.inputHint == nil ? .clear : Color.orange)
            .lineLimit(1)
            .frame(maxWidth: 520, alignment: .leading)
            .accessibilityHidden(model.inputHint == nil)
    }

    /// Settings entry point — a fixed-size gear in the header corner, the
    /// spot the latency chip used to occupy (the numbers moved to
    /// SettingsView's Diagnostics section). Constant size, so the header —
    /// and with it the canvas geometry — never changes.
    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            Image(systemName: "gearshape")
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Settings")
    }

    /// Editable output text box: tapped candidates land here and the user can
    /// freely correct the result afterwards (normal TextField behaviour).
    /// The keyboard can be dismissed with the chevron button, the Return/done
    /// key, by tapping the background, or by tapping the canvas (which is
    /// locked while the keyboard is up).
    private var textInput: some View {
        HStack(spacing: 8) {
            // Typing and pasting are the only edits that auto-detect the script
            // and set the mode — the setter routes them through
            // `textFieldDidChange` (candidate taps call `select` instead).
            TextField("Edit recognized text", text: Binding(
                get: { model.typedText },
                set: { model.textFieldDidChange($0) }))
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

    /// Candidate cards and the status line share one panel — the panel is the
    /// only part of the layout whose height depends on app state, so it is
    /// pinned to exactly one card high (see `candidateCard`) and the canvas
    /// above it can never be resized by results arriving. A resize would
    /// re-interpret the strokes already on the canvas in a new coordinate
    /// space, and at the fractional canvas size it used to produce it also
    /// rasterized a garbage edge (see `RasterCanvas`).
    ///
    /// Tapping a card puts it in the text box and clears the canvas, but the row
    /// stays put so a different card can still be tapped (which swaps the
    /// character). While there is nothing to show, the status line takes the
    /// same place.
    private var resultPanel: some View {
        ZStack(alignment: .leading) {
            // Invisible prototype: fixes the slot to exactly one card high in
            // every state, including while there are no candidates at all.
            candidateCard(for: Candidate(character: "中", probability: 1))
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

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
                                candidateCard(for: candidate)
                            }
                        }
                        // Measure the cards *before* the centering inset is
                        // added, so the inset itself can never change the
                        // measurement.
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
        }
        .padding()
        .frame(maxWidth: 520)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.systemBackground))
        )
    }

    /// One candidate card, extracted so `resultPanel` can lay out an invisible
    /// prototype of it to pin the panel's height.
    private func candidateCard(for candidate: Candidate) -> some View {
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
            // Nothing to look up when the box is empty, and mixed/non-Chinese
            // text has no meaningful script to render results in (the hint
            // above says why).
            .disabled(!model.canLookup)
        }
        .frame(maxWidth: 520)
    }
}

#Preview {
    ContentView()
}


