#!/usr/bin/env bash
# Installs the traditional-Chinese handwriting model into the app sources:
#
#   hanviet/ModelTraditional/model-trad.ncnn.param
#   hanviet/ModelTraditional/model-trad.ncnn.bin
#   hanviet/ModelTraditional/charset-trad.json
#
# These files ARE checked into the hanviet repo (like model.ncnn.bin): the
# build must not depend on Python or the network. This script exists to REFRESH
# them from the training repo (`traditional-hccr`) when a new export lands.
#
# The INT8 export is used (smaller; validated by scripts/native_smoke.sh). The
# non-quantized `model-opt.*` pair is the fallback if the bundled ncnn ever
# rejects the INT8 net. The names deliberately differ from the simplified pair:
# Xcode's synchronized group copies hanviet/** to the app bundle root flat, so
# two files called model.ncnn.param or charset.json would collide.
#
#   scripts/fetch_traditional_model.sh            # no-op while the files exist
#   scripts/fetch_traditional_model.sh --update   # re-copy from the training repo
#   scripts/fetch_traditional_model.sh --update --src ~/git/traditional-hccr
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="hanviet/ModelTraditional"
SRC="${TRADITIONAL_HCCR_DIR:-$HOME/git/traditional-hccr}"
UPDATE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    --src) SRC="${2:-}"; [[ -n "$SRC" ]] || { echo "error: --src needs a path" >&2; exit 2; }; shift 2 ;;
    --src=*) SRC="${1#*=}"; shift ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

if [[ -f "$DEST/model-trad.ncnn.param" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DEST (run with --update to refresh from $SRC)"
  exit 0
fi

PARAM_SRC="$SRC/ncnn_export/model-int8.param"
BIN_SRC="$SRC/ncnn_export/model-int8.bin"
CHARSET_SRC="$SRC/runs/traditional_mbv2/charset.json"
for f in "$PARAM_SRC" "$BIN_SRC" "$CHARSET_SRC"; do
  [[ -f "$f" ]] || { echo "error: missing $f (check --src)" >&2; exit 1; }
done

mkdir -p "$DEST"
cp "$PARAM_SRC"   "$DEST/model-trad.ncnn.param"
cp "$BIN_SRC"     "$DEST/model-trad.ncnn.bin"
cp "$CHARSET_SRC" "$DEST/charset-trad.json"
echo "installed into $DEST:"
ls -lh "$DEST" | awk 'NR > 1 { print "  " $9 "  " $5 }'
echo "validate with: scripts/native_smoke.sh"
