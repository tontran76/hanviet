#!/usr/bin/env bash
# Host-side unit test for the input segmentation (Segmenter), pinyin
# formatting (Pinyin), Hán-Việt reading (HanVietStore) and dictionary
# (DictionaryDatabase) logic.
# Compiles the production hanviet/Segmenter.swift, hanviet/Pinyin.swift,
# hanviet/DictionaryDatabase.swift, hanviet/HanVietStore.swift and
# hanviet/LookupSession.swift unchanged, so the code under test is
# exactly what the app ships.
#
#   scripts/segmenter_test.sh
#
# If hanviet/Dictionary/dictionary.db exists, its key list is exported and the
# real-CVDICT assertions run too (segmentation quality check). If
# hanviet/HanVietData/hanviet.db exists (scripts/fetch_hanviet.sh), the
# Hán-Việt assertions run as well. Both paths are passed as positional
# arguments (empty string = missing).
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

if [[ -f hanviet/HanVietData/hanviet.db ]]; then
  HANVIET_DB_PATH="$PWD/hanviet/HanVietData/hanviet.db"
  echo "hanviet:    $HANVIET_DB_PATH ($(sqlite3 "$HANVIET_DB_PATH" 'SELECT COUNT(*) FROM hanviet;') readings)"
else
  HANVIET_DB_PATH=""
  echo "hanviet:    not found — fixture-only run (scripts/fetch_hanviet.sh)"
fi

swiftc -O hanviet/Segmenter.swift hanviet/Pinyin.swift \
  hanviet/DictionaryDatabase.swift hanviet/HanVietStore.swift \
  hanviet/LookupSession.swift tests/segmenter_test.swift -o "$OUT"

exec "$OUT" "$DB_PATH" "$HANVIET_DB_PATH"