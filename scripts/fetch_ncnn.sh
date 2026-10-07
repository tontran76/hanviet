#!/usr/bin/env bash
# Download the prebuilt ncnn + openmp xcframeworks into third_party/.
# Assets: Tencent/ncnn release (apple package = ios + ios-simulator + macos +
# maccatalyst + tvos + watchos + visionos slices, arm64/x86_64, CPU-only).
set -euo pipefail
cd "$(dirname "$0")/.."

NCNN_RELEASE="${NCNN_RELEASE:-20260526}"
URL="https://github.com/Tencent/ncnn/releases/download/${NCNN_RELEASE}/ncnn-${NCNN_RELEASE}-apple.zip"
TMP_ZIP="$(mktemp -t ncnn-apple).zip"

echo "Downloading $URL ..."
curl -fSL -o "$TMP_ZIP" "$URL"

mkdir -p third_party
unzip -qo "$TMP_ZIP" -d third_party
rm -f "$TMP_ZIP"

test -d third_party/ncnn.xcframework && test -d third_party/openmp.xcframework
echo "OK: third_party/ncnn.xcframework + third_party/openmp.xcframework"
