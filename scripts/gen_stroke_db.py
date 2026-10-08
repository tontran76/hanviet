#!/usr/bin/env python3
"""Convert hanzi-writer-data JSON files into the stroke database bundled with
hanviet.

Usage: gen_stroke_db.py <data-dir> <out.db>

<data-dir> holds one `<char>.json` per character (the extracted npm tarball —
see scripts/fetch_stroke_data.sh). Each file is stored verbatim as its
character's row; StrokeDataStore decodes the row straight into `HWCharData`
(strokes + medians), so the schema never has to track upstream.

Invalid JSON aborts the run: a half-populated database would silently disable
stroke animation for whichever characters were missing.
"""
import glob
import json
import os
import sqlite3
import sys


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("usage: gen_stroke_db.py <data-dir> <out.db>")
    data_dir, out = sys.argv[1], sys.argv[2]

    rows = []
    for path in sorted(glob.glob(os.path.join(data_dir, "*.json"))):
        name = os.path.basename(path)
        if name == "package.json":
            continue
        char = name[: -len(".json")]
        with open(path, encoding="utf-8") as fh:
            try:
                parsed = json.load(fh)
            except ValueError as exc:
                sys.exit(f"{path}: invalid JSON: {exc}")
        # Compact re-serialization (~4% smaller than upstream's formatting);
        # stroke paths and median integers are untouched.
        rows.append((char, json.dumps(parsed, separators=(",", ":"))))

    # The npm package ships ~9,500 characters; fewer means tarball extraction
    # pointed at the wrong directory (or upstream shrank drastically).
    if len(rows) < 9000:
        sys.exit(f"only {len(rows)} characters in {data_dir} — wrong directory?")

    conn = sqlite3.connect(out)
    # Build-time pragmas only: the shipped file is opened read-only.
    conn.execute("PRAGMA journal_mode = OFF")
    conn.execute("PRAGMA synchronous = OFF")
    # A plain rowid table in codepoint order: these ~3 KB values ride the
    # overflow-page chain, which fills pages to ~99% (a WITHOUT ROWID twin
    # wastes half of every 4 KB page, because one fat row per page is all a
    # leaf cell fits). Point lookups by rowid are also what StrokeDataStore
    # performs — indexed via the `char` primary key.
    conn.execute(
        "CREATE TABLE strokes (char TEXT PRIMARY KEY, data TEXT NOT NULL)"
    )
    conn.executemany("INSERT INTO strokes (char, data) VALUES (?, ?)", rows)
    conn.commit()
    conn.close()
    print(f"{len(rows)} characters -> {out}")


if __name__ == "__main__":
    main()
