#!/usr/bin/env bash
# Host-side test for the bundled third-party license texts
# (hanviet/Licenses/) and the screen that shows them:
#
#   1. every row in LicensesView.swift has a bundled file, every bundled file is
#      reachable, and none of them is a stub;
#   2. when a built app is around, the texts resolve through Bundle(path:) with
#      the same two-step lookup the view uses, byte for byte.
#
#   scripts/licenses_test.sh                 # newest Debug build, if any
#   scripts/licenses_test.sh path/to/hanviet.app
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="/tmp/hanviet_licenses_test"
APP="${1:-}"
if [[ -z "$APP" ]]; then
  APP="$(ls -dt "$HOME"/Library/Developer/Xcode/DerivedData/hanviet-*/Build/Products/Debug-iphonesimulator/hanviet.app 2>/dev/null | head -1)"
fi

rm -f "$OUT"
swiftc -O tests/licenses_test.swift -o "$OUT"
exec "$OUT" "$PWD" ${APP:+"$APP"}
