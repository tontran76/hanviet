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
    @Published var collector = StrokeCollector()
    @Published var candidates: [Candidate] = []
    @Published var latencyMs: Double?
    @Published var preprocessMs: Double?
    @Published var inferenceMs: Double?
    @Published var isRecognizing = false
    @Published var status: String = "Draw a Chinese character"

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

    func clear() {
        collector.clear()
        candidates = []
        latencyMs = nil
        preprocessMs = nil
        inferenceMs = nil
        status = "Draw a Chinese character"
    }

    /// Called by DrawingCanvas after the debounce window elapses.
    func recognizeSettled() {
        guard let engine else { return }
        guard !collector.strokes.isEmpty else {
            candidates = []
            latencyMs = nil
            status = "Draw a Chinese character"
            return
        }
        guard let image = CanvasRenderer.image(for: collector.strokes,
                                               size: canvasSize,
                                               strokeWidth: 18) else {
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
        guard outcome.success else {
            status = "Recognition failed"
            candidates = []
            return
        }
        latencyMs = outcome.latencyMs
        preprocessMs = outcome.preprocessMs
        inferenceMs = outcome.inferenceMs

        guard outcome.hasInk else {
            candidates = []
            status = "Canvas is blank"
            return
        }
        candidates = outcome.candidates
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
}

struct ContentView: View {
    @StateObject private var model = RecognitionModel()

    var body: some View {
        VStack(spacing: 16) {
            header
            canvas
            resultPanel
            Spacer(minLength: 0)
            controls
        }
        .padding()
        .background(Color(.systemGroupedBackground))
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains(RecognitionModel.autoTestArgument) {
                // Give GeometryReader time to publish the canvas size first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    model.runAutomatedStrokeTest()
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

    private var canvas: some View {
        GeometryReader { geo in
            DrawingCanvas(collector: $model.collector,
                          strokeWidth: 18,
                          onSettled: {
                              model.canvasSize = geo.size
                              model.recognizeSettled()
                          })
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

    private var resultPanel: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 20) {
                Text(model.candidates.first?.character ?? "?")
                    .font(.system(size: 84, weight: .regular))
                    .frame(width: 110, height: 110)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(.tertiarySystemBackground)))
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if model.isRecognizing {
                        ProgressView().controlSize(.small)
                    }
                }
                Spacer()
            }

            if !model.candidates.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.candidates) { candidate in
                            VStack(spacing: 4) {
                                Text(candidate.character)
                                    .font(.title2)
                                Text(candidate.percentText)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color(.secondarySystemBackground))
                            )
                        }
                    }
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
                model.recognizeSettled()
            } label: {
                Label("Recognize", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.collector.strokes.isEmpty || model.isRecognizing)
        }
        .frame(maxWidth: 520)
    }
}

#Preview {
    ContentView()
}


