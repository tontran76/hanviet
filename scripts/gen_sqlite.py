#!/usr/bin/env python3
"""Consolidate CVDICT.u8, hanviet.csv and the BCC word-frequency list into the
single SQLite database bundled with hanviet.

Driven by scripts/fetch_dictionary.sh:

    python3 scripts/gen_sqlite.py <CVDICT.u8> <hanviet.csv> <word-freq.txt> <out.db>

Inputs
    CVDICT.u8      CC-CEDICT layout:
                       Traditional Simplified [pin1 yin1] /Definition 1/.../
    hanviet.csv    ph0ngp/hanviet-pinyin-wordlist (MIT): `char,hanviet,pinyin`.
                   The hanviet cell is a Python list literal ("['trung']",
                   "['phật', 'phất']", [] = no reading); a pinyin of "*" means
                   "this character always reads this way".
    word-freq.txt  BCC/BLCU multi-domain corpus, `token,count`, one simplified
                   word per line, most frequent first:
                   https://bcc.blcu.edu.cn/api/datasets/multi_domain_total_word_freq.txt/download

Output — ONE table, one row per CVDICT entry, so the app never performs a
second lookup:

    CREATE TABLE entries (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        traditional TEXT NOT NULL,
        simplified  TEXT NOT NULL,
        pinyin      TEXT NOT NULL,
        definition  TEXT NOT NULL,
        hanviet     TEXT NOT NULL,  -- Hán-Việt syllables for this reading,
                                    -- U+001F-joined ('' = no reading)
        phrases     TEXT NOT NULL   -- single-Han-char rows only: the ten most
                                    -- frequent multi-character dictionary words
                                    -- containing the character, U+001F-joined
    );

Hán-Việt joining mirrors DictionaryDatabase's old runtime behaviour
(all-or-nothing): the headword's traditional characters are zipped with its
pinyin syllables, and the word only gets readings when every character
resolves. Pinyin is normalized exactly like the old HanVietStore.normalize
(lowercase, trailing neutral-tone digit 0/5 stripped).
"""

import ast
import csv
import os
import re
import sqlite3
import sys
from heapq import heappush, heappushpop

SEP = "\x1f"                 # unit separator: joins list fields inside a cell
PHRASES_PER_CHAR = 10        # words kept per character for the UI's top list
MIN_WORD_LENGTH = 2          # phrase lists are multi-character words only

# CJK ideographs, matching Segmenter.isHan in the app — the only headword
# characters that can carry Hán-Việt readings.
HAN_RANGES = (
    (0x3400, 0x4DBF),        # Extension A
    (0x4E00, 0x9FFF),        # Unified Ideographs
    (0xF900, 0xFAFF),        # Compatibility Ideographs
    (0x20000, 0x2FA1F),      # Extensions B..F + compatibility supplement
)

# CC-CEDICT layout: Traditional Simplified [pin1 yin1] /Definition/
LINE_REGEX = re.compile(r"^(\S+)\s+(\S+)\s+\[([^\]]+)\]\s+/(.*)/$")


def is_han(character: str) -> bool:
    code = ord(character)
    return any(low <= code <= high for low, high in HAN_RANGES)


def normalize_pinyin(pinyin: str) -> str:
    """Mirror of the old HanVietStore.normalize(_:) — keep the two in sync."""
    pinyin = pinyin.strip().lower()
    if len(pinyin) >= 2 and pinyin[-1] in "05" and pinyin[-2].isalpha():
        return pinyin[:-1]
    return pinyin


def load_entries(u8_path: str):
    """Parses CVDICT.u8 into [(traditional, simplified, pinyin, definition)]."""
    entries = []
    skipped = 0
    with open(u8_path, "r", encoding="utf-8") as handle:
        for line_num, line in enumerate(handle, 1):
            line = line.strip()
            # Skip empty lines and header comments (the file starts with #).
            if not line or line.startswith("#"):
                continue
            match = LINE_REGEX.match(line)
            if match:
                # Definitions are slash-separated: store them comma-joined.
                entries.append((match.group(1), match.group(2),
                                match.group(3),
                                match.group(4).replace("/", ", ")))
            else:
                skipped += 1
                print(f"warning: skipped unparsable CVDICT line {line_num}: "
                      f"{line[:30]}...")
    return entries, skipped


def load_readings(csv_path: str):
    """Parses hanviet.csv into {(char, pinyin): [reading, ...]}.

    Empty-list cells become a single '' marker so an existing-but-empty exact
    row blocks the '*' fallback (the semantics stay honest)."""
    readings = {}
    empty = 0
    with open(csv_path, "r", encoding="utf-8", newline="") as handle:
        for fields in csv.reader(handle):
            if len(fields) < 3 or fields[0] == "char":
                continue  # header / malformed short line
            char, field, pinyin = fields[0], fields[1], fields[2]
            try:
                values = ast.literal_eval(field)
            except (SyntaxError, ValueError):
                print(f"warning: unparsable hanviet cell for {char!r}: "
                      f"{field!r} — skipped")
                continue
            if not isinstance(values, list):
                print(f"warning: hanviet cell for {char!r} is not a list: "
                      f"{field!r} — skipped")
                continue
            if not values:
                empty += 1
                values = [""]  # known-but-no-reading marker row
            bucket = readings.setdefault((char, normalize_pinyin(pinyin)), [])
            for value in values:
                if value not in bucket:
                    bucket.append(value)
    return readings, empty


def reading_slots(readings, character: str, syllable: str):
    """Exact (char, pinyin) rows win; only a complete miss falls back to '*'."""
    rows = readings.get((character, normalize_pinyin(syllable)))
    if rows is None:
        rows = readings.get((character, "*"), [])
    return [row for row in rows if row]


def hanviet_of(traditional: str, pinyin: str, readings) -> str:
    """The headword's Hán-Việt syllables, U+001F-joined ('' = none).

    All-or-nothing, exactly like the app's old attachingHanViet(to:): a word
    only gets readings when every character resolves, so a partial join can
    never read as a wrong word. A character with several readings for one
    pinyin (乀 fu2 -> "phật, phất") keeps them together in one slot."""
    characters = list(traditional)
    syllables = pinyin.split(" ")
    if not characters or len(characters) != len(syllables):
        return ""
    if not all(is_han(character) for character in characters):
        return ""
    slots = []
    for character, syllable in zip(characters, syllables):
        per_character = reading_slots(readings, character, syllable)
        if not per_character:
            return ""
        slots.append(", ".join(per_character))
    return SEP.join(slots)


def load_phrases(freq_path: str, known_words):
    """Top PHRASES_PER_CHAR frequent multi-character words per character.

    `known_words` is the set of multi-character simplified spellings present
    in CVDICT: a word is only listed when the character box can show its
    readings, so every listed word is a real dictionary entry. Returns
    ({character: [word, ...]}, placements) in descending frequency."""
    heaps = {}
    placements = 0
    with open(freq_path, "r", encoding="utf-8") as handle:
        next(handle, None)                       # header: token,count
        for line in handle:
            line = line.rstrip("\n").rstrip("\r")
            if not line:
                continue
            comma = line.rfind(",")
            if comma <= 0:
                continue
            word = line[:comma]
            if len(word) < MIN_WORD_LENGTH or word not in known_words:
                continue
            try:
                count = int(line[comma + 1:])
            except ValueError:
                continue
            placements += 1
            for character in set(word):
                heap = heaps.get(character)
                if heap is None:
                    heaps[character] = [(count, word)]
                elif len(heap) < PHRASES_PER_CHAR:
                    heappush(heap, (count, word))
                elif (count, word) > heap[0]:
                    heappushpop(heap, (count, word))
    return ({character: [word for _, word in sorted(heap, reverse=True)]
             for character, heap in heaps.items()},
            placements)


def generate(u8_path: str, csv_path: str, freq_path: str, out_db: str) -> None:
    for source in (u8_path, csv_path, freq_path):
        if not os.path.exists(source):
            sys.exit(f"error: cannot find '{source}'.")

    entries, skipped = load_entries(u8_path)
    if not entries:
        sys.exit("error: no valid rows were parsed from CVDICT.u8.")
    readings, empty_cells = load_readings(csv_path)

    known_words = {simplified for _, simplified, _, _ in entries
                   if len(simplified) >= MIN_WORD_LENGTH}
    phrases, placements = load_phrases(freq_path, known_words)

    def phrases_for(simplified: str) -> str:
        # The list is a property of the character, so it rides every row whose
        # simplified spelling is that one Han character — the rows the lookup
        # screen turns into character boxes.
        if len(simplified) != 1:
            return ""
        words = phrases.get(simplified)
        return SEP.join(words) if words else ""

    rows = [(traditional, simplified, pinyin, definition,
             hanviet_of(traditional, pinyin, readings), phrases_for(simplified))
            for traditional, simplified, pinyin, definition in entries]

    conn = sqlite3.connect(out_db)
    # Build-time pragmas only: the shipped file is opened read-only.
    conn.execute("PRAGMA journal_mode = OFF")
    conn.execute("PRAGMA synchronous = OFF")
    cursor = conn.cursor()
    cursor.execute("DROP TABLE IF EXISTS entries;")
    cursor.execute(
        """
        CREATE TABLE entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            traditional TEXT NOT NULL,
            simplified TEXT NOT NULL,
            pinyin TEXT NOT NULL,
            definition TEXT NOT NULL,
            hanviet TEXT NOT NULL,
            phrases TEXT NOT NULL
        );
        """
    )
    cursor.executemany(
        "INSERT INTO entries (traditional, simplified, pinyin, definition, "
        "hanviet, phrases) VALUES (?, ?, ?, ?, ?, ?);", rows)
    # Indexes backing DictionaryDatabase's exact lookups and prefix range
    # scans (entries(matching:) / entries(withPrefix:)).
    cursor.execute("CREATE INDEX idx_simplified ON entries(simplified);")
    cursor.execute("CREATE INDEX idx_traditional ON entries(traditional);")
    conn.commit()
    conn.close()

    with_readings = sum(1 for row in rows if row[4])
    with_phrases = sum(1 for row in rows if row[5])
    print(f"inserted {len(rows)} entries ({skipped} CVDICT lines skipped).")
    print(f"  hanviet: {with_readings} rows carry readings "
          f"({empty_cells} no-reading CSV cells).")
    print(f"  phrases: {placements} word placements, {len(phrases)} characters, "
          f"{with_phrases} character rows.")
    print(f"database saved as: '{out_db}'.")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(f"usage: {os.path.basename(sys.argv[0])} "
                 f"<CVDICT.u8> <hanviet.csv> <word-freq.txt> <output.db>")
    generate(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
