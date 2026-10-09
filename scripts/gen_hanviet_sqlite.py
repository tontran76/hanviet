#!/usr/bin/env python3
"""Convert hanviet.csv (ph0ngp/hanviet-pinyin-wordlist) into the SQLite
Hán-Việt reading database bundled with hanviet. scripts/fetch_hanviet.sh
drives it:

    python3 scripts/gen_hanviet_sqlite.py <hanviet.csv> <output.db>

Input columns (wordlist README):
    char     traditional character — the list is traditional-only, matching
             CVDICT's `traditional` column.
    hanviet  Python-list literal of Sino-Vietnamese readings for that
             char + pinyin row: "['trung']", "['phật', 'phất']", or [] when
             no reading is known for that pinyin.
    pinyin   numbered pinyin the row belongs to, or '*' meaning "this
             character always reads this way" (一 -> nhất).

Output: table hanviet(char, pinyin, reading), one row per reading, input
order preserved. Empty-list rows are stored as reading = '' so an exact
row that exists-but-is-empty blocks the '*' fallback (none exist today,
but the semantics stay honest). Pinyin is normalized exactly like
HanVietStore.normalize(_:) in the app: lowercase, trailing neutral-tone
digit (0/5) stripped.
"""

import ast
import csv
import os
import sqlite3
import sys


def normalize_pinyin(pinyin: str) -> str:
    """Mirror of HanVietStore.normalize(_:) — keep the two in sync."""
    pinyin = pinyin.strip().lower()
    if len(pinyin) >= 2 and pinyin[-1] in "05" and pinyin[-2].isalpha():
        return pinyin[:-1]
    return pinyin


def generate(csv_path: str, output_db: str) -> None:
    if not os.path.exists(csv_path):
        sys.exit(f"error: cannot find '{csv_path}'.")

    conn = sqlite3.connect(output_db)
    cursor = conn.cursor()
    cursor.execute("DROP TABLE IF EXISTS hanviet;")
    cursor.execute(
        """
        CREATE TABLE hanviet (
            char TEXT NOT NULL,
            pinyin TEXT NOT NULL,
            reading TEXT NOT NULL
        );
        """
    )

    rows = []
    seen = set()
    empty = 0
    with open(csv_path, "r", encoding="utf-8", newline="") as handle:
        for fields in csv.reader(handle):
            if len(fields) < 3 or fields[0] == "char":
                continue  # header / malformed short line
            char, hanviet_field, pinyin = fields[0], fields[1], fields[2]
            try:
                readings = ast.literal_eval(hanviet_field)
            except (SyntaxError, ValueError):
                print(f"warning: unparsable hanviet cell for {char!r}: "
                      f"{hanviet_field!r} — skipped")
                continue
            if not isinstance(readings, list):
                print(f"warning: hanviet cell for {char!r} is not a list: "
                      f"{hanviet_field!r} — skipped")
                continue
            key = (char, normalize_pinyin(pinyin))
            if not readings:
                empty += 1
                readings = [""]  # known-but-no-reading marker row
            for reading in readings:
                dedup = (key, reading)
                if dedup in seen:
                    continue
                seen.add(dedup)
                rows.append((char, key[1], reading))

    cursor.executemany("INSERT INTO hanviet (char, pinyin, reading) "
                       "VALUES (?, ?, ?);", rows)
    # Both lookup shapes are single-row range scans: exact (char, pinyin)
    # first, then the char's wildcard row.
    cursor.execute("CREATE INDEX idx_char_pinyin ON hanviet(char, pinyin);")
    conn.commit()
    conn.close()
    print(f"inserted {len(rows)} readings "
          f"({empty} no-reading rows) from '{csv_path}'.")
    print(f"database saved as: '{output_db}'.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"usage: {os.path.basename(sys.argv[0])} "
                 f"<hanviet.csv> <output.db>")
    generate(sys.argv[1], sys.argv[2])
