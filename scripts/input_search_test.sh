#!/usr/bin/env bash
# Host-side test for typed pinyin / Hán-Việt input (InputSearch +
# DictionaryDatabase.candidates), the candidate sheet's data side.
#
#   1. the key normalisation the build applies to
#      entries.pinyin_key / entries.hanviet_key is mirrored exactly in Swift
#      (diacritics, tone digits, ü spellings, đ, separators);
#   2. the queries the sheet runs against the bundled dictionary.db resolve
#      the readings a user is likely to type — exact match first, corpus
#      frequency next — and never return a spelling twice or above the input
#      cap.
#
#   scripts/input_search_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_input_search_test"
DB="hanviet/Dictionary/dictionary.db"

[[ -f "$DB" ]] || {
  echo "not ok - $DB missing (run scripts/fetch_dictionary.sh)"
  exit 1
}
echo "dictionary: $DB ($(sqlite3 "$DB" 'SELECT COUNT(*) FROM entries;') entries)"

for column in pinyin_key hanviet_key freq; do
  COUNT="$(sqlite3 "$DB" "SELECT COUNT($column) FROM entries;")"
  [[ "$COUNT" -gt 100000 ]] || {
    echo "not ok - entries.$column is empty ($COUNT rows) — regenerate the"
    echo "         database: scripts/fetch_dictionary.sh --update"
    exit 1
  }
done
echo "  ok  - search columns present (pinyin_key, hanviet_key, freq)"

swiftc -O hanviet/Segmenter.swift hanviet/ScriptDetector.swift \
  hanviet/InputSearch.swift hanviet/DictionaryDatabase.swift \
  tests/input_search_test.swift -o "$OUT"

exec "$OUT" "$PWD/$DB"
