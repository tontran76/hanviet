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
