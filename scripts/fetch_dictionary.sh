#!/usr/bin/env bash
# Installs the consolidated CVDICT + Hán-Việt + word-frequency database into
# the app sources:
#
#   hanviet/Dictionary/dictionary.db   <- committed, so a fresh clone builds
#
# dictionary.db IS checked into the hanviet repo (like model.ncnn.bin and
# stroke_data.db): the build must not depend on Python or the network, and
# lookups must work fully offline. This script exists to REGENERATE the
# database when an upstream source changes:
#
#   scripts/fetch_dictionary.sh            # no-op when the db is present
#   scripts/fetch_dictionary.sh --update   # re-download every source + rebuild
#   scripts/fetch_dictionary.sh --update --dir ~/git/CVDICT
#                                          # build CVDICT.u8 from a checkout
#
# All three sources land in one `entries` table (see scripts/gen_sqlite.py):
#
#   CVDICT.u8      headwords, definitions        CVDICT_DIR (--dir) / CVDICT_URL
#   hanviet.csv    Hán-Việt readings             HANVIET_CSV / HANVIET_URL
#   word-freq.txt  frequent multi-char words     WORD_FREQ_FILE / WORD_FREQ_URL
#
# Downloads are cached in the gitignored third_party/. Requires python3
# (macOS ships one); the generator lives in this repo: scripts/gen_sqlite.py.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/Dictionary/dictionary.db"
CVDICT_CACHE="third_party/CVDICT"
HANVIET_CACHE="third_party/hanviet-wordlist"
FREQ_CACHE="third_party/bcc-word-freq"
U8_NAME="CVDICT.u8"
CSV_NAME="hanviet.csv"
FREQ_NAME="multi_domain_total_word_freq.txt"
U8_URL="${CVDICT_URL:-https://raw.githubusercontent.com/ph0ngp/CVDICT/main/CVDICT.u8}"
CSV_URL="${HANVIET_URL:-https://raw.githubusercontent.com/ph0ngp/hanviet-pinyin-wordlist/main/hanviet.csv}"
FREQ_URL="${WORD_FREQ_URL:-https://bcc.blcu.edu.cn/api/datasets/multi_domain_total_word_freq.txt/download}"

UPDATE=0
DIR="${CVDICT_DIR:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    --dir) DIR="${2:-}"; [[ -n "$DIR" ]] || { echo "error: --dir needs a path" >&2; exit 2; }; shift 2 ;;
    --dir=*) DIR="${1#*=}"; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to regenerate from upstream)"
  exit 0
fi

download() {  # url dest
  mkdir -p "$(dirname "$2")"
  echo "downloading $1"
  curl -fL --retry 3 --retry-delay 2 -o "$2.part" "$1"
  mv "$2.part" "$2"
}

# --- 1. Headwords + definitions: CVDICT.u8 ----------------------------------
if [[ -n "$DIR" ]]; then
  U8="$DIR/$U8_NAME"
  if [[ ! -f "$U8" ]]; then
    echo "error: $U8 not found (--dir $DIR)" >&2
    exit 1
  fi
  echo "source: local checkout $U8"
else
  U8="$CVDICT_CACHE/$U8_NAME"
  if [[ "$UPDATE" -eq 1 || ! -f "$U8" ]]; then
    download "$U8_URL" "$U8"
  fi
  echo "source: $U8"
fi

# --- 2. Hán-Việt readings: hanviet.csv --------------------------------------
if [[ -n "${HANVIET_CSV:-}" ]]; then
  CSV="$HANVIET_CSV"
  if [[ ! -f "$CSV" ]]; then
    echo "error: $CSV not found (HANVIET_CSV)" >&2
    exit 1
  fi
  echo "source: $CSV"
else
  CSV="$HANVIET_CACHE/$CSV_NAME"
  if [[ "$UPDATE" -eq 1 || ! -f "$CSV" ]]; then
    download "$CSV_URL" "$CSV"
  fi
  echo "source: $CSV"
fi

# --- 3. Frequent words: BCC/BLCU multi-domain list --------------------------
if [[ -n "${WORD_FREQ_FILE:-}" ]]; then
  FREQ="$WORD_FREQ_FILE"
  if [[ ! -f "$FREQ" ]]; then
    echo "error: $FREQ not found (WORD_FREQ_FILE)" >&2
    exit 1
  fi
  echo "source: $FREQ"
else
  FREQ="$FREQ_CACHE/$FREQ_NAME"
  if [[ "$UPDATE" -eq 1 || ! -f "$FREQ" ]]; then
    download "$FREQ_URL" "$FREQ"
  fi
  echo "source: $FREQ"
fi

# --- 4. Generate (atomically: build next to the target, then rename) --------
mkdir -p "$(dirname "$DB")"
TMP="$DB.tmp"
rm -f "$TMP"
python3 scripts/gen_sqlite.py "$U8" "$CSV" "$FREQ" "$TMP"
mv "$TMP" "$DB"

ROWS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM entries;')"
echo "installed $DB ($(du -h "$DB" | cut -f1 | tr -d ' '), $ROWS entries)"
