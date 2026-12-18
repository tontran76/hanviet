#!/usr/bin/env python3
"""Consolidate CVDICT.u8, hanviet.csv and jieba's word frequencies into the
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
    dict.txt       jieba's dictionary (MIT), `word freq pos`, one word per
                   line, space separated:
                   https://github.com/fxsjy/jieba/blob/master/jieba/dict.txt

Output — ONE table, one row per CVDICT entry, so the app never performs a
second lookup:

    CREATE TABLE entries (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        traditional TEXT NOT NULL,
        simplified  TEXT NOT NULL,
        pinyin      TEXT NOT NULL,  -- diacritic tone marks ("xué xí"): CVDICT's
                                    -- number tones are converted at build time
        definition  TEXT NOT NULL,  -- bracketed cross-reference pinyin gets
                                    -- the same conversion at build time
                                    -- ("拜拜[bai2 bai2]" -> "拜拜[bái bái]")
        hanviet     TEXT NOT NULL,  -- Hán-Việt syllables for this reading,
                                    -- U+001F-joined ('' = no reading)
        phrases     TEXT NOT NULL,  -- single-Han-char rows only: the fifty most
                                    -- frequent multi-character dictionary words
                                    -- containing the character, U+001F-joined
        pinyin_key  TEXT NOT NULL,  -- search key: pinyin without tones, spaces
                                    -- or apostrophes ("xuexi", "zhongguo");
                                    -- typed pinyin is normalised to it at
                                    -- runtime (see InputSearch.swift)
        hanviet_key TEXT NOT NULL,  -- the same for the Hán-Việt syllables,
                                    -- space-free ("hoctap", "trungquoc"), one
                                    -- (first) reading per character; '' when
                                    -- the entry has no readings at all
        freq        INTEGER NOT NULL -- frequency of the headword in jieba's
                                    -- dictionary (dict.txt), 0 when it is not
                                    -- in it; ranks pinyin/Hán-Việt candidates
    );

Hán-Việt joining mirrors DictionaryDatabase's old runtime behaviour
(all-or-nothing): the headword's traditional characters are zipped with its
pinyin syllables, and the word only gets readings when every character
resolves. Pinyin is normalized exactly like the old HanVietStore.normalize
(lowercase, trailing neutral-tone digit 0/5 stripped).

CVDICT writes pinyin with number tones ("xue2 xi2", "nu:4"). Both places the
app shows it — the `pinyin` column and the [...] cross-references inside a
Vietnamese definition (拜拜[bai2 bai2]) — are converted to the diacritic
display form here ("xué xí", "nǜ", "拜拜[bái bái]"), so the UI renders both
verbatim. The rules live in display_pinyin_syllable — the retired
hanviet/Pinyin.swift's, corrected to standard pinyin orthography (mark a,
then e, then o, else the last i/u/ü: guo2 -> guó, xiong2 -> xióng, where
the old code gave gúo/xíong). The Hán-Việt join above still
runs on the numbered form — that is what hanviet.csv is keyed by. Inside
definitions only square-bracket spans are touched: bare digits in the
surrounding Vietnamese are chemical formulas (C11H15NO2) or cycle years,
never pinyin.
"""

import ast
import csv
import os
import re
import sqlite3
import sys
import unicodedata
from heapq import heappush, heappushpop

SEP = "\x1f"                 # unit separator: joins list fields inside a cell
PHRASES_PER_CHAR = 50        # words kept per character for the UI's top list.
                             # Baked in at build time on purpose: the frequency
                             # list is not bundled (5.1 MB) and a runtime scan
                             # would run per character on every lookup. The
                             # whole list costs each character row ~200-260
                             # chars, i.e. under 1 MB of database for the
                             # entire file.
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

# Definitions: the [...] cross-reference spans that may quote pinyin, and the
# shape of one number-tone syllable inside them (Latin letters plus the u:/v
# ü spellings, one trailing tone digit). Anything not matching — a Chinese
# headword, a Vietnamese gloss, "2019", "C4H8" — is left alone.
BRACKET_SPAN = re.compile(r"\[([^\]]*)\]")
PINYIN_TOKEN = re.compile(r"^[A-Za-zü][A-Za-zü:]*[0-5]$")

# Tone-marked vowel rows, index 0..3 = tone 1..4 (the table the retired
# hanviet/Pinyin.swift used).
MARKED_VOWELS = {
    "a": "āáǎà",
    "e": "ēéěè",
    "o": "ōóǒò",
    "i": "īíǐì",
    "u": "ūúǔù",
    "ü": "ǖǘǚǜ",
}


def is_han(character: str) -> bool:
    code = ord(character)
    return any(low <= code <= high for low, high in HAN_RANGES)


def normalize_pinyin(pinyin: str) -> str:
    """Mirror of the old HanVietStore.normalize(_:) — keep the two in sync."""
    pinyin = pinyin.strip().lower()
    if len(pinyin) >= 2 and pinyin[-1] in "05" and pinyin[-2].isalpha():
        return pinyin[:-1]
    return pinyin


def display_pinyin_syllable(syllable: str) -> str:
    """Display form of one CVDICT number-tone syllable: "xue2" -> "xué",
    "nu:4" -> "nǜ", "de5" -> "de".

    Standard pinyin orthography decides which vowel carries the mark, in
    this order: a, then e, then o (covering both ou and uo: guo2 -> guó,
    you2 -> yóu), else the last of i/u/ü (gui4 -> guì, liu2 -> liú). Tone
    0/5 is unmarked, u:/v spell ü, and an uppercase vowel takes no mark
    ("A1" -> "A" — the digit is still stripped). This is the rule set of
    the retired hanviet/Pinyin.swift, corrected: that file preferred the
    last i/u/ü over o, giving gúo/xíong instead of guó/xióng. A token with
    no letters at all ("2019", "-") is not a syllable and passes through."""
    if not any(character.isalpha() for character in syllable):
        return syllable
    tone = 0
    while len(syllable) > 1 and syllable[-1].isdigit():
        tone = int(syllable[-1])
        syllable = syllable[:-1]
    if "u:" in syllable or "v" in syllable:
        syllable = syllable.replace("u:", "ü").replace("v", "ü")
    if not 1 <= tone <= 4:
        return syllable

    index = None
    if "a" in syllable:
        index = syllable.index("a")
    elif "e" in syllable:
        index = syllable.index("e")
    elif "o" in syllable:
        index = syllable.index("o")
    else:
        for position in range(len(syllable) - 1, -1, -1):
            if syllable[position] in "iuü":
                index = position
                break
    if index is None or syllable[index] not in MARKED_VOWELS:
        return syllable
    row = MARKED_VOWELS[syllable[index]]
    return syllable[:index] + row[tone - 1] + syllable[index + 1:]


def display_pinyin(pinyin: str) -> str:
    """A whole pinyin field in display form ("xue2 xi2" -> "xué xí") — what
    the `pinyin` column stores and the app shows verbatim."""
    return " ".join(display_pinyin_syllable(token)
                    for token in pinyin.split(" ") if token)


def normalize_definition_pinyin(definition: str) -> str:
    """The bracketed cross-reference pinyin of a definition, in display form.

    "(cách viết thay thế cho 拜拜[bai2 bai2])" -> "(cách viết thay thế cho
    拜拜[bái bái])". Only [...] spans are rewritten; the Vietnamese around
    them never carries pinyin."""
    def convert(span: "re.Match[str]") -> str:
        # Split the span's inside on single spaces and re-join identically:
        # the punctuation of longer quotes ("Zhen1 · Ao4", "shang5 , mo1")
        # rides along untouched; the brackets themselves are put back.
        inside = " ".join(
            display_pinyin_syllable(token) if PINYIN_TOKEN.match(token) else token
            for token in span.group(1).split(" "))
        return f"[{inside}]"

    return BRACKET_SPAN.sub(convert, definition)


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
                # Definitions are slash-separated: store them comma-joined,
                # with the bracketed cross-reference pinyin in display form.
                entries.append((match.group(1), match.group(2),
                                match.group(3),
                                normalize_definition_pinyin(
                                    match.group(4).replace("/", ", "))))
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


def load_frequencies(path: str) -> dict:
    """jieba's dict.txt -> {word: frequency}. Each line is `word freq pos`,
    space separated, one word per line (349,046 lines, no header). The count
    feeds both the per-character phrase lists and the `freq` column that
    ranks pinyin / Hán-Việt candidates.

    The POS column is ignored, and so are jieba's non-Chinese entries (AT&T,
    c#, B超): load_phrases only keeps multi-character simplified words that
    are CVDICT headwords, and a `freq` nobody looks up is just an unused
    integer. Words never contain a space, so the three fields split cleanly
    from the right."""
    frequencies = {}
    with open(path, "r", encoding="utf-8") as handle:
        for line in handle:
            parts = line.rstrip("\n").rstrip("\r").rsplit(" ", 2)
            if len(parts) != 3:
                continue
            word, count, _pos = parts
            try:
                frequencies[word] = int(count)
            except ValueError:
                continue
    return frequencies


def search_key(text: str, v_as_u: bool = False) -> str:
    """The key typed pinyin / Hán-Việt is normalised to (InputSearch.swift
    mirrors this exactly): lowercase, every mark folded away — including
    đ → d, which Unicode decomposition does not touch — and nothing kept but
    letters and digits, so spaces, apostrophes, hyphens and the commas CVDICT
    puts between alternative readings all vanish. Pinyin additionally folds the
    ü spellings onto u (nu:4, nv3 and nǚ all become "nu") and drops tone digits;
    Hán-Việt keeps its v, which is a letter there (việt → "viet")."""
    decomposed = unicodedata.normalize("NFD", text.lower().replace("đ", "d"))
    folded = "".join(c for c in decomposed if not unicodedata.combining(c))
    key = "".join(c for c in folded if c.isalnum())
    if v_as_u:
        key = re.sub(r"\d", "", key.replace("v", "u"))
    return key


def hanviet_key_of(cell: str) -> str:
    """The search key for an entry's Hán-Việt cell: one reading per character
    (the first alternative), space-free, so "học tập" -> "hoctap"."""
    if not cell:
        return ""
    return "".join(search_key(slot.split(",")[0].strip())
                   for slot in cell.split(SEP))


def load_phrases(frequencies: dict, known_words):
    """Top PHRASES_PER_CHAR (50) frequent multi-character words per character.

    `known_words` is the set of multi-character simplified spellings present
    in CVDICT: a word is only listed when the character box can show its
    readings, so every listed word is a real dictionary entry. Returns
    ({character: [word, ...]}, placements) in descending frequency."""
    heaps = {}
    placements = 0
    for word, count in frequencies.items():
        if len(word) < MIN_WORD_LENGTH or word not in known_words:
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
    frequencies = load_frequencies(freq_path)
    phrases, placements = load_phrases(frequencies, known_words)

    def phrases_for(simplified: str) -> str:
        # The list is a property of the character, so it rides every row whose
        # simplified spelling is that one Han character — the rows the lookup
        # screen turns into character boxes.
        if len(simplified) != 1:
            return ""
        words = phrases.get(simplified)
        return SEP.join(words) if words else ""

    # The Hán-Việt join runs on the numbered pinyin (hanviet.csv's key); the
    # stored column is the diacritic display form the app shows verbatim, and
    # the `pinyin_key` column is the toneless form typed pinyin matches.
    rows = []
    for traditional, simplified, pinyin, definition in entries:
        display = display_pinyin(pinyin)
        hanviet = hanviet_of(traditional, pinyin, readings)
        rows.append((
            traditional,
            simplified,
            display,
            definition,
            hanviet,
            phrases_for(simplified),
            search_key(display, v_as_u=True),
            hanviet_key_of(hanviet),
            frequencies.get(simplified, 0),
        ))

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
            phrases TEXT NOT NULL,
            pinyin_key TEXT NOT NULL,
            hanviet_key TEXT NOT NULL,
            freq INTEGER NOT NULL
        );
        """
    )
    cursor.executemany(
        "INSERT INTO entries (traditional, simplified, pinyin, definition, "
        "hanviet, phrases, pinyin_key, hanviet_key, freq) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);", rows)
    # Indexes backing DictionaryDatabase's exact lookups and prefix range
    # scans (entries(matching:) / entries(withPrefix:)), plus the two search
    # keys typed pinyin / Hán-Việt resolve through
    # (candidates(matching:kind:)).
    cursor.execute("CREATE INDEX idx_simplified ON entries(simplified);")
    cursor.execute("CREATE INDEX idx_traditional ON entries(traditional);")
    cursor.execute("CREATE INDEX idx_pinyin_key ON entries(pinyin_key);")
    cursor.execute("CREATE INDEX idx_hanviet_key ON entries(hanviet_key);")
    conn.commit()
    conn.close()

    with_readings = sum(1 for row in rows if row[4])
    with_phrases = sum(1 for row in rows if row[5])
    with_hanviet_keys = sum(1 for row in rows if row[7])
    with_freq = sum(1 for row in rows if row[8])
    print(f"inserted {len(rows)} entries ({skipped} CVDICT lines skipped).")
    print(f"  hanviet: {with_readings} rows carry readings "
          f"({empty_cells} no-reading CSV cells).")
    print(f"  phrases: {placements} word placements, {len(phrases)} characters, "
          f"{with_phrases} character rows.")
    print(f"  search keys: {len(rows)} pinyin keys, {with_hanviet_keys} Hán-Việt "
          f"keys, {with_freq} rows with a word frequency.")
    print(f"database saved as: '{out_db}' "
          f"({os.path.getsize(out_db) / 1_048_576:.1f} MB).")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(f"usage: {os.path.basename(sys.argv[0])} "
                 f"<CVDICT.u8> <hanviet.csv> <dict.txt> <output.db>")
    generate(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
