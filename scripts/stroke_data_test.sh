#!/usr/bin/env bash
# Host-side test for the bundled stroke-order database (stroke_data.db):
# it must exist (fresh clones ship it), be fully populated, and every row must
# decode the way StrokeDataStore expects — HWCharData = strokes + medians.
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/StrokeData/stroke_data.db"

ok() { echo "  ok  - $1"; }

[[ -f "$DB" ]] || {
  echo "not ok - $DB missing (run scripts/fetch_stroke_data.sh)"
  exit 1
}
ok "stroke database present"

COUNT="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM strokes;')"
[[ "$COUNT" -ge 9000 ]] || {
  echo "not ok - only $COUNT characters (expected >= 9000)"
  exit 1
}
ok "$COUNT characters bundled"

python3 - "$DB" <<'PY'
import json, sqlite3, sys

conn = sqlite3.connect(sys.argv[1])
for char in ("学", "習", "永", "一", "龜"):
    row = conn.execute("SELECT data FROM strokes WHERE char = ?", (char,)).fetchone()
    if row is None:
        sys.exit(f"not ok - {char} missing from stroke database")
    data = json.loads(row[0])
    strokes, medians = data.get("strokes"), data.get("medians")
    if not isinstance(strokes, list) or not strokes:
        sys.exit(f"not ok - {char}: no strokes")
    if not isinstance(medians, list) or len(medians) != len(strokes):
        sys.exit(f"not ok - {char}: medians do not match strokes")
    if not all(isinstance(m, list) and m for m in medians):
        sys.exit(f"not ok - {char}: empty median path")
print("  ok  - spot-checked 学 習 永 一 龜 decode as strokes + medians")
PY

echo "ALL STROKE DATA TESTS PASSED"
