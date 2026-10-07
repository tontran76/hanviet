#!/usr/bin/env bash
# Host-side unit test for the stroke separation logic.
# Compiles the production hanviet/StrokeCollector.swift unchanged, so the code
# under test is exactly what the app ships.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_stroke_collector_test"
swiftc -O hanviet/StrokeCollector.swift tests/stroke_collector_test.swift -o "$OUT"
exec "$OUT"
