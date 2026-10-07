//
//  stroke_collector_test.swift
//  hanviet (host-side unit test — not shipped with the app)
//
//  Compiles the production hanviet/StrokeCollector.swift unchanged and
//  verifies stroke separation, spacing filtering, and clear semantics.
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

        if failures > 0 {
            print("STROKE COLLECTOR TESTS FAILED: \(failures) failure(s)")
            exit(1)
        }
        print("ALL STROKE COLLECTOR TESTS PASSED")
    }
}

