#!/usr/bin/env bash
# Installs the character-structure database into the app sources:
#
#   hanviet/CharacterData/character_data.db   <- committed, so a fresh clone
#                                                builds with no Python and no
#                                                network
#
# The database carries, for every character the app can display, its radical
# (as the character writes it, with pinyin and Hán-Việt), its stroke counts
# and the parts it is made of (also with pinyin and Hán-Việt). It is checked
# into the repo like dictionary.db and stroke_data.db; this script exists to
# REGENERATE it when either upstream source, the CVDICT dictionary (which
# supplies the Hán-Việt readings) or the model charset changes:
#
#   scripts/fetch_character_data.sh            # no-op when the db is present
#   scripts/fetch_character_data.sh --update   # re-download + regenerate
#
# Sources, both cached in the gitignored third_party/:
#
#   IDS.TXT      BabelStone IDS for CJK Unified Ideographs
#                https://babelstone.co.uk/CJK/IDS.TXT
#                free for personal and commercial use, no attribution
#                required (see the file's own header)
#   Unihan.zip   Unicode Han Database (radical-stroke index, total strokes,
#                kMandarin readings) — Unicode License v3, commercial use
#                allowed with the notice in docs/BUILD.md
#
# Requires python3 (macOS ships one); the generator lives in this repo:
# scripts/gen_character_db.py.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/CharacterData/character_data.db"
DICT="hanviet/Dictionary/dictionary.db"
CHARSET="hanviet/Model/charset.json"
IDS_CACHE="third_party/babelstone-ids"        # gitignored via third_party/
UNIHAN_CACHE="third_party/unihan"
IDS_URL="https://babelstone.co.uk/CJK/IDS.TXT"
UNIHAN_VERSION="18.0.0"
UNIHAN_URL="https://www.unicode.org/Public/${UNIHAN_VERSION}/ucd/Unihan.zip"

UPDATE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to regenerate from upstream)"
  exit 0
fi

# The readings come from dictionary.db, which must be built first.
[[ -f "$DICT" ]] || {
  echo "error: $DICT missing — run scripts/fetch_dictionary.sh first" >&2
  exit 1
}
[[ -f "$CHARSET" ]] || {
  echo "error: $CHARSET missing — run scripts/fetch_model.sh first" >&2
  exit 1
}

# --- 1. Fetch both sources ------------------------------------------------
mkdir -p "$IDS_CACHE" "$UNIHAN_CACHE"
IDS="$IDS_CACHE/IDS.TXT"
UNIHAN="$UNIHAN_CACHE/Unihan.zip"
if [[ "$UPDATE" -eq 1 || ! -f "$IDS" ]]; then
  echo "downloading $IDS_URL"
  curl -fL --retry 3 --retry-delay 2 -o "$IDS.part" "$IDS_URL"
  mv "$IDS.part" "$IDS"
fi
if [[ "$UPDATE" -eq 1 || ! -f "$UNIHAN" ]]; then
  echo "downloading $UNIHAN_URL"
  curl -fL --retry 3 --retry-delay 2 -o "$UNIHAN.part" "$UNIHAN_URL"
  mv "$UNIHAN.part" "$UNIHAN"
fi
echo "source: $IDS ($(grep -m 1 '^# Unicode Version:' "$IDS" | cut -d: -f2- | tr -d ' \r'))"
echo "source: $UNIHAN (Unihan ${UNIHAN_VERSION})"

# --- 2. Generate (atomically: build next to the target, then rename) -------
mkdir -p "$(dirname "$DB")"
TMP="$DB.tmp"
rm -f "$TMP"
python3 scripts/gen_character_db.py "$IDS" "$UNIHAN" "$DICT" "$CHARSET" "$TMP"
mv "$TMP" "$DB"

ROWS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM characters;')"
echo "installed $DB ($(du -h "$DB" | cut -f1 | tr -d ' '), $ROWS characters)"
