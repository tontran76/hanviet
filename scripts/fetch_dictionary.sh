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
#
# Sources for CVDICT.u8 (first match wins):
#   1. $CVDICT_DIR/CVDICT.u8            local CVDICT checkout (no download)
#   2. GitHub (raw, default branch main) cached in third_party/CVDICT/
#
# Requires python3 (macOS ships one). The generator lives in this repo:
# scripts/gen_sqlite.py.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/Dictionary/dictionary.db"
CACHE="third_party/CVDICT"                 # gitignored via third_party/
U8_URL="${CVDICT_URL:-https://raw.githubusercontent.com/ph0ngp/CVDICT/main/CVDICT.u8}"

UPDATE=0
for arg in "$@"; do
  case "$arg" in
    --update|-u) UPDATE=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg (see --help)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to refresh from upstream)"
  exit 0
fi

# --- 1. Locate CVDICT.u8 ----------------------------------------------------
if [[ -n "${CVDICT_DIR:-}" ]]; then
  U8="$CVDICT_DIR/CVDICT.u8"
  if [[ ! -f "$U8" ]]; then
    echo "error: $U8 not found (CVDICT_DIR=$CVDICT_DIR)" >&2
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