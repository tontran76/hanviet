#!/usr/bin/env bash
# Copies the CVDICT SQLite dictionary into the app bundle sources.
#
# Source of truth is the CVDICT repo (~/git/CVDICT by default, override with
# CVDICT_DIR), where gen_sqlite.py turns CVDICT.u8 into dictionary.db. The
# resulting 15 MB binary is gitignored (same policy as third_party/): it is
# fetched, never committed.
#
# Usage: scripts/fetch_dictionary.sh
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${CVDICT_DIR:-$HOME/git/CVDICT}"
DST="hanviet/Dictionary/dictionary.db"

if [[ ! -f "$SRC/CVDICT.u8" ]]; then
  echo "error: CVDICT.u8 not found in $SRC (set CVDICT_DIR to the CVDICT repo)" >&2
  exit 1
fi

if [[ ! -f "$SRC/dictionary.db" ]]; then
  echo "dictionary.db missing in $SRC — running gen_sqlite.py"
  (cd "$SRC" && python3 gen_sqlite.py)
fi

mkdir -p "$(dirname "$DST")"
cp "$SRC/dictionary.db" "$DST"
echo "installed $DST ($(du -h "$DST" | cut -f1 | tr -d ' '))"