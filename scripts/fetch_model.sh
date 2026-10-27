#!/usr/bin/env bash
# Installs the unified (simplified + traditional) handwriting model into the
# app sources:
#
#   hanviet/Model/model.ncnn.param   (from ncnn_export/model-int8.param)
#   hanviet/Model/model.ncnn.bin     (from ncnn_export/model-int8.bin)
#   hanviet/Model/charset.json       (from runs/hanviet_mbv2/charset.json)
#
# These files ARE checked into the hanviet repo: the build must not depend on
# Python or the network. This script exists to REFRESH them from the training
# repo (`hanviet-hccr`) when a new export lands.
#
# The INT8 export is used (smaller; validated by scripts/native_smoke.sh). The
# non-quantized `model-opt.*` pair is the fallback if the bundled ncnn ever
# rejects the INT8 net. One model reads both scripts now, so the old second
# (traditional-only) model — ModelTraditional/ — is gone; the flat bundle names
# below are therefore free of collisions again.
#
#   scripts/fetch_model.sh            # no-op while the files exist
#   scripts/fetch_model.sh --update   # re-copy from the training repo
#   scripts/fetch_model.sh --update --src ~/git/hanviet-hccr
#   scripts/fetch_model.sh --update --variant synth --src ~/git/hanviet-hccr
#     --variant NAME picks the side-by-side export from a second training run:
#     ncnn_export_NAME/model-int8.* + runs/hanviet_mbv2_NAME/charset.json
#     (e.g. NAME=synth = the hanzi-handwriting-synth error-simulator model).
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="hanviet/Model"
SRC="${HANVIET_HCCR_DIR:-$HOME/git/hanviet-hccr}"
UPDATE=0
SUFFIX=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update|-u) UPDATE=1; shift ;;
    --src) SRC="${2:-}"; [[ -n "$SRC" ]] || { echo "error: --src needs a path" >&2; exit 2; }; shift 2 ;;
    --src=*) SRC="${1#*=}"; shift ;;
    --variant) V="${2:-}"; [[ -n "$V" ]] || { echo "error: --variant needs a name" >&2; exit 2; }; SUFFIX="_$V"; shift 2 ;;
    --variant=*) SUFFIX="_${1#*=}"; shift ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

if [[ -f "$DEST/model.ncnn.param" && "$UPDATE" -eq 0 ]]; then
  echo "up to date: $DEST (run with --update to refresh from $SRC)"
  exit 0
fi

PARAM_SRC="$SRC/ncnn_export$SUFFIX/model-int8.param"
BIN_SRC="$SRC/ncnn_export$SUFFIX/model-int8.bin"
CHARSET_SRC="$SRC/runs/hanviet_mbv2$SUFFIX/charset.json"
for f in "$PARAM_SRC" "$BIN_SRC" "$CHARSET_SRC"; do
  [[ -f "$f" ]] || { echo "error: missing $f (check --src)" >&2; exit 1; }
done

mkdir -p "$DEST"
cp "$PARAM_SRC"   "$DEST/model.ncnn.param"
cp "$BIN_SRC"     "$DEST/model.ncnn.bin"
cp "$CHARSET_SRC" "$DEST/charset.json"
echo "installed into $DEST:"
ls -lh "$DEST" | awk 'NR > 1 { print "  " $9 "  " $5 }'
echo "validate with: scripts/native_smoke.sh"