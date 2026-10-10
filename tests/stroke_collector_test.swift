//
//  stroke_collector_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/StrokeCollector.swift unchanged and
//  verifies stroke separation, spacing filtering, clear semantics, and the
//  `RasterPen` width rule the recognizer depends on.
//  Run with: scripts/stroke_collector_test.sh
//

import CoreGraphics
import Foundation

private var failures = 0

private func expect(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok  - \(message)")
    } else {
        failures += 1
        print("  FAIL- \(message)")
    }
}

@main
struct StrokeCollectorTest {
    static func main() {
        // -------------------------------------------------------------------
        print("1) Two sequential strokes must stay separate (the reported bug)")
        // -------------------------------------------------------------------
        var collector = StrokeCollector()

        // Stroke 1: horizontal run, ends at (90, 0).
        for i in 0..<10 {
            collector.add(CGPoint(x: CGFloat(i) * 10, y: 0))
        }
        collector.endStroke()

        // Stroke 2: starts at (100, 0) — a *natural continuation* of stroke 1.
        // The old flag-based logic appended this point to stroke 1, drawing
        // a connecting line between the two strokes.
        collector.add(CGPoint(x: 100, y: 0))
        for i in 1..<10 {
            collector.add(CGPoint(x: 100, y: CGFloat(i) * 10))
        }
        collector.endStroke()

        expect(collector.strokes.count == 2,
               "strokes.count == 2 (got \(collector.strokes.count))")
        expect(collector.strokes.first?.points.count == 10,
               "stroke 1 has exactly its own 10 points (got \(collector.strokes.first?.points.count ?? -1))")
        expect(collector.strokes.first?.points.last == CGPoint(x: 90, y: 0),
               "stroke 1 ends at its own last point (90, 0)")
        expect(collector.strokes.last?.points.first == CGPoint(x: 100, y: 0),
               "stroke 2 starts fresh at (100, 0), not merged into stroke 1")
        expect(collector.strokes.last?.points.count == 10,
               "stroke 2 has 10 points (got \(collector.strokes.last?.points.count ?? -1))")

        // ---------------------------------------------------------------
        print("2) Sub-spacing jitter is dropped while extending a stroke")
        // ---------------------------------------------------------------
        var jitter = StrokeCollector()
        jitter.add(CGPoint(x: 0, y: 0))
        jitter.add(CGPoint(x: 0.3, y: 0))   // < 0.75 pt -> ignored
        jitter.add(CGPoint(x: 0.6, y: 0))   // < 0.75 pt from (0,0) -> ignored
        jitter.add(CGPoint(x: 5, y: 0))     // kept
        expect(jitter.strokes.count == 1 && jitter.strokes[0].points.count == 2,
               "only points >= minimumPointSpacing are kept (got \(jitter.strokes[0].points.count))")

        // ---------------------------------------------------------------
        print("3) First point of a new stroke is never dropped, even right on top of the previous stroke")
        // ---------------------------------------------------------------
        jitter.endStroke()
        jitter.add(CGPoint(x: 5.1, y: 0))   // 0.1 pt from stroke 1's end -> still opens stroke 2
        expect(jitter.strokes.count == 2,
               "a new stroke opens regardless of proximity (got \(jitter.strokes.count))")
        expect(jitter.strokes[1].points.count == 1,
               "new stroke's first point bypasses the spacing filter")

        // ---------------------------------------------------------------
        print("4) clear() resets everything, including any active stroke")
        // ---------------------------------------------------------------
        jitter.add(CGPoint(x: 6, y: 0))     // extend stroke 2 while "finger down"
        jitter.clear()
        expect(jitter.strokes.isEmpty && !jitter.isActivelyDrawing,
               "clear() empties strokes and closes the active stroke")
        jitter.add(CGPoint(x: 1, y: 1))
        expect(jitter.strokes.count == 1 && jitter.strokes[0].points.count == 1,
               "collector is usable again after clear()")

        // ---------------------------------------------------------------
        print("5) endStroke() with no active stroke is a safe no-op")
        // ---------------------------------------------------------------
        var idle = StrokeCollector()
        idle.endStroke()
        idle.add(CGPoint(x: 2, y: 2))
        expect(idle.strokes.count == 1, "stray endStroke does not corrupt state")

        // ---------------------------------------------------------------
        print("6) RasterPen caps the pen relative to the drawn character")
        // ---------------------------------------------------------------
        // The recognizer sees the ink cropped and scaled to a 56 px square, so
        // only the pen width *relative to the character* survives — a flat 14 pt
        // pen is 12 % of a character written at a third of the canvas, which is
        // where both models start failing (中 → 申). Small ink must therefore be
        // rasterized with a proportionally thinner pen.
        func box(_ longest: CGFloat) -> [Stroke] {
            [Stroke(points: [CGPoint(x: 20, y: 20),
                             CGPoint(x: 20 + longest, y: 20 + longest)])]
        }

        let cap: CGFloat = 14
        let small = RasterPen.width(for: box(120), cap: cap)   // 1/3 of a 370 pt canvas
        expect(abs(small - 120 * RasterPen.maxFractionOfInk) < 0.001,
               "small ink gets 5 % of its longer side (got \(small))")
        expect(small < cap, "…which is thinner than the drawn pen (\(small) < \(cap))")

        let large = RasterPen.width(for: box(370), cap: cap)   // fills the canvas
        expect(large == cap,
               "ink that spans the canvas keeps the full pen (got \(large))")

        // Exactly at the crossover (cap / maxFractionOfInk = 280 pt) the cap
        // stops binding and nothing changes.
        expect(RasterPen.width(for: box(280), cap: cap) == cap,
               "280 pt ink is the crossover and still uses the full pen")
        expect(RasterPen.width(for: box(279), cap: cap) < cap,
               "just below the crossover the pen is thinned")

        // Degenerate ink must not produce a hairline or a divide-by-zero: a dot
        // and a mark shorter than the pen keep the drawn width.
        expect(RasterPen.width(for: [Stroke(points: [CGPoint(x: 5, y: 5)])], cap: cap) == cap,
               "a single-point dot keeps the drawn pen width")
        expect(RasterPen.width(for: box(3), cap: cap) == cap,
               "ink shorter than the pen keeps the drawn pen width")
        expect(RasterPen.width(for: [], cap: cap) == cap,
               "no ink at all keeps the drawn pen width")

        // A wide-but-short mark is judged by its *longer* side, matching how
        // preprocess.c scales the crop to 56 px.
        let wide = RasterPen.width(for: [Stroke(points: [CGPoint(x: 0, y: 0),
                                                         CGPoint(x: 200, y: 10)])],
                                   cap: cap)
        expect(abs(wide - 200 * RasterPen.maxFractionOfInk) < 0.001,
               "a wide, short mark is measured on its longer side (got \(wide))")

        // ---------------------------------------------------------------
        print("7) RasterCanvas rounds the bitmap up to whole pixels")
        // ---------------------------------------------------------------
        // `UIGraphicsImageRenderer` allocates ceil(size) pixels, so a fractional
        // canvas (the layout really produces 339.33 pt) would otherwise leave
        // its last row and column unpainted — dark pixels that preprocess.c
        // would take for ink (a small 中 came back as 斑).
        let fractional = RasterCanvas.pixelSize(for: CGSize(width: 339.33, height: 339.33))
        expect(fractional == CGSize(width: 340, height: 340),
               "fractional canvas rounds up to whole pixels (got \(fractional))")
        expect(RasterCanvas.pixelSize(for: CGSize(width: 370, height: 370))
               == CGSize(width: 370, height: 370),
               "an already-whole canvas is unchanged")
        expect(RasterCanvas.pixelSize(for: CGSize(width: 339.33, height: 200.5))
               == CGSize(width: 340, height: 201),
               "rounding is per axis")

        // Aspect ratio is preserved, and only the long edge is capped.
        let huge = RasterCanvas.pixelSize(for: CGSize(width: 1000, height: 500))
        expect(huge.width == RasterCanvas.maxDimension && huge.height == 384,
               "the long edge is capped at 768 and the ratio preserved (got \(huge))")

        // A degenerate size must not divide by zero.
        expect(RasterCanvas.pixelSize(for: .zero) == .zero,
               "a zero canvas stays zero")

        if failures > 0 {
            print("STROKE COLLECTOR TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL STROKE COLLECTOR TESTS PASSED")
    }
}

