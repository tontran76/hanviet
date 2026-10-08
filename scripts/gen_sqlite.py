#!/usr/bin/env python3
"""Convert CVDICT.u8 into the SQLite dictionary bundled with hanviet.

Based on the generator written for the CVDICT repo (gen_sqlite.py); the only
changes are CLI parameters so scripts/fetch_dictionary.sh can drive it:

    python3 scripts/gen_sqlite.py <CVDICT.u8> <output.db>

Format (CC-CEDICT layout):
    Traditional Simplified [pin1 yin1] /Definition 1/Definition 2/
"""

import os
import re
import sqlite3
import sys


def generate_sqlite_db(input_file: str, output_db: str) -> None:
    print(f"🔄 Starting database compilation from '{input_file}'...")
    if not os.path.exists(input_file):
        sys.exit(f"❌ Error: Cannot find '{input_file}'.")

    conn = sqlite3.connect(output_db)
    cursor = conn.cursor()

    # Drop existing table if running the script multiple times.
    cursor.execute("DROP TABLE IF EXISTS entries;")
    cursor.execute(
        """
        CREATE TABLE entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            traditional TEXT NOT NULL,
            simplified TEXT NOT NULL,
            pinyin TEXT NOT NULL,
            definition TEXT NOT NULL
        );
        """
    )

    # CC-CEDICT layout: Traditional Simplified [pin1 yin1] /Definition/
    line_regex = re.compile(r"^(\S+)\s+(\S+)\s+\[([^\]]+)\]\s+/(.*)/$")

    parsed_entries = []
    count = 0
    skipped = 0

    with open(input_file, "r", encoding="utf-8") as f:
        for line_num, line in enumerate(f, 1):
            line = line.strip()
            # Skip empty lines and header comments (CC-CEDICT starts with #).
            if not line or line.startswith("#"):
                continue

            match = line_regex.match(line)
            if match:
                # Definitions are slash-separated: store them comma-joined.
                definition = match.group(4).replace("/", ", ")
                parsed_entries.append((
                    match.group(1),  # traditional
                    match.group(2),  # simplified
                    match.group(3),  # pinyin
                    definition,
                ))
                count += 1
            else:
                skipped += 1
                print(f"⚠️  Warning: skipped unparsable line {line_num}: {line[:30]}...")

    if not parsed_entries:
        conn.close()
        sys.exit("❌ Error: No valid rows were parsed from the input file.")

    cursor.executemany(
        """
        INSERT INTO entries (traditional, simplified, pinyin, definition)
        VALUES (?, ?, ?, ?);
        """,
        parsed_entries,
    )

    # Indexes backing DictionaryDatabase's exact lookups and prefix range
    # scans (entries(matching:) / entries(withPrefix:)).
    cursor.execute("CREATE INDEX idx_simplified ON entries(simplified);")
    cursor.execute("CREATE INDEX idx_traditional ON entries(traditional);")
    conn.commit()
    conn.close()

    print(f"✅ Inserted {count} rows ({skipped} skipped).")
    print(f"📂 Database saved as: '{output_db}'.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"usage: {os.path.basename(sys.argv[0])} <CVDICT.u8> <output.db>")
    generate_sqlite_db(sys.argv[1], sys.argv[2])