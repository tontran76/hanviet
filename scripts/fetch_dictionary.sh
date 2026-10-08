#!/usr/bin/env bash
# Installs the CVDICT dictionary database into the app sources:
#
#   hanviet/Dictionary/dictionary.db   <- committed, so a fresh clone builds
#
# dictionary.db IS checked into the hanviet repo (like model.ncnn.bin): the
# build must not depend on Python or the network. This script exists to
# REFRESH the database when upstream CVDICT publishes new entries:
#
#   scripts/fetch_dictionary.sh            # no-op when the db is present
#   scripts/fetch_dictionary.sh --update   # re-download CVDICT.u8 + regenerate
#   scripts/fetch_dictionary.sh --dir ~/git/CVDICT --update  # build from a
#                                          # local CVDICT checkout instead
#
# Sources for CVDICT.u8 (first match wins):
#   1. --dir <path>/CVDICT.u8         explicit local CVDICT checkout
#   2. $CVDICT_DIR/CVDICT.u8          same, supplied as an environment variable
#   3. GitHub (raw, default branch main) cached in third_party/CVDICT/
#
# Requires python3 (macOS ships one). The generator lives in this repo:
# scripts/gen_sqlite.py.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/Dictionary/dictionary.db"
CACHE="third_party/CVDICT"                 # gitignored via third_party/
U8_URL="${CVDICT_URL:-https://raw.githubusercontent.com/ph0ngp/CVDICT/main/CVDICT.u8}"

UPDATE=0
SOURCE_DIR="${CVDICT_DIR:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    --dir)
      if [[ $# -lt 2 ]]; then
        echo "error: --dir needs a path (see --help)" >&2
        exit 2
      fi
      SOURCE_DIR="$2"; shift 2 ;;
    --dir=*) SOURCE_DIR="${1#--dir=}"; shift ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to refresh from upstream)"
  exit 0
fi

# --- 1. Locate CVDICT.u8 ----------------------------------------------------
if [[ -n "$SOURCE_DIR" ]]; then
  U8="$SOURCE_DIR/CVDICT.u8"
  if [[ ! -f "$U8" ]]; then
    echo "error: $U8 not found (--dir $SOURCE_DIR)" >&2
    exit 1
  fi
  echo "source: local checkout $U8"
else
  mkdir -p "$CACHE"
  U8="$CACHE/CVDICT.u8"
  if [[ "$UPDATE" -eq 1 || ! -f "$U8" ]]; then
    echo "downloading $U8_URL"
    curl -fL --retry 3 --retry-delay 2 -o "$U8.part" "$U8_URL"
    mv "$U8.part" "$U8"
  fi
  echo "source: $U8"
fi

# --- 2. Generate (atomically: build next to the target, then rename) --------
mkdir -p "$(dirname "$DB")"
TMP="$DB.tmp"
rm -f "$TMP"
python3 scripts/gen_sqlite.py "$U8" "$TMP"
mv "$TMP" "$DB"

ROWS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM entries;')"
echo "installed $DB ($(du -h "$DB" | cut -f1 | tr -d ' '), $ROWS entries)"