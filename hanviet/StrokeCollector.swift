//
//  StrokeCollector.swift
//  hanviet
//
//  Stroke assembly logic for the drawing canvas — extracted from the gesture
//  handler so it can be unit-tested on the host (scripts/stroke_collector_test.sh)
//  exactly as the app compiles it. Deliberately Foundation/CoreGraphics only.
//
//  Stroke separation contract:
//    * `add(_:)` extends the *active* stroke, identified by UUID — never by
//      "is the last stroke non-empty", which previously merged stroke #2 into
//      stroke #1 because the gesture set its drawing flag before the first
//      point of the new stroke arrived.
//    * `endStroke()` (finger lift) closes the active stroke; the next `add`
//      always begins a brand-new stroke, regardless of proximity to the
//      previous stroke's final point.
//    * while extending, points closer than `minimumPointSpacing` to the
//      previous point are dropped (sub-pixel jitter) — but the *first* point
//      of a new stroke is never dropped.
//

import CoreGraphics
import Foundation

/// One pen stroke: an ordered list of points in canvas-local coordinates.
struct Stroke: Identifiable, Equatable, Sendable {
    let id: UUID
    var points: [CGPoint]

    init(points: [CGPoint] = []) {
        self.id = UUID()
        self.points = points
    }
}

/// Accumulates touch points into separated strokes.
struct StrokeCollector: Equatable, Sendable {
    /// Points closer than this (points) to the previous point are ignored.
    var minimumPointSpacing: CGFloat = 0.75

    private(set) var strokes: [Stroke] = []
    private var activeStrokeID: UUID?

    var isEmpty: Bool { strokes.isEmpty }
    /// True while a finger is down (a stroke is being extended).
    var isActivelyDrawing: Bool { activeStrokeID != nil }

    /// Feed one touch point. Starts a new stroke when none is active.
    mutating func add(_ point: CGPoint) {
        if let id = activeStrokeID, let index = strokes.firstIndex(where: { $0.id == id }) {
            // Extending the active stroke: drop sub-pixel jitter.
            guard let previous = strokes[index].points.last,
                  hypot(point.x - previous.x, point.y - previous.y) >= minimumPointSpacing else {
                return
            }
            strokes[index].points.append(point)
        } else {
            // No active stroke -> this point opens a brand-new stroke. Its
            // first point bypasses the spacing filter on purpose.
            let stroke = Stroke(points: [point])
            activeStrokeID = stroke.id
            strokes.append(stroke)
        }
    }

    /// Finger lifted: close the active stroke. The next `add` starts a new one.
    mutating func endStroke() {
        activeStrokeID = nil
    }

    /// Remove everything (Clear button); also closes any active stroke.
    mutating func clear() {
        strokes.removeAll(keepingCapacity: false)
        activeStrokeID = nil
    }
}

/// Size of the bitmap the drawing canvas rasterizes into.
///
/// Lives here — with the stroke geometry rather than in the drawing view — so
/// the rule stays host-testable (`scripts/stroke_collector_test.sh`).
enum RasterCanvas {
    /// Render size cap (pixels on the long edge). The C preprocessing crops and
    /// downsamples to 64×64 anyway; 768 px keeps rasterization well under 1 ms.
    static let maxDimension: CGFloat = 768

    /// The pixel size to rasterize a `size`-point canvas at: the long edge is
    /// capped at `maxDimension`, the aspect ratio is preserved, and the result
    /// is rounded **up** to whole pixels.
    ///
    /// The rounding is not cosmetic. The layout hands the canvas fractional
    /// sizes (339.33 pt, say) while `UIGraphicsImageRenderer` still allocates
    /// `ceil` pixels, so filling a 339.33 pt rect leaves the last column and row
    /// **unpainted** — undefined memory, i.e. dark pixels. `preprocess.c` crops
    /// to the ink's bounding box, so those stray pixels became the "ink" and the
    /// real strokes were squeezed into a fraction of the 64×64 input (a small
    /// 中 came back as 斑). Rounding up makes the white fill cover the whole
    /// bitmap.
    static func pixelSize(for size: CGSize, max cap: CGFloat = maxDimension) -> CGSize {
        var result = size
        let longest = Swift.max(size.width, size.height)
        if longest > cap, longest > 0 {
            let scale = cap / longest
            result = CGSize(width: size.width * scale, height: size.height * scale)
        }
        return CGSize(width: result.width.rounded(.up),
                      height: result.height.rounded(.up))
    }
}

/// How thick to rasterize the ink before handing it to the recognizer.
///
/// Lives here — with the stroke geometry rather than in the drawing view — so
/// the rule stays host-testable (`scripts/stroke_collector_test.sh`).
///
/// The engine's input is the ink's *bounding box* scaled to a 56 px square
/// (`preprocess.c`), so what the model sees is the pen width **relative to the
/// character**, not in points — and that ratio decides recognition. Measured
/// over 24 common characters with the shipped models:
///
/// | pen / ink | 3.5 % | 5 % | 7 % | 9 % | 12 % | 16 % |
/// |---|---|---|---|---|---|---|
/// | simplified (3755) | 24/24 | 23/24 | 23/24 | 20/24 | 10/24 | 1/24 |
/// | traditional (4803) | 21/24 | 24/24 | 22/24 | 21/24 | 11/24 | 3/24 |
///
/// The strokes merge past ~9 % and the recognizer starts reading the blobs
/// (中 → 申, 口 → 田, 日 → 目). A flat `RecognitionModel.strokeWidth` (14 pt) is
/// 12 % of a character written at a third of the 370 pt canvas — squarely in
/// the broken range, and the reason a small drawing of 中 used to come back as
/// 申 in Simplified mode while Traditional still got it right.
enum RasterPen {
    /// Widest the rasterized pen may be, as a fraction of the ink's longer
    /// side. At 5 % both models sit in their best band (97–100 % over the 100
    /// neutral characters in the table above); the exact constant matters far
    /// less than not being in the 12 %+ range.
    static let maxFractionOfInk: CGFloat = 0.05

    /// The pen width to rasterize `strokes` with, given the width the user is
    /// drawing at (`cap`, in canvas points).
    ///
    /// Large drawings — anything at least `cap / maxFractionOfInk` across, i.e.
    /// ~76 % of the canvas — keep the full pen, so their rendering is unchanged.
    /// Smaller ink gets a proportionally thinner pen, which keeps the ratio the
    /// model sees in its good range no matter how small the user writes.
    ///
    /// Only the *rasterized* width is capped: the on-screen pen stays at `cap`
    /// for comfortable finger drawing (and a live cap would make the ink change
    /// thickness mid-stroke as the bounding box grows). The stroke centerlines —
    /// the shape being recognized — are identical either way.
    static func width(for strokes: [Stroke], cap: CGFloat) -> CGFloat {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for stroke in strokes {
            for point in stroke.points {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        guard minX <= maxX, minY <= maxY else { return cap }

        let longest = max(maxX - minX, maxY - minY)
        // Degenerate ink — a single dot, or a mark shorter than the pen itself:
        // the ratio is meaningless, keep the drawn width.
        guard longest > cap else { return cap }
        return min(cap, longest * maxFractionOfInk)
    }
}
