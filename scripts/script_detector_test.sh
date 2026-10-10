#!/usr/bin/env bash
# Host-side unit test for the simplified/traditional input classification
# (ScriptDetector) that gates the app's Look up button and auto-syncs the
# Simplified/Traditional switch. Compiles the production
# hanviet/Segmenter.swift and hanviet/ScriptDetector.swift unchanged, so the
# code under test is exactly what the app ships.
#
#   scripts/script_detector_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_script_detector_test"

swiftc -O hanviet/Segmenter.swift \
  hanviet/ScriptDetector.swift \
  tests/script_detector_test.swift -o "$OUT"

exec "$OUT"
