#!/usr/bin/env bash
# Build and run the host-side engine smoke test (tests/engine_smoke.cpp).
# Compiles the exact Layer 3 sources the iOS target uses (HandwrittenEngine.cpp
# + preprocess.c) against the macOS slice of third_party/ncnn.xcframework and
# runs the real INT8 models on synthetic strokes — both the simplified model
# (hanviet/Model) and the traditional one (hanviet/ModelTraditional).
set -euo pipefail
cd "$(dirname "$0")/.."

NCNN_HEADERS="third_party/ncnn.xcframework/macos-arm64_x86_64/ncnn.framework/Headers"
OUT="/tmp/hanviet_engine_smoke"

[[ -d third_party/ncnn.xcframework ]] || {
    echo "ncnn.xcframework missing — run scripts/fetch_ncnn.sh first" >&2
    exit 1
}

# preprocess.c must be compiled as C (as Xcode does for the app target).
clang -c -std=gnu17 -O2 -I hanviet/Native hanviet/Native/preprocess.c -o /tmp/hanviet_preprocess.o

clang++ -std=gnu++20 -O2 \
    -I hanviet/Native \
    -I "$NCNN_HEADERS" \
    -F third_party/ncnn.xcframework/macos-arm64_x86_64 \
    -F third_party/openmp.xcframework/macos-arm64_x86_64 \
    tests/engine_smoke.cpp hanviet/Native/HandwrittenEngine.cpp \
    /tmp/hanviet_preprocess.o \
    -framework ncnn -framework openmp \
    -o "$OUT"

echo "=== simplified model (3755 classes) ==="
"$OUT" hanviet/Model model.ncnn.param model.ncnn.bin charset.json 3755

echo
echo "=== traditional model (4803 classes) ==="
"$OUT" hanviet/ModelTraditional model-trad.ncnn.param model-trad.ncnn.bin charset-trad.json 4803

