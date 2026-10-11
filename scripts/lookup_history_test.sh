#!/usr/bin/env bash
# Host-side unit test for the lookup history behind the settings screen
# (LookupHistoryStore): newest-first order, move-to-front dedup, the 50-entry
# cap, clear, the UserDefaults persistence round trip and the corrupt-data
# fallback. Compiles the production hanviet/Segmenter.swift,
# hanviet/ScriptDetector.swift and hanviet/LookupHistory.swift unchanged, so
# the code under test is exactly what the app ships.
#
#   scripts/lookup_history_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_lookup_history_test"

swiftc -O hanviet/Segmenter.swift \
  hanviet/ScriptDetector.swift \
  hanviet/LookupHistory.swift \
  tests/lookup_history_test.swift -o "$OUT"

exec "$OUT"
