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
//  * `CanvasRenderer.image(for:size:)` reproduces what the user *drew* (white
//    paper, black round-cap strokes at the drawn pen width) for the native
//    preprocessing — see docs/BUILD.md §3.6 for what that pen width means to
//    the recognizer. That raster never follows the appearance; only the
//    on-screen palette does (`CanvasPalette`), so a dark canvas still feeds the
//    engine the white-paper/black-ink image it was trained on.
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

        // The raster uses the pen the user draws with — no width adjustment.
        // `preprocess.c` crops to the ink and scales it to 56 px, so the model
        // sees the pen *relative to the character*; a very small drawing is
        // therefore rasterized with a proportionally thick pen. Measured over
        // 100 neutral characters that only starts to matter below ~25 % of the
        // canvas (see docs/BUILD.md §3.6).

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
            cg.setLineWidth(strokeWidth * widthScale)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                if stroke.points.count == 1 {
                    // Single tap: a round dot (a zero-length line may not fill).
                    let r = strokeWidth * widthScale / 2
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

/// On-screen colors of the drawing surface.
///
/// Only what the *user* sees follows the appearance: `CanvasRenderer` keeps
/// rasterizing white paper + black ink whatever the scheme is, because that is
/// what the engine was trained on (docs/BUILD.md §3.6). In dark mode the paper
/// becomes a raised near-black surface and the ink near-white — a dark canvas
/// that kept black ink would show nothing at all.
enum CanvasPalette {
    /// The paper: `Color.white` in light mode; in dark mode a shade above the
    /// page (`systemGroupedBackground`, i.e. pure black), so the canvas still
    /// reads as a raised card.
    static func paper(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color(white: 0.12) : .white
    }

    /// The ink: black in light mode, near-white in dark mode (pure white on a
    /// near-black page is harsher than black on white).
    static func ink(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color(white: 0.94) : .black
    }

    /// The four dashed guide strokes. The light-mode gray disappears into the
    /// dark paper, so dark mode uses translucent white at a similar contrast.
    static func guides(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.22) : Color.gray.opacity(0.25)
    }

    /// Drop shadow behind the paper. A black shadow has nothing to darken on the
    /// dark page, so it is dropped there and the paper's border
    /// (`Color(.separator)`) does the separating instead.
    static func shadow(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .clear : .black.opacity(0.08)
    }
}

struct DrawingCanvas: View {
    @Binding var collector: StrokeCollector
    /// Defaults to the same constant the rasterizer uses, so a call site that
    /// forgets to pass one cannot make the on-screen stroke differ from the ink
    /// the model is fed.
    var strokeWidth: CGFloat = RecognitionModel.strokeWidth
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

    /// The appearance the paper and ink follow (`CanvasPalette`). Reading it as
    /// an environment value re-renders the canvas when the system switches
    /// scheme, so a canvas drawn in light mode is re-inked in dark mode.
    @Environment(\.colorScheme) private var colorScheme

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
        context.stroke(guides, with: .color(CanvasPalette.guides(for: colorScheme)),
                       style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
    }

    private func draw(_ stroke: Stroke, in context: inout GraphicsContext) {
        guard let first = stroke.points.first else { return }
        let ink = CanvasPalette.ink(for: colorScheme)
        if stroke.points.count == 1 {
            let radius = strokeWidth / 2
            let rect = CGRect(x: first.x - radius, y: first.y - radius,
                              width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(ink))
            return
        }
        var path = Path()
        path.move(to: first)
        for point in stroke.points.dropFirst() {
            path.addLine(to: point)
        }
        context.stroke(path, with: .color(ink),
                       style: StrokeStyle(lineWidth: strokeWidth,
                                          lineCap: .round,
                                          lineJoin: .round))
    }
}

