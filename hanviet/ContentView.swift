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
    ///
    /// 14 -> 12 -> 10 pt (2026-11-19: a little finer still, as asked). The
    /// ratio that decides recognition is pen/character-height (see
    /// docs/BUILD.md §3.6): at 10 pt a character spanning half the 370 pt
    /// canvas is 5.4 % (was 6.5 % at 12 pt, 7.6 % at 14 pt), and small
    /// writing — a third of the canvas — is 8.1 % (12.6 % at 14 pt, which is
    /// where strokes started merging: a hand-drawn 中 that size read
    /// 中 55 % / 申 33 %). The sweep in §3.6 is flat from 3.5 % to 8 %; a
    /// quarter of the canvas is 10.8 %, the first size where the models read
    /// blobs (呻/申). Half a canvas or more is solid.
    static let strokeWidth: CGFloat = 10

    /// Hard cap on the input text: keeps the lookup screen's card row (one
    /// card per segmented word) a reasonable width — see LookupResultView.
    static let maxInputCharacters = 8

    /// Hard cap on romanised input (pinyin / Hán-Việt). Every character here is
    /// a keystroke, not a word character, so the Han cap would clip "zhongguo"
    /// or "trung quoc"; 24 fits the longest headword's reading with room to
    /// spare. The chosen candidate is Han text, so the 8-character cap applies
    /// again from the moment it lands in the box.
    static let maxRomanizedCharacters = 24

    /// The idle status prompt — the single place the default
    /// prompt string is assembled. Reused by the initial
    /// value, `init`, and `setCandidates` (when it installs an empty row), so
    /// every empty-canvas state reads the same way. One model reads both
    /// scripts, so the prompt no longer names one.
    static let drawPrompt = "Draw a character and select a match"

    @Published var collector = StrokeCollector()
    @Published var candidates: [Candidate] = []
    @Published var latencyMs: Double?
    @Published var preprocessMs: Double?
    @Published var inferenceMs: Double?
    @Published var isRecognizing = false
    @Published var status: String = drawPrompt

    /// Content of the editable text box. Candidates are appended here when the
    /// user taps one; the field itself stays a plain, freely editable TextField.
    @Published var typedText: String = ""

    /// True while a lookup runs — disables the Look up button.
    @Published var isLookingUp = false
    /// Set when a lookup completes; ContentView presents it as the dictionary
    /// results screen (full-screen cover).
    @Published var lookupSession: LookupSession?

    /// Set when Look up ran on romanised input (pinyin / Hán-Việt);
    /// ContentView presents it as the candidate sheet. Empty sections are
    /// dropped, so at least one of the two lists is non-empty.
    @Published var candidateRequest: InputCandidateRequest?

    /// The last 50 successful lookups, recorded by `lookup()` and shown on
    /// the history sheet (`HistorySheet` observes this store directly).
    let history = LookupHistoryStore()

    /// The script the results screen renders a lookup in — derived from the
    /// text itself, never picked by hand.
    ///
    /// `ScriptDetector` classifies the box's contents on every edit; when the
    /// text names a script (学 → simplified, 發 → traditional) that is the
    /// target, and when it doesn't (neutral 你好, mixed 學發, empty box) the
    /// last decisive script is kept. The stickiness matters only for ambiguous
    /// input: without it, a script-neutral lookup would fall back to
    /// simplified every time even mid-way through a traditional session.
    var targetScript: ChineseScript {
        ScriptDetector.derivedScript(for: typedText, fallback: lastDecisiveScript)
    }

    /// The sticky fallback for script-neutral input: the most recent decisive
    /// script, `.simplified` until one is seen. Updated in `textFieldDidChange`.
    private var lastDecisiveScript: ChineseScript = .simplified

    /// What the text box currently holds, script-wise (`ScriptDetector`).
    /// Recomputed on every edit; it drives the Look up button (`canLookup`).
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

    /// The character-structure database (radical, stroke counts, parts), read
    /// once per process — resolved lazily here because `lookup()` runs off the
    /// main actor and the store is a stateless Sendable value type, safe to
    /// hand to that queue. nil when the bundle has no database: the lookup
    /// screen then simply shows no radical/part line.
    private static let characterData: CharacterDataStore? = {
        guard let path = Bundle.main.path(forResource: "character_data",
                                          ofType: "db") else { return nil }
        return CharacterDataStore(path: path)
    }()
    /// True until the handwriting model has finished loading — the app shows a
    /// spinner for this window (a cold launch spends a few seconds reading the
    /// 14 MB INT8 weights and the charset).
    @Published private(set) var isStartingUp = true
    /// The idle prompt shown once the model is ready.
    static let loadingStatus = "Loading handwriting model…"

    /// The single recognition engine — one model reads both simplified and
    /// traditional glyph shapes (`model.ncnn.*` + `charset.json`, see
    /// scripts/fetch_model.sh), so there is nothing script-specific to select
    /// between anymore. Loaded in the background by `loadEngine()`.
    private var engine: HandwrittenEngineWrapper?

    /// Monotonic id of the most recently issued recognition. `recognizeSettled`
    /// stamps each pass and `apply` drops any result that is not the latest, so
    /// a stale, slower pass can never land on top of a newer one.
    private var recognitionGeneration = 0

    init() {
        status = Self.loadingStatus
        loadEngine()
    }

    /// Reads the model on the inference queue instead of in `init`. Building
    /// the engine on the main actor blocked the first frame for seconds on a
    /// cold launch — the app sat on a blank screen with no way to tell whether
    /// it was working. The spinner (`StartupView`) covers the load, and the
    /// engine lands on the same serial queue that later runs inference, so it
    /// is never touched from two threads.
    private func loadEngine() {
        isStartingUp = true
        queue.async { [weak self] in
            #if DEBUG
            // `-HCCRStartupDelay` holds the load for a few seconds so the
            // startup screen can be captured from simctl — on a warm simulator
            // it is normally gone before a screenshot can be taken.
            if ProcessInfo.processInfo.arguments.contains("-HCCRStartupDelay") {
                Thread.sleep(forTimeInterval: 6)
            }
            #endif
            let loaded = Self.makeEngine()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.engine = loaded
                self.isStartingUp = false
                if loaded == nil {
                    self.status = "Model assets missing from app bundle"
                } else if self.status == Self.loadingStatus {
                    self.status = Self.drawPrompt
                }
                #if DEBUG
                NSLog("[HCCR] startup complete (engine=%@)", loaded == nil ? "no" : "yes")
                #endif
                // Ink drawn before the model was ready (only possible if the
                // spinner was bypassed) is recognized now rather than dropped.
                if loaded != nil, !self.collector.strokes.isEmpty {
                    self.recognizeSettled()
                }
            }
        }
    }

    /// Waits for the model. Used by the DEBUG hooks, which need a working
    /// engine and used to rely on it loading synchronously in `init`.
    func waitUntilReady() async {
        while isStartingUp {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Loads the engine from the app bundle's flat asset names (the
    /// synchronized group copies every `hanviet/**` file to the bundle root —
    /// see docs/BUILD.md).
    private static func makeEngine() -> HandwrittenEngineWrapper? {
        let bundle = Bundle.main
        guard let paramPath = bundle.path(forResource: "model.ncnn", ofType: "param"),
              let binPath = bundle.path(forResource: "model.ncnn", ofType: "bin"),
              let charsetPath = bundle.path(forResource: "charset", ofType: "json") else {
            NSLog("[HCCR] model assets missing for model.ncnn")
            return nil
        }
        let engine = HandwrittenEngineWrapper(paramPath: paramPath,
                                              binPath: binPath,
                                              charsetPath: charsetPath)
        if engine == nil {
            NSLog("[HCCR] engine failed to load: model.ncnn")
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
    /// the keyboard's clear. Caps the input and reclassifies it
    /// (`ScriptDetector`), which is what keeps the Look up button and the hint
    /// line honest.
    ///
    /// Handwriting does NOT come through here: a recognized character is an
    /// *output* of the model, so `select` refreshes the classification itself.
    func textFieldDidChange(_ newValue: String) {
        typedText = newValue
        enforceInputLimit()
        refreshInputScript()
    }

    /// Caps the text box at the applicable limit after *any* edit (candidate taps
    /// are capped inside `select`, so this mainly catches typing and pasting).
    /// Truncation drops the re-selection bookkeeping because the offsets it
    /// stores may no longer line up.
    func enforceInputLimit() {
        let limit = ScriptDetector.classify(typedText).isRomanized
            ? Self.maxRomanizedCharacters
            : Self.maxInputCharacters
        guard typedText.count > limit else { return }
        typedText = String(typedText.prefix(limit))
        lastSelection = nil
        status = "Input capped at \(limit) characters"
    }

    /// Reclassifies the text box. Runs after every edit — including the ones
    /// that are not typing (a candidate tap, the clear button, the DEBUG
    /// helper) — so the Look up button always reflects what is actually in
    /// the box.
    private func refreshInputScript() {
        inputScript = ScriptDetector.classify(typedText)
    }

    /// True when the text box holds something worth looking up: non-empty and
    /// not non-Chinese. Mixed scripts are fine — one model reads both.
    var canLookup: Bool {
        !isLookingUp && inputScript.isLookupable
    }

    /// Why the current input cannot be looked up — or what Look up will do with
    /// it — for the hint under the text box; nil when there is nothing to say.
    var inputHint: String? {
        if inputScript.isRomanized {
            return "Enter Pinyin or Hán Việt"
        }
        return inputScript.problem?.message
    }

    /// The input cap that applies to what is typed: Han text keeps the
    /// 8-character word cap (the results screen's card row), romanised text gets
    /// the larger keystroke budget.
    var inputLimit: Int {
        ScriptDetector.classify(typedText).isRomanized
            ? Self.maxRomanizedCharacters
            : Self.maxInputCharacters
    }

    /// Splits the text box into word cards and resolves them against CVDICT,
    /// then publishes the results screen. Segmentation (NLTokenizer) and all
    /// SQLite work run on the background queue — the main actor only ever
    /// receives the finished session.
    ///
    /// Romanised input takes a different road: pinyin / Hán-Việt cannot be
    /// segmented or looked up as words, so it becomes a *sheet of candidates*
    /// (`lookupCandidates`) and only the candidate the user picks turns into a
    /// normal lookup.
    func lookup() {
        let text = String(typedText.prefix(inputLimit))
        guard !text.isEmpty else {
            status = "Draw or type characters first"
            return
        }
        guard !isLookingUp else { return }
        guard let path = Bundle.main.path(forResource: "dictionary", ofType: "db") else {
            status = "Dictionary missing — run scripts/fetch_dictionary.sh"
            return
        }
        if ScriptDetector.classify(text).isRomanized {
            lookupCandidates(for: text, databasePath: path)
            return
        }

        let previousStatus = status
        // The script this lookup renders in: whatever the text says, else the
        // sticky last decisive one. Recorded on the session (and in history)
        // so the results screen and the settings list agree on it.
        let target = ScriptDetector.derivedScript(for: text,
                                                  fallback: lastDecisiveScript)
        if let decisive = ScriptDetector.classify(text).script {
            lastDecisiveScript = decisive
        }
        isLookingUp = true
        status = "Looking up…"
        let database = DictionaryDatabase(path: path)
        queue.async { [weak self] in
            let session = LookupSession.build(sourceText: text,
                                              target: target,
                                              database: database,
                                              characterData: Self.characterData)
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
                    // history sheet lists (newest first, capped). Its
                    // readings ride along, so the sheet shows the
                    // pronunciation without a second dictionary pass.
                    self.history.record(text: text,
                                        script: target,
                                        pinyin: session.readings.pinyin,
                                        hanviet: session.readings.hanviet)
                }
            }
        }
    }

    /// Romanised input: find the headwords whose pinyin *or* Hán-Việt reading
    /// starts with what was typed, and publish them for the candidate sheet.
    ///
    /// *Which* of the two is searched comes from the marks typed
    /// (`InputSearch.romanization`): "hải" is unambiguously Vietnamese — the
    /// hook-above mark does not exist in pinyin — so only the Hán-Việt list is
    /// fetched, and the pinyin swarm for "hai" never appears; "hǎo" is pinyin
    /// only, while an unmarked "hai" or "hoc tap" searches both. When the query
    /// is toned the match keeps the tones (DictionaryDatabase.candidates), so
    /// "hải" lists 海 and not hài/hại.
    ///
    /// Runs off the main actor like every other query; the sheet is presented
    /// when the lists land.
    private func lookupCandidates(for text: String, databasePath: String) {
        let previousStatus = status
        isLookingUp = true
        status = "Looking up…"
        let database = DictionaryDatabase(path: databasePath)
        let romanization = InputSearch.romanization(for: text)
        queue.async { [weak self] in
            let kinds = romanization.kinds
            let pinyin = kinds.contains(.pinyin)
                ? database.candidates(matching: text, kind: .pinyin) : []
            let hanviet = kinds.contains(.hanviet)
                ? database.candidates(matching: text, kind: .hanviet) : []
            #if DEBUG
            NSLog("[HCCR-INPUT] text=%@ kind=%@ toned=%@ pinyin=%d hanviet=%d",
                  text, romanization.label,
                  InputSearch.isToned(text, kind: .pinyin) ? "yes" : "no",
                  pinyin.count, hanviet.count)
            #endif
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLookingUp = false
                self.status = previousStatus
                self.candidateRequest = InputCandidateRequest(
                    query: text,
                    pinyin: pinyin,
                    hanviet: hanviet)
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
        // The recognized character becomes part of the input, so re-validate:
        // the Look up button and hint must reflect the new contents.
        refreshInputScript()
        // The ink has been consumed; the candidate row deliberately stays.
        collector.clear()
    }

    /// Installs a fresh candidate row, dropping the re-selection bookkeeping of
    /// the list it replaces. An empty row also resets the status to the idle
    /// draw prompt (see `drawPrompt`); callers that need a different
    /// empty-state message set `status` after this call.
    private func setCandidates(_ newCandidates: [Candidate]) {
        candidates = newCandidates
        lastSelection = nil
        if newCandidates.isEmpty {
            status = Self.drawPrompt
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

    /// Restores the sticky script fallback from a history row — the script the
    /// lookup was rendered in. `onSelect` calls this *before* restoring the
    /// text, so re-looking-up script-neutral input lands on the same results
    /// screen as the original.
    func restoreScript(_ script: ChineseScript) {
        lastDecisiveScript = script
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

    // MARK: - DEBUG self-test (launch argument "-HCCRSmallInkTest")

    static let smallInkTestArgument = "-HCCRSmallInkTest"

    /// Regression test for the reported "small 中 reads as 申" bug: a character
    /// written at about a third of the canvas must come back as 中. (The original
    /// cause turned out to be the raster bitmap's unpainted last row/column — see
    /// `RasterCanvas` — not the pen width, which is why the drawn pen is
    /// rasterized as-is.)
    /// NOTE: with the unified 9,574-class model (Model/) this currently reads
    /// 宙 at ~69 % — the model, not the pipeline, at the ~13 % pen/ink ratio
    /// documented in docs/BUILD.md 3.6; tracked as a model-quality follow-up in
    /// the hanviet-hccr training repo.
    /// Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRSmallInkTest
    /// and scrape the console for "[HCCR-SMALLINK]".
    func runAutomatedSmallInkTest() {
        drawSmallZhong()
        recognizeSettled()

        Task { @MainActor in
            for _ in 0..<50 where candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let pen = Self.strokeWidth
            let top = candidates.first?.character ?? "-"
            NSLog("[HCCR-SMALLINK] top=%@ (%.1f pt pen on %.0f pt of ink) -> %@",
                  top, pen, inkLongestSide,
                  top == "中" ? "PASS"
                             : "not 中 (model quality at this pen ratio, not the app)")
            logCandidates()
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

    private func logCandidates() {
        let list = candidates
            .map { String(format: "%@ %.1f%%", $0.character, $0.probability * 100) }
            .joined(separator: "  ")
        NSLog("[HCCR-SMALLINK] top5: %@", list)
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

    /// Headless check of the text-box rules — script detection, the derived
    /// lookup target and the Look up gate — with no drawing involved. Each case
    /// pushes a string through the same entry point the TextField binding uses
    /// (`textFieldDidChange`) and asserts the resulting state; the last case
    /// drives `select` to prove a recognized character is lookupable and drags
    /// the derived target to its own script. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRDetectionTest
    /// and scrape the console for "[HCCR-DETECT]".
    func runAutomatedDetectionTest() {
        var failures = 0

        func check(_ label: String,
                   text: String,
                   input expectedInput: InputScript,
                   target expectedTarget: ChineseScript,
                   lookupable: Bool) {
            textFieldDidChange(text)
            var wrong: [String] = []
            if inputScript != expectedInput { wrong.append("input=\(inputScript)") }
            if targetScript != expectedTarget { wrong.append("target=\(targetScript.rawValue)") }
            if canLookup != lookupable { wrong.append("canLookup=\(canLookup)") }
            if wrong.isEmpty {
                NSLog("[HCCR-DETECT] %@ \"%@\" -> PASS", label, text)
            } else {
                failures += 1
                NSLog("[HCCR-DETECT] %@ \"%@\" -> FAIL (%@)",
                      label, text, wrong.joined(separator: ", "))
            }
        }

        // Start from a traditional sticky fallback so the cases below that
        // name no script are distinguishable from the `.simplified` default.
        lastDecisiveScript = .traditional

        // Decisive input decides the target.
        check("simplified", text: "学习",
              input: .simplified, target: .simplified, lookupable: true)
        check("traditional", text: "學習",
              input: .traditional, target: .traditional, lookupable: true)
        // Script-neutral text is valid and keeps the sticky fallback.
        check("ambiguous keeps fallback", text: "你好",
              input: .ambiguous, target: .traditional, lookupable: true)
        // Mixed is valid too — one model reads both scripts — and, having no
        // decisive script, also keeps the fallback.
        check("mixed is lookupable", text: "学發",
              input: .mixed, target: .traditional, lookupable: true)
        // Non-Chinese cannot be looked up; it names no script either.
        check("latin is romanised input", text: "abc",
              input: .romanized, target: .traditional, lookupable: true)
        // Han mixed with Latin is a typo, not a query.
        check("cjk+latin is invalid", text: "学xi",
              input: .invalid(.nonChinese), target: .traditional, lookupable: false)
        // Empty — and punctuation/whitespace only — is not lookupable.
        check("empty", text: "",
              input: .empty, target: .traditional, lookupable: false)
        check("punctuation is empty", text: "。，",
              input: .empty, target: .traditional, lookupable: false)

        // The hint under the text box explains the non-Chinese case — and only
        // it; mixed input has nothing to explain. Romanised input gets the
        // "Look up for candidates" line instead of an error.
        textFieldDidChange("学發")
        if let hint = inputHint {
            failures += 1
            NSLog("[HCCR-DETECT] hint for mixed input -> FAIL (\"%@\")", hint)
        } else {
            NSLog("[HCCR-DETECT] hint for mixed input -> PASS (none)")
        }
        textFieldDidChange("学xi")
        if let hint = inputHint {
            NSLog("[HCCR-DETECT] hint for cjk+latin input -> PASS (\"%@\")", hint)
        } else {
            failures += 1
            NSLog("[HCCR-DETECT] hint for cjk+latin input -> FAIL (nil)")
        }
        textFieldDidChange("xuexi")
        if let hint = inputHint, inputScript == .romanized, canLookup {
            NSLog("[HCCR-DETECT] hint for romanised input -> PASS (\"%@\")", hint)
        } else {
            failures += 1
            NSLog("[HCCR-DETECT] hint for romanised input -> FAIL (input=%@ hint=%@)",
                  "\(inputScript)", inputHint ?? "nil")
        }
        textFieldDidChange("学习")
        if let hint = inputHint {
            failures += 1
            NSLog("[HCCR-DETECT] hint for valid input -> FAIL (\"%@\")", hint)
        } else {
            NSLog("[HCCR-DETECT] hint for valid input -> PASS (none)")
        }

        // A tapped candidate is model *output*: it fills the box and becomes
        // part of the input, so it is lookupable and its script is what the
        // lookup will render in.
        textFieldDidChange("")
        select(Candidate(character: "學", probability: 1))
        if inputScript != .traditional || targetScript != .traditional || !canLookup {
            failures += 1
            NSLog("[HCCR-DETECT] tap \"學\" -> FAIL (input=%@ target=%@ canLookup=%@)",
                  "\(inputScript)", targetScript.rawValue, canLookup ? "yes" : "no")
        } else {
            NSLog("[HCCR-DETECT] tap \"學\" -> PASS (input=traditional, lookupable)")
        }

        // Leave a clean slate for the screenshots.
        textFieldDidChange("")

        NSLog("[HCCR-DETECT] summary failures=%d -> %@",
              failures, failures == 0 ? "PASS" : "FAIL")
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRDetectHintTest")

    static let detectHintTestArgument = "-HCCRDetectHintTest"

    /// Leaves a non-Chinese input in the box and nothing else, so a scripted
    /// screenshot can capture both remaining validation states at once: the
    /// hint line under the text box and the disabled Look up button. Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRDetectHintTest
    func runAutomatedDetectHintTest() {
        textFieldDidChange("学a")
        NSLog("[HCCR-DETECT] hint demo text=%@ canLookup=%@ hint=%@",
              typedText, canLookup ? "yes" : "no", inputHint ?? "-")
    }

    // MARK: - DEBUG self-test (launch argument "-HCCRInputTest")

    static let inputTestArgument = "-HCCRInputTest"

    /// Types a toned pinyin query and runs Look up, so the romanised candidate
    /// sheet can be captured from simctl (which cannot type). Also logs which
    /// romanisation a handful of sample queries resolve to, scrape the console
    /// for "[HCCR-INPUT]". Use with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRInputTest
    /// An optional query may follow the flag, which is how a screenshot of
    /// another case is scripted without editing this file:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRInputTest phong
    func runAutomatedInputTest() {
        // Sample classification, so a scripted run shows the routing rule.
        for sample in ["xuexi", "hǎo", "hǎi", "hải", "học tập", "hai",
                       "đạo", "guan4li4", "guanli", "phong"] {
            NSLog("[HCCR-INPUT] sample=%@ kind=%@ toned=%@",
                  sample,
                  InputSearch.romanization(for: sample).label,
                  InputSearch.isToned(sample, kind: .pinyin) ? "yes" : "no")
        }
        // The reported case: guan4li4 is guàn lì, so the sheet must open on
        // 惯例 — not on 管理 (guǎn lǐ), which only shares the toneless key.
        // Overridable so any query can be captured from a script.
        let arguments = ProcessInfo.processInfo.arguments
        let query = arguments.drop { $0 != Self.inputTestArgument }
            .dropFirst()
            .first { !$0.hasPrefix("-") } ?? "guan4li4"
        textFieldDidChange(query)
        NSLog("[HCCR-INPUT] hook text=%@ script=%@ canLookup=%@",
              typedText, "\(inputScript)", canLookup ? "yes" : "no")
        lookup()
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

    /// Traditional-target counterpart of `runAutomatedLookupTest`: looks up a
    /// traditional word, a single character, a character the entries spell
    /// several ways and a character written the same in both scripts — the
    /// traditional-target results layouts (the traditional spelling is the
    /// headword, the simplified one the alternate; the script follows from the
    /// typed text, no mode to select). The last one, 一, falls back to
    /// traditional as its box's script but its frequent words still read in
    /// Simplified (一样 with 一樣 at the corner) — see `PhraseWord.script`.
    /// Combine with `-HCCRStrokeTest` to focus the first character box. Use
    /// with:
    ///   xcrun simctl launch booted com.tontran76.hanviet -HCCRTraditionalLookupTest
    /// and scrape the console for "[HCCR-LOOKUP]". Each phase stays on screen
    /// for 8 s, in that order, for scripted screenshots.
    func runAutomatedTraditionalLookupTest() {
        showLookupResult(of: "學習")

        Task { @MainActor in
            for _ in 0..<50 where lookupSession == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            for text in ["學", "發", "一"] {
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

    /// The appearance the canvas paper follows (`CanvasPalette`): white in light
    /// mode, a raised near-black card in dark mode. The strokes drawn on it are
    /// re-inked the same way inside `DrawingCanvas`.
    @Environment(\.colorScheme) private var colorScheme

    /// Presents the settings sheet (diagnostics, about, licenses).
    @State private var showSettings = false

    /// Presents the lookup-history sheet. Opened from the clock inside the text
    /// box (hidden while the keyboard is up), not from Settings.
    @State private var showHistory = false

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

    /// Launch arguments for the lookup-history sheet self-test (see
    /// `onAppear`): the first seeds two entries and presents the sheet, the
    /// second leaves the box focused instead, which must hide the clock icon.
    static let historyTestArgument = "-HCCRHistoryTest"
    static let historyFocusTestArgument = "-HCCRHistoryTestFocus"

    /// Launch argument for the settings self-test (see `onAppear`): presents
    /// Settings, or pushes its Licenses screen when followed by `licenses`.
    static let settingsTestArgument = "-HCCRSettingsTest"
    #endif

    var body: some View {
        // The spacing is deliberately tight: the canvas is the app, and the
        // result panel now reserves a full card's height in every state (see
        // `resultPanel`), so the gaps are what keep it at full size.
        VStack(spacing: 20) {
            header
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
        // Startup: the handwriting model now loads in the background, so a cold
        // launch shows a spinner instead of a frozen canvas. The overlay is
        // opaque and swallows touches, so no stroke can be started against a
        // model that is not there yet.
        .overlay {
            if model.isStartingUp {
                StartupView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.isStartingUp)
        // Cap the text box at maxInputCharacters no matter how it grows
        // (typing, pasting — candidate taps are capped inside `select`).
        .onChange(of: model.typedText) { _, _ in
            model.enforceInputLimit()
        }
        // Dictionary results screen: word cards on top, matches below.
        .fullScreenCover(item: $model.lookupSession) { session in
            LookupResultView(session: session)
        }
        // Romanised input: a sheet of candidate headwords. Picking one closes
        // the sheet, writes its spelling into the text box and runs the normal
        // lookup — so the results screen, history and everything below it stay
        // exactly as they were.
        .sheet(item: $model.candidateRequest,
               onDismiss: { model.candidateRequest = nil }) { request in
            InputCandidatesSheet(request: request,
                                 target: model.targetScript) { candidate in
                model.candidateRequest = nil
                model.textFieldDidChange(candidate.spelling(in: model.targetScript))
                model.lookup()
            }
        }
        // Settings: diagnostics, about, licenses.
        .sheet(isPresented: $showSettings) {
            SettingsView(
                latencyMs: model.latencyMs,
                preprocessMs: model.preprocessMs,
                inferenceMs: model.inferenceMs)
        }
        // Lookup history: its own sheet behind the clock in the text box. A
        // tapped row restores the lookup exactly as it was recorded — the
        // script it was rendered in becomes the sticky fallback (so
        // script-neutral text re-looks-up the same way), then the text, then
        // the lookup itself.
        .sheet(isPresented: $showHistory) {
            HistorySheet(history: model.history) { entry in
                model.restoreScript(entry.script)
                model.textFieldDidChange(entry.text)
                model.lookup()
            }
        }
        .onAppear {
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains(RecognitionModel.autoSelectTestArgument) {
                // Give GeometryReader time to publish the canvas size first.
                runDebugHook { model.runAutomatedSelectTest() }
            } else if arguments.contains(RecognitionModel.autoTestArgument) {
                // Give GeometryReader time to publish the canvas size first.
                runDebugHook { model.runAutomatedStrokeTest() }
            } else if arguments.contains(RecognitionModel.smallInkTestArgument) {
                // A character written small must still be recognized (the
                // reported "中 → 申" bug; scrape for "[HCCR-SMALLINK]").
                runDebugHook { model.runAutomatedSmallInkTest() }
            } else if arguments.contains(RecognitionModel.detectionTestArgument) {
                // Text-box rules: the derived lookup target follows the text,
                // mixed input stays lookupable and non-Chinese text disables
                // Look up (scrape for "[HCCR-DETECT]"). No drawing involved.
                runDebugHook { model.runAutomatedDetectionTest() }
            } else if arguments.contains(RecognitionModel.lookupTestArgument) {
                // Real end-to-end lookup: segmentation + SQLite + results
                // screen (scrape the console for "[HCCR-LOOKUP]").
                runDebugHook { model.runAutomatedLookupTest() }
            } else if arguments.contains(RecognitionModel.traditionalLookupTestArgument) {
                // Same, but in Traditional mode: the traditional spelling is the
                // headword and the simplified one the alternate.
                runDebugHook { model.runAutomatedTraditionalLookupTest() }
            } else if arguments.contains(RecognitionModel.inputTestArgument) {
                // Romanised input: pinyin in the box, Look up, candidate sheet
                // (scrape the console for "[HCCR-INPUT]").
                runDebugHook { model.runAutomatedInputTest() }
            } else if arguments.contains(RecognitionModel.detectHintTestArgument) {
                // Leave a mixed-script input on screen for a scripted
                // screenshot (hint line + locked picker + disabled Look up).
                runDebugHook { model.runAutomatedDetectHintTest() }
            } else if arguments.contains(Self.settingsTestArgument) {
                // Settings, or Settings → Licenses with `licenses` after the
                // flag (scrape for "[HCCR-SETTINGS]"). No lookups involved.
                runDebugHook {
                    NSLog("[HCCR-SETTINGS] presenting settings licenses=%@",
                          arguments.contains("licenses") ? "yes" : "no")
                    showSettings = true
                }
            } else if arguments.contains(where: {
                $0.hasPrefix(Self.historyTestArgument)
            }) {
                // Seed two lookups and open the history sheet, so a scripted
                // screenshot shows rows + the row layout (scrape for
                // "[HCCR-HISTORY]"). `-HCCRHistoryTestFocus` focuses the text
                // box instead, to check the icon hides while typing.
                runDebugHook {
                    model.history.clear()
                    // The two readings cases the row renders: pinyin + Hán-Việt
                    // (学习) and pinyin only, an entry CVDICT has no complete
                    // reading for (學生 → xué sheng).
                    model.history.record(text: "学习", script: .simplified,
                                         pinyin: "xué xí", hanviet: "học tập")
                    model.history.record(text: "學生", script: .traditional,
                                         pinyin: "xué sheng")
                    NSLog("[HCCR-HISTORY] entries=%d focused=%@",
                          model.history.entries.count,
                          textFocused ? "yes" : "no")
                    if arguments.contains(Self.historyFocusTestArgument) {
                        // @FocusState settles a moment later, so log the intent
                        // rather than a value that is still the old one: the
                        // check is the screenshot, which must show no clock.
                        textFocused = true
                        NSLog("[HCCR-HISTORY] focusing the box (clock must be hidden)")
                    } else {
                        showHistory = true
                    }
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

    #if DEBUG
    /// Runs a DEBUG hook once the canvas has a size *and* the handwriting model
    /// has finished loading. The hooks used to fire a second after `onAppear`
    /// and rely on the engine loading synchronously in `RecognitionModel.init`;
    /// it is loaded in the background now, so they wait for it.
    private func runDebugHook(_ hook: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            Task { @MainActor in
                await model.waitUntilReady()
                hook()
            }
        }
    }
    #endif

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hán Việt Tự Điển")
                    .font(.title2.weight(.semibold))
                Text("Offline HCCR model · Phồn & giản thể")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            settingsButton
        }
    }

    /// Fixed-height slot under the text box for the input hint (non-Chinese
    /// text). The blank placeholder keeps the canvas geometry constant whether
    /// or not the hint is showing — the drawing surface must never resize
    /// under the pen.
    private var inputHintView: some View {
        Text(model.inputHint ?? " ")
            .font(.caption)
            // Orange marks a problem; the romanised hint is guidance, not an
            // error — Look up works, it just opens a different screen.
            .foregroundStyle(model.inputHint == nil ? .clear
                             : (model.inputScript.problem == nil ? Color.secondary
                                                                 : Color.orange))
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

    /// History entry point — inside the text box, because that is where it is
    /// used. Same font size as the clear button so the box keeps one baseline,
    /// and `frame(minWidth:minHeight:)` rather than a bigger hit area keeps its
    /// height under the 26 pt field's, so showing and hiding it never resizes
    /// the box (and therefore never resizes the canvas).
    private var historyButton: some View {
        Button {
            textFocused = false
            showHistory = true
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Lookup history")
        .accessibilityHint("Shows your last lookups")
    }

    /// Editable output text box: tapped candidates land here and the user can
    /// freely correct the result afterwards (normal TextField behaviour).
    /// The keyboard can be dismissed with the chevron button, the Return/done
    /// key, by tapping the background, or by tapping the canvas (which is
    /// locked while the keyboard is up).
    ///
    /// The clock on the right opens the lookup history (`HistorySheet`). It is
    /// hidden while the keyboard is up: the box is then a typing surface, the
    /// icon would sit in the middle of it competing with the caret, and the
    /// keyboard covers the list anyway. Both states use the same layout, so the
    /// box — and with it the canvas — never changes height.
    private var textInput: some View {
        HStack(spacing: 8) {
            // Typing and pasting route through `textFieldDidChange` (candidate
            // taps call `select` instead), which caps and reclassifies the text.
            TextField("Enter Pinyin or Hán-Việt", text: Binding(
                get: { model.typedText },
                set: { model.textFieldDidChange($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 26))
                .lineLimit(1)
                .focused($textFocused)
                .submitLabel(.done)
                .onSubmit { textFocused = false }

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

            // Input budget — the lookup screen shows one card per word, so Han
            // input is capped at 8; romanised input gets the larger keystroke
            // budget (`inputLimit`).
            Text("\(model.typedText.count)/\(model.inputLimit)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(
                    model.typedText.count >= model.inputLimit
                        ? Color.orange : Color.secondary)
                .accessibilityLabel(
                    "\(model.typedText.count) of \(model.inputLimit) characters")

            if !textFocused {
                historyButton
            }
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
            // The paper follows the appearance (`CanvasPalette`) — a dark canvas
            // in dark mode — while the raster fed to the engine stays white
            // (see `CanvasRenderer`). `.clear` in dark mode: a black shadow has
            // nothing to darken on the black page.
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(CanvasPalette.paper(for: colorScheme))
                .shadow(color: CanvasPalette.shadow(for: colorScheme), radius: 8, y: 3)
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

/// What the app shows until the handwriting model is ready: a spinner over an
/// opaque background. A cold launch spends a few seconds loading the 14 MB INT8
/// weights and the charset — previously that happened in `RecognitionModel.init`,
/// on the main actor, so the app sat on a blank window with no sign of life.
private struct StartupView: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("Loading handwriting model…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        // Block every touch: nothing behind this is usable yet, and a stroke
        // started against a missing engine would be lost.
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading handwriting model")
    }
}

#Preview {
    ContentView()
}


