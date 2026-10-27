#!/usr/bin/env bash
# Build and run the host-side engine smoke test (tests/engine_smoke.cpp).
# Compiles the exact Layer 3 sources the iOS target uses (HandwrittenEngine.cpp
# + preprocess.c) against the macOS slice of third_party/ncnn.xcframework and
# runs the real INT8 model (hanviet/Model) on synthetic strokes.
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

echo "=== unified model (9574 classes, simplified + traditional) ==="
"$OUT" hanviet/Model model.ncnn.param model.ncnn.bin charset.json 9574

