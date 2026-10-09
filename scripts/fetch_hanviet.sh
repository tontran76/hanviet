#!/usr/bin/env bash
# Installs the Hán-Việt reading database into the app sources:
#
#   hanviet/HanVietData/hanviet.db   <- committed, so a fresh clone builds
#
# hanviet.db IS checked into the hanviet repo (like dictionary.db and
# stroke_data.db): the build must not depend on Python or the network. This
# script exists to REFRESH it when the upstream word list changes:
#
#   scripts/fetch_hanviet.sh            # no-op when the db is present
#   scripts/fetch_hanviet.sh --update   # re-download hanviet.csv + regenerate
#
# Source for hanviet.csv (first match wins):
#   1. $HANVIET_CSV           explicit local copy
#   2. third_party/hanviet-wordlist/hanviet.csv   cached (gitignored)
#   3. GitHub raw, ph0ngp/hanviet-pinyin-wordlist default branch main
#
# Data: ph0ngp/hanviet-pinyin-wordlist (MIT), keyed by traditional
# character + numbered pinyin — see scripts/gen_hanviet_sqlite.py.
# Requires python3 (macOS ships one).
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/HanVietData/hanviet.db"
CACHE="third_party/hanviet-wordlist"
CSV_URL="${HANVIET_URL:-https://raw.githubusercontent.com/ph0ngp/hanviet-pinyin-wordlist/main/hanviet.csv}"

UPDATE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (--help for usage)" >&2; exit 2 ;;
  esac
done

# --- 0. Nothing to do? ------------------------------------------------------
if [[ -f "$DB" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DB (run with --update to refresh from upstream)"
  exit 0
fi

# --- 1. Locate hanviet.csv --------------------------------------------------
if [[ -n "${HANVIET_CSV:-}" ]]; then
  CSV="$HANVIET_CSV"
  if [[ ! -f "$CSV" ]]; then
    echo "error: $CSV not found (HANVIET_CSV)" >&2
    exit 1
  fi
  echo "source: $CSV"
else
  mkdir -p "$CACHE"
  CSV="$CACHE/hanviet.csv"
  if [[ "$UPDATE" -eq 1 || ! -f "$CSV" ]]; then
    echo "downloading $CSV_URL"
    curl -fL --retry 3 --retry-delay 2 -o "$CSV.part" "$CSV_URL"
    mv "$CSV.part" "$CSV"
  fi
  echo "source: $CSV"
fi

# --- 2. Generate (atomically: build next to the target, then rename) --------
mkdir -p "$(dirname "$DB")"
TMP="$DB.tmp"
rm -f "$TMP"
python3 scripts/gen_hanviet_sqlite.py "$CSV" "$TMP"
mv "$TMP" "$DB"

ROWS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM hanviet;')"
echo "installed $DB ($(du -h "$DB" | cut -f1 | tr -d ' '), $ROWS readings)"
