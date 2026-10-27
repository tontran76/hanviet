#!/usr/bin/env bash
# Host-side test for the bundled character-structure database
# (character_data.db) and the store that reads it:
#
#   1. the database exists (fresh clones ship it), is populated, and every
#      component cell holds glyphs only — no IDS operator, no '？', no empty
#      string, no reading that does not belong to a glyph;
#   2. CharacterDataStore decodes a row into exactly what the lookup screen
#      shows, against the real file (tests/character_data_test.swift compiles
#      the production CharacterDataStore.swift unchanged).
#
#   scripts/character_data_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

DB="hanviet/CharacterData/character_data.db"
OUT="/tmp/hanviet_character_data_test"

ok() { echo "  ok  - $1"; }
fail() { echo "not ok - $1"; exit 1; }

[[ -f "$DB" ]] || fail "$DB missing (run scripts/fetch_character_data.sh)"
ok "character database present"

ROWS="$(sqlite3 "$DB" 'SELECT COUNT(*) FROM characters;')"
[[ "$ROWS" -ge 14000 ]] || fail "only $ROWS characters (expected >= 14000)"
ok "$ROWS characters bundled"

python3 - "$DB" <<'PY'
import sqlite3, sys

conn = sqlite3.connect(sys.argv[1])
conn.row_factory = sqlite3.Row

columns = {row["name"] for row in conn.execute("PRAGMA table_info(characters);")}
expected = {"char", "radical", "radical_char", "radical_pinyin", "radical_hanviet",
            "extra_strokes", "total_strokes", "components", "atomic", "incomplete"}
missing = expected - columns
if missing:
    sys.exit(f"not ok - characters table lacks {sorted(missing)}")
print("  ok  - characters table has the expected columns")

# The 214-radical index must be a real Kangxi number everywhere it is known.
bad = conn.execute("SELECT COUNT(*) FROM characters "
                   "WHERE radical < 0 OR radical > 214").fetchone()[0]
if bad:
    sys.exit(f"not ok - {bad} rows have a radical outside 1-214")

operators = set("⿰⿱⿲⿳⿴⿵⿶⿷⿸⿹⿺⿻⿼⿽⿾⿿㇯")
problems = []
for row in conn.execute("SELECT char, components FROM characters"):
    cell = row["components"]
    if not cell:
        continue
    for item in cell.split("\x1f"):
        pieces = item.split("\x1e")
        glyph = pieces[0] if pieces else ""
        if len(glyph) != 1:
            problems.append(f"{row['char']}: empty or multi-glyph part {glyph!r}")
        elif glyph in operators or glyph == "？":
            problems.append(f"{row['char']}: positional/placeholder part {glyph!r}")
        if len(pieces) > 1 and len(pieces) < 3:
            problems.append(f"{row['char']}: malformed component cell")
    if len(problems) > 5:
        break
if problems:
    sys.exit("not ok - " + "; ".join(problems))
print("  ok  - component cells hold single glyphs only (no IDS operators, no '？')")

atomic, incomplete, radical = conn.execute(
    "SELECT SUM(atomic), SUM(incomplete), SUM(radical > 0) FROM characters").fetchone()
if atomic < 50:
    sys.exit(f"not ok - only {atomic} atomic characters (expected ~70)")
if incomplete < 100:
    sys.exit(f"not ok - only {incomplete} incomplete rows (expected ~900)")
if radical < 14000:
    sys.exit(f"not ok - only {radical} rows carry a radical")
print(f"  ok  - {atomic} atomic, {incomplete} incomplete, {radical} with a radical")

hao = conn.execute("SELECT * FROM characters WHERE char = '好'").fetchone()
if hao is None:
    sys.exit("not ok - 好 missing")
parts = [item.split("\x1e") for item in hao["components"].split("\x1f")]
if [p[0] for p in parts] != ["女", "子"]:
    sys.exit(f"not ok - 好 parts are {[p[0] for p in parts]}, expected 女 子")
if hao["radical_char"] != "女" or hao["radical_pinyin"] != "nǚ" \
        or hao["radical_hanviet"] != "nữ":
    sys.exit("not ok - 好's radical row is wrong")
print("  ok  - 好 = 女 nǚ nữ + 子 zǐ tử, radical 女 nǚ nữ")

# The radical must stay in the script the character is written in: 马 is its
# own radical, never the traditional table's 馬 (187'.0 in Unihan).
for character, expected in (("马", "马"), ("貝", "貝"), ("贝", "贝"),
                            ("说", "讠"), ("學", "子")):
    row = conn.execute("SELECT radical_char FROM characters WHERE char = ?",
                       (character,)).fetchone()
    if row is None or row[0] != expected:
        sys.exit(f"not ok - {character}'s radical is {row[0] if row else None!r}, "
                 f"expected {expected}")
print("  ok  - radicals follow the character's own script (马 马, 貝 貝, 贝 贝, 说 讠)")
PY

rm -f "$OUT"
swiftc -O hanviet/CharacterDataStore.swift tests/character_data_test.swift -o "$OUT"
"$OUT" "$PWD/$DB"

echo "ALL CHARACTER DATA TESTS PASSED"
