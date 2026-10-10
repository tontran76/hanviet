//
//  DrawingCanvas.swift
//  hanviet
//
//  Layer 1 — SwiftUI drawing surface.
//
//  * Pure SwiftUI `Canvas` + `DragGesture` (no UIKit view wrapping) so drawing
//    stays on the main actor at 60 fps; only stroke points are stored.
//  * On touch-lift a debounce timer (200 ms) fires `onSettled`, which lets
//    ContentView rasterize the strokes to a `UIImage` and dispatch inference
//    to a background queue — the UI never blocks on the model.
//  * While `isLocked` (the text box owns the keyboard) touches do not create
//    strokes: the first touch only asks the owner to dismiss the keyboard, and
//    the whole gesture is swallowed. No stroke can therefore ever span a
//    keyboard-driven resize of the canvas.
//  * `CanvasRenderer.image(for:size:)` reproduces what the user sees (white
//    paper, black round-cap strokes) for the native preprocessing, with one
//    deliberate difference: the rasterized pen is capped at
//    `RasterPen.maxFractionOfInk` of the ink, because the model sees the pen
//    *relative to the character* — see `RasterPen` and docs/BUILD.md §3.6.
//

import SwiftUI
import UIKit

/// Converts strokes into the `UIImage` fed to the native engine.
enum CanvasRenderer {
    static func image(for strokes: [Stroke], size: CGSize, strokeWidth: CGFloat) -> UIImage? {
        guard size.width > 1, size.height > 1, !strokes.isEmpty else { return nil }

        // Whole-pixel bitmap (see `RasterCanvas.pixelSize`: a fractional canvas
        // size would otherwise leave the last row/column unpainted, and those
        // dark pixels would be mistaken for ink).
        let renderSize = RasterCanvas.pixelSize(for: size)

        // The pen is drawn at `strokeWidth` on screen but rasterized at the
        // width the recognizer expects for this drawing's size — see `RasterPen`
        // (a flat pen is too thick relative to a small character, which used to
        // turn 中 into 申).
        let penWidth = RasterPen.width(for: strokes, cap: strokeWidth)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1  // raw pixels == logical size; avoids double scaling
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: renderSize, format: format)
        let widthScale = renderSize.width / size.width
        let heightScale = renderSize.height / size.height

        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: renderSize))

            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.setFillColor(UIColor.black.cgColor)
            cg.setLineWidth(penWidth * widthScale)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                if stroke.points.count == 1 {
                    // Single tap: a round dot (a zero-length line may not fill).
                    let r = penWidth * widthScale / 2
                    let cx = first.x * widthScale
                    let cy = first.y * heightScale
                    cg.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
                    continue
                }
                cg.move(to: CGPoint(x: first.x * widthScale, y: first.y * heightScale))
                for point in stroke.points.dropFirst() {
                    cg.addLine(to: CGPoint(x: point.x * widthScale, y: point.y * heightScale))
                }
                cg.strokePath()
            }
        }
    }
}

struct DrawingCanvas: View {
    @Binding var collector: StrokeCollector
    var strokeWidth: CGFloat = 18
    /// Invoked ~200 ms after the finger lifts (debounced) — start inference here.
    var onSettled: () -> Void = {}
    /// True while the text box owns the keyboard. Touches are then swallowed by
    /// `onRequestUnlock` instead of being recorded, so a stroke can never span
    /// a keyboard-driven layout change (which would put its later points in a
    /// different coordinate space and land it in the wrong place).
    var isLocked: Bool = false
    /// Asked exactly once per locked touch: the owner should resign focus.
    var onRequestUnlock: () -> Void = {}

    /// Debounce task, restarted on every touch-lift.
    @State private var debounce: Task<Void, Never>?
    /// Set on the first touch of a locked gesture and cleared when it lifts, so
    /// the rest of *that* gesture stays swallowed even after focus is resigned.
    @State private var unlockTapActive = false

    private let debounceNanoseconds: UInt64 = 200_000_000  // 0.2 s

    var body: some View {
        Canvas { context, size in
            drawGuides(in: &context, size: size)
            for stroke in collector.strokes {
                draw(stroke, in: &context)
            }
        }
        .gesture(dragGesture)
        .overlay {
            if isLocked {
                lockOverlay
            }
        }
        .accessibilityLabel("Handwriting canvas")
    }

    /// Shown while the keyboard is up: explains why drawing is paused.
    /// `allowsHitTesting` keeps every touch flowing to the Canvas underneath.
    private var lockOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.title)
            Text("Tap to dismiss the keyboard")
                .font(.subheadline)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).opacity(0.65))
        .allowsHitTesting(false)
    }

    // MARK: - Input

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if unlockTapActive || isLocked {
                    // Locked: never record a point. Ask for the keyboard to go
                    // away on the first touch, then swallow the whole gesture.
                    if !unlockTapActive {
                        unlockTapActive = true
                        onRequestUnlock()
                    }
                    return
                }
                // Note: no "isDrawing" flag here — StrokeCollector decides
                // stroke separation by active-stroke ID, so the first point of
                // a new touch always opens a new stroke (never extends the
                // previous one).
                debounce?.cancel()
                collector.add(value.location)
            }
            .onEnded { _ in
                let wasUnlockTap = unlockTapActive
                unlockTapActive = false
                guard !wasUnlockTap, !isLocked else { return }
                collector.endStroke()
                scheduleSettled()
            }
    }

    private func scheduleSettled() {
        debounce?.cancel()
        debounce = Task { @MainActor in
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard !Task.isCancelled else { return }
            onSettled()
        }
    }

    // MARK: - Rendering (mirrors CanvasRenderer exactly)

    private func drawGuides(in context: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var guides = Path()
        guides.move(to: CGPoint(x: 0, y: center.y))
        guides.addLine(to: CGPoint(x: size.width, y: center.y))
        guides.move(to: CGPoint(x: center.x, y: 0))
        guides.addLine(to: CGPoint(x: center.x, y: size.height))
        guides.move(to: .zero)
        guides.addLine(to: CGPoint(x: size.width, y: size.height))
        guides.move(to: CGPoint(x: size.width, y: 0))
        guides.addLine(to: CGPoint(x: 0, y: size.height))
        context.stroke(guides, with: .color(.gray.opacity(0.25)),
                       style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
    }

    private func draw(_ stroke: Stroke, in context: inout GraphicsContext) {
        guard let first = stroke.points.first else { return }
        if stroke.points.count == 1 {
            let radius = strokeWidth / 2
            let rect = CGRect(x: first.x - radius, y: first.y - radius,
                              width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(.black))
            return
        }
        var path = Path()
        path.move(to: first)
        for point in stroke.points.dropFirst() {
            path.addLine(to: point)
        }
        context.stroke(path, with: .color(.black),
                       style: StrokeStyle(lineWidth: strokeWidth,
                                          lineCap: .round,
                                          lineJoin: .round))
    }
}

