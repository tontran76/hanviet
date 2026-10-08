#!/usr/bin/env bash
# Installs the stroke-order animation database into the app sources:
#
#   hanviet/StrokeData/stroke_data.db   <- committed, so a fresh clone builds
#
# stroke_data.db IS checked into the hanviet repo (like dictionary.db and
# model.ncnn.bin): the build must not depend on Python or the network, and
# stroke animation must work fully offline. This script exists to REGENERATE
# the database when a new hanzi-writer-data release should be picked up:
#
#   scripts/fetch_stroke_data.sh            # no-op when the db is present
#   scripts/fetch_stroke_data.sh --update   # re-download + regenerate
#
# Source: the npm tarball hanzi-writer-data@2.0.0 (9,521 character JSON files,
# derived from Make Me a Hanzi), cached in the gitignored
# third_party/hanzi-writer-data/. Requires python3 (macOS ships one); the
# generator lives in this repo: scripts/gen_stroke_db.py.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/StrokeData/stroke_data.db"
CACHE="third_party/hanzi-writer-data"          # gitignored via third_party/
VERSION="2.0.0"
TGZ_URL="https://registry.npmjs.org/hanzi-writer-data/-/hanzi-writer-data-${VERSION}.tgz"

UPDATE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to regenerate from upstream)"
  exit 0
fi

# --- 1. Fetch + extract the npm tarball -------------------------------------
mkdir -p "$CACHE"
TGZ="$CACHE/hanzi-writer-data-${VERSION}.tgz"
if [[ "$UPDATE" -eq 1 || ! -f "$TGZ" ]]; then
  echo "downloading $TGZ_URL"
  curl -fL --retry 3 --retry-delay 2 -o "$TGZ.part" "$TGZ_URL"
  mv "$TGZ.part" "$TGZ"
fi
DATA="$CACHE/package"
if [[ "$UPDATE" -eq 1 || ! -d "$DATA" ]]; then
  rm -rf "$DATA"
  tar -xzf "$TGZ" -C "$CACHE"                  # npm tarballs unpack into package/
fi
echo "source: $DATA"

# --- 2. Generate (atomically: build next to the target, then rename) --------
mkdir -p "$(dirname "$DB")"
TMP="$DB.tmp"
rm -f "$TMP"
python3 scripts/gen_stroke_db.py "$DATA" "$TMP"
mv "$TMP" "$DB"

CHARS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM strokes;')"
echo "installed $DB ($(du -h "$DB" | cut -f1 | tr -d ' '), $CHARS characters)"
