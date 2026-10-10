#!/usr/bin/env bash
# Host-side unit test for the input segmentation (Segmenter) and dictionary
# (DictionaryDatabase, LookupSession)
# logic — including the display-form pinyin, Hán-Việt readings and
# frequent-word lists the consolidated entries table carries, and the rule
# that places a box's other-script spellings (AlternateForms).
# Compiles the production hanviet/Segmenter.swift,
# hanviet/ScriptDetector.swift,
# hanviet/DictionaryDatabase.swift and hanviet/LookupSession.swift
# unchanged, so the code under test is exactly what the app ships.
#
#   scripts/segmenter_test.sh
#
# If hanviet/Dictionary/dictionary.db exists, its key list is exported and the
# real-CVDICT assertions run too (segmentation quality, readings, frequent
# words). The path is passed as the first positional argument (empty string =
# missing).
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_segmenter_test"

if [[ -f hanviet/Dictionary/dictionary.db ]]; then
  DB_PATH="$PWD/hanviet/Dictionary/dictionary.db"
  echo "dictionary: $DB_PATH ($(sqlite3 "$DB_PATH" 'SELECT COUNT(*) FROM entries;') entries)"
else
  DB_PATH=""
  echo "dictionary: not found — fixture-only run (scripts/fetch_dictionary.sh)"
fi

swiftc -O hanviet/Segmenter.swift \
  hanviet/ScriptDetector.swift \
  hanviet/DictionaryDatabase.swift \
  hanviet/LookupSession.swift tests/segmenter_test.swift -o "$OUT"

exec "$OUT" "$DB_PATH"