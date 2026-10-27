#!/usr/bin/env python3
"""Build the character-structure database bundled with hanviet
(hanviet/CharacterData/character_data.db) from three sources:

    IDS.TXT        BabelStone "Ideographic Description Sequences (IDS) for CJK
                   Unified Ideographs" — https://babelstone.co.uk/CJK/IDS.TXT
    Unihan.zip     Unicode Han Database — https://www.unicode.org/Public/
                   (kRSUnicode = radical + additional strokes, kTotalStrokes,
                   kMandarin = the character's main pinyin reading)
    dictionary.db  the app's own CVDICT database: supplies the Hán-Việt
                   reading for the radical and for every component, and the
                   set of characters the app can actually display

Driven by scripts/fetch_character_data.sh:

    python3 scripts/gen_character_db.py <IDS.TXT> <Unihan.zip> \
        <dictionary.db> <out.db>

Licensing: IDS.TXT is explicitly free for personal and commercial use
without attribution (the author waives the presentation format); Unihan is
under the Unicode License v3 (notice required, commercial use allowed). Both
are redistributed here only as derived facts inside a SQLite file.

What is stored — one row per character, and ONLY what the UI shows:

    CREATE TABLE characters (
        char            TEXT PRIMARY KEY,  -- 好
        radical         INTEGER NOT NULL,  -- Kangxi radical number 1-214 (0 = unknown)
        radical_char    TEXT NOT NULL,     -- the radical as this character writes it
                                           -- (讠 for 说, 女 for 好), '' = unknown
        radical_pinyin  TEXT NOT NULL,     -- nǚ
        radical_hanviet TEXT NOT NULL,     -- nữ
        extra_strokes   INTEGER NOT NULL,  -- residual strokes after the radical (3)
        total_strokes   INTEGER NOT NULL,  -- whole character (6)
        components      TEXT NOT NULL,     -- the character's parts, U+001F-joined;
                                           -- each part is glyph U+001E pinyin U+001E
                                           -- hanviet ('' when a reading is missing)
        atomic          INTEGER NOT NULL,  -- 1 = single-unit character (一, 女):
                                           -- it has no parts at all
        incomplete      INTEGER NOT NULL   -- 1 = at least one part could not be
                                           -- resolved to a displayable glyph and
                                           -- was dropped; the UI marks the list
                                           -- with an ellipsis instead of claiming
                                           -- a complete decomposition (学 = 𰃮+子;
                                           -- the 𰃮 has no font coverage, so the
                                           -- row reads '子 …', never just '子')
    );

Positional information is deliberately NOT stored: the app shows *which*
parts a character is made of, never where they sit. The IDS operator glyphs
(⿰ ⿱ ⿴ …) are consumed here at build time and thrown away.

How the part list is derived (the "unit-aware" rule):

  1. Parse the IDS into its operand tree — an operand that is already a single
     character is a part; a compound operand (典 = ⿻𠀇⿰丨丨 + 八) is expanded
     recursively, so the list never contains raw IDS fragments.
  2. Normalize the recurring *component forms* that live outside the font's
     coverage to the familiar character that means the same thing
     (COMPONENT_FORMS: 𥫗→竹, 𤣩→玉, 𧾷→足, …). BabelStone's {n} placeholders
     are expanded from the table in the file's own header where it has one.
  3. Anything still not reducible to one displayable glyph is dropped and the
     row is marked `incomplete` — the UI appends '…' rather than implying the
     list is complete. "Displayable" is the code-point set the system font
     stack covers (`DISPLAYABLE`: URO, Extension A, compatibility ideographs,
     the radical and stroke supplements); the IDS's Extension B-and-later
     component forms have no glyph there, so they never reach the UI.

Each reading — pinyin from Unihan kMandarin (always lowercase and in
diacritics, unlike CVDICT's first row, which can be a proper noun: 相 is
"Xiāng" there), Hán-Việt from the CVDICT row whose pinyin matches it (相
xiāng → tương); the character's first CVDICT row is the fallback. Hán-Việt
cells may hold alternatives ("tử, tý"); the first one is kept — component
chips have no room for the rest.

The scope is every character the app can plausibly display: CVDICT's
single-character headwords plus the recognition model's charset.
"""

import json
import os
import re
import sqlite3
import sys
import zipfile

SEP = "\x1f"          # list separator inside a TEXT cell (as in dictionary.db)
FIELD = "\x1e"        # glyph / pinyin / hanviet inside one component
UNKNOWN = "？"        # BabelStone's "unrepresentable component"
MAX_DEPTH = 8         # guard against pathological IDS nesting

# Ideographic Description Characters (U+2FF0-U+2FFF) plus the subtraction
# operator (U+31EF), with their operand counts. 〾 (U+303E, "variation
# indicator") is not an operator and is stripped as noise.
OPERATORS = {
    "⿰": 2, "⿱": 2, "⿲": 3, "⿳": 3,
    "⿴": 2, "⿵": 2, "⿶": 2, "⿷": 2,
    "⿸": 2, "⿹": 2, "⿺": 2, "⿻": 2,
    "⿼": 2, "⿽": 2, "⿾": 1, "⿿": 1,
    "㇯": 2,
}
VARIATION_INDICATOR = "〾"

# Component forms the IDS uses for a radical's positional variant, mapped to
# the character a learner recognizes. Only unambiguous equivalences belong
# here: these cover most of the characters whose parts would otherwise be
# undrawable (𥫗 x242, 𤣩 x213, 𧾷 x171, 𠆢 x40, 𧘇 x24, 𰃮 x14).
COMPONENT_FORMS = {
    "𥫗": "竹",   # bamboo (top form)
    "⺮": "竹",
    "𤣩": "玉",   # jade (left form)
    "𧾷": "足",   # foot (left form)
    "⻊": "足",
    "𠆢": "人",   # person (top form)
    "𧘇": "衣",   # clothing (bottom form)
    "𰃮": "龸",   # top of 学
    "⺾": "艹",   # grass (top form)
    "⺼": "肉",   # flesh (left form)
    "⻍": "辶",   # walking (bottom form)
    "⻎": "辶",
}

# Code-point ranges the system font stack actually draws: the CJK radical and
# stroke supplements, CJK Unified Ideographs (URO + Extension A) and the
# compatibility block. Anything outside — Extension B and later, the ？ of an
# unresolved component, stray ASCII from a malformed {n} expansion — cannot be
# shown in a component chip and is dropped instead (the row then reads
# `incomplete`, and the UI appends an ellipsis).
DISPLAYABLE = ((0x2E80, 0x2FFF), (0x31C0, 0x31EF),
               (0x3400, 0x4DBF), (0x4E00, 0x9FFF), (0xF900, 0xFAFF))


def is_displayable(text: str) -> bool:
    return (len(text) == 1
            and any(low <= ord(text) <= high for low, high in DISPLAYABLE))


# The 214 Kangxi radicals, in index order (radical N -> RADICALS[N - 1]).
# Only the fallback name of a radical: an as-written form found inside the
# character's own parts is preferred (see resolve_radical). Radical 47 is
# listed as 川, its common modern form — the Kangxi glyph is 巛, which reads
# as archaic next to a simplified character.
RADICALS = (
    "一丨丶丿乙亅二亠人儿入八冂冖冫几凵刀力勹匕匚匸十卜卩厂厶又"
    "口囗土士夂夊夕大女子宀寸小尢尸屮山川工己巾干幺广廴廾弋弓彐彡彳心"
    "戈戶手支攴文斗斤方无日曰月木欠止歹殳毋比毛氏气水火爪父爻爿片牙牛犬"
    "玄玉瓜瓦甘生用田疋疒癶白皮皿目矛矢石示禸禾穴立竹米糸缶网羊羽老而耒"
    "耳聿肉臣自至臼舌舛舟艮色艸虍虫血行衣襾見角言谷豆豕豸貝赤走足身車辛"
    "辰辵邑酉釆里金長門阜隶隹雨靑非面革韋韭音頁風飛食首香馬骨高髟鬥鬯鬲"
    "鬼魚鳥鹵鹿麥麻黃黍黑黹黽鼎鼓鼠鼻齊齒龍龜龠"
)
assert len(RADICALS) == 214, f"radical table has {len(RADICALS)} entries"


# --- IDS parsing -------------------------------------------------------------


def clean_ids(raw: str) -> str:
    """`^⿰女子$(GHTJKPV)` -> `⿰女子`: drop the delimiters, the source tags
    and the variation indicator."""
    text = re.sub(r"\$\([^)]*\)", "", raw).strip()
    if text.startswith("^"):
        text = text[1:]
    if text.endswith("$"):
        text = text[:-1]
    return text.replace(VARIATION_INDICATOR, "").strip()


# One IDS token: an unencoded-component placeholder ({82}) or a single
# character (an operator or a glyph). Slicing by code point would cut {82}
# into four pieces, so operands are always counted in tokens.
TOKEN = re.compile(r"\{\d+\}|.", re.S)


def operands(ids: str) -> list:
    """The IDS's direct operands (`⿰女子` -> ['女', '子'],
    `⿱{82}日` -> ['{82}', '日'])."""
    if not ids:
        return []
    if ids[0] not in OPERATORS:
        return [ids]
    tokens = TOKEN.findall(ids)
    out, index = [], 1
    for _ in range(OPERATORS[tokens[0]]):
        need, start = 1, index
        while need > 0 and index < len(tokens):
            arity = OPERATORS.get(tokens[index])
            need += arity - 1 if arity else -1
            index += 1
        out.append("".join(tokens[start:index]))
        if index >= len(tokens):
            break
    return [piece for piece in out if piece]


def load_ids(path: str) -> tuple:
    """Read IDS.TXT: character -> raw IDS variants, plus the {n} expansion
    table from the file's header ({42} -> 彐 and friends)."""
    variants, expansions = {}, {}
    with open(path, encoding="utf-8-sig") as fh:
        for line in fh:
            if line.startswith("#"):
                fields = line.rstrip("\r\n").split("\t")
                if len(fields) >= 3 and re.fullmatch(r"\{\d+\}", fields[1].strip()):
                    key = fields[1].strip()
                    expansion = fields[3].strip() if len(fields) >= 4 else ""
                    if expansion and expansion != UNKNOWN:
                        expansions[key] = expansion
                continue
            fields = line.rstrip("\r\n").split("\t")
            if len(fields) < 3:
                continue
            character = fields[1]
            if len(character) != 1:
                continue
            variants.setdefault(character, []).extend(
                field for field in fields[2:] if field.strip())
    return variants, expansions


def expand(seq: list, expansions: dict, depth: int = 0) -> tuple:
    """Resolve operands into displayable parts.

    Returns (parts, dropped): `parts` are single-character glyphs in order,
    duplicates preserved; `dropped` counts operands that could not be reduced
    to one glyph (an unexpanded {n}, a ？, a subtractive fragment), which is
    what makes a row `incomplete`.
    """
    parts, dropped = [], 0
    for piece in seq:
        piece = piece.strip()
        if not piece or piece == UNKNOWN:
            dropped += 1
            continue
        if piece.startswith("{"):
            expansion = expansions.get(piece)
            if expansion is None:
                dropped += 1
            else:
                sub_parts, sub_dropped = expand(operands(expansion), expansions,
                                               depth + 1)
                parts.extend(sub_parts)
                dropped += sub_dropped
            continue
        if len(piece) == 1:
            glyph = COMPONENT_FORMS.get(piece, piece)
            if is_displayable(glyph):
                parts.append(glyph)
            else:
                dropped += 1
            continue
        if depth >= MAX_DEPTH:
            dropped += 1
            continue
        if piece[0] in OPERATORS:
            # ㇯ subtracts its second operand from the first; listing both as
            # parts would claim a component the character does not contain.
            if piece[0] == "㇯":
                dropped += 1
                continue
            sub_parts, sub_dropped = expand(operands(piece), expansions, depth + 1)
            parts.extend(sub_parts)
            dropped += sub_dropped
        else:
            # A multi-glyph leaf no IDS accounts for: nothing sensible to show.
            dropped += 1
    return parts, dropped


def parts_of(character: str, variants: list, expansions: dict) -> tuple:
    """The best part list for one character across its IDS variants.

    Returns (parts, dropped, atomic): the variant with the fewest dropped
    parts wins (BabelStone lists region-specific variants; one of them often
    uses only well-covered components), ties broken by file order.
    """
    best = None
    for raw in variants:
        ids = clean_ids(raw)
        seq = operands(ids)
        if not seq:
            continue
        if len(seq) == 1 and seq[0] == character:
            candidate = ([], 0, True)
        else:
            parts, dropped = expand(seq, expansions)
            candidate = (parts, dropped, False)
        if best is None or candidate[1] < best[1]:
            best = candidate
        if best[1] == 0:
            break
    return best or ([], 0, False)


# --- Unihan + CVDICT ---------------------------------------------------------


def load_unihan(path: str) -> tuple:
    """Read the three Unihan properties this database needs, straight out of
    the downloaded zip (no extraction): radical-stroke index, total strokes
    and the main pinyin reading, keyed by character."""
    radicals, strokes, mandarin = {}, {}, {}
    with zipfile.ZipFile(path) as archive:
        for line in archive.read("Unihan_IRGSources.txt").decode("utf-8").splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            codepoint, field, value = line.split("\t")
            if field == "kRSUnicode":
                radicals[codepoint] = value
            elif field == "kTotalStrokes":
                strokes[codepoint] = value
        for line in archive.read("Unihan_Readings.txt").decode("utf-8").splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            codepoint, field, value = line.split("\t")
            if field == "kMandarin":
                mandarin[codepoint] = value

    def by_character(table):
        out = {}
        for codepoint, value in table.items():
            try:
                out[chr(int(codepoint[2:], 16))] = value
            except (ValueError, OverflowError):
                continue
        return out

    return by_character(radicals), by_character(strokes), by_character(mandarin)


def parse_radical_stroke(value: str) -> tuple:
    """`38.3` -> (38, 3); `149'.7` -> (149, 7) (the apostrophe marks the
    radical's abbreviated form — 讠 for 言). Multiple entries can be listed;
    the first is the character's own."""
    fields = value.split()
    if not fields:
        return 0, 0
    number, _, rest = fields[0].partition(".")
    number = number.replace("'", "")
    try:
        return int(number), int(rest)
    except ValueError:
        return 0, 0


def load_readings(path: str) -> tuple:
    """`character -> [(pinyin, hanviet), …]` in CVDICT order, plus the set of
    characters with a single-character headword (the database's scope)."""
    readings, singles = {}, set()
    conn = sqlite3.connect(path)
    try:
        rows = conn.execute(
            "SELECT traditional, simplified, pinyin, hanviet FROM entries")
        for traditional, simplified, pinyin, hanviet in rows:
            first = hanviet.split(SEP)[0].split(",")[0].strip()
            for character in (simplified, traditional):
                if len(character) != 1:
                    continue
                singles.add(character)
                readings.setdefault(character, []).append((pinyin, first))
    finally:
        conn.close()
    return readings, singles


def load_charset(path: str) -> set:
    with open(path, encoding="utf-8") as fh:
        charset = json.load(fh)
    return set(charset.get("char_to_idx", {}))


# --- Row building ------------------------------------------------------------


def reading_for(character: str, readings: dict, mandarin: dict) -> tuple:
    """`(pinyin, hanviet)` for one character.

    pinyin comes from Unihan's kMandarin — lowercase and in diacritics, where
    CVDICT's first row can be a proper noun (相 -> "Xiāng"). The Hán-Việt
    reading is taken from the CVDICT row whose pinyin matches it (相 xiāng ->
    tương), falling back to the character's first row.
    """
    rows = readings.get(character, [])
    unihan = mandarin.get(character, "")
    pinyin = unihan.split()[0] if unihan else (rows[0][0] if rows else "")
    pinyin = pinyin.lower()
    hanviet = ""
    if rows:
        match = next((h for p, h in rows if p.lower() == pinyin and h), None)
        hanviet = match or rows[0][1]
    return pinyin, hanviet


def resolve_radical(character: str, parts: list, radical_of: dict,
                    readings: dict, mandarin: dict) -> tuple:
    """`(number, glyph, pinyin, hanviet, extra_strokes)`.

    The radical is named as the character writes it — never in the other
    script. Three steps, in order:

      1. a character that has no strokes beyond its radical and is written in
         the radical's non-canonical form names itself: Unihan marks those
         forms with an apostrophe in kRSUnicode (马 is 187'.0, 贝 154'.0, 讠
         149'.0, 丬 90.0/90'.0), and a canonical radical character (女 38.0,
         刀 18.0, 川 47.0) names itself too. So 马 shows 马 — not the Kangxi
         table's 馬 — while 馬 shows 馬;
      2. otherwise the radical is looked for among the character's own parts,
         where it carries its positional form (讠 for 说, 亻 for 你, 女 for
         好, 马 for 骑);
      3. only when the radical is buried inside a compound part does the
         canonical Kangxi character for the number stand in. A character that
         merely happens to have the same stroke count as its radical (刁, 孑,
         乡 — all "x.0" without the apostrophe) lands here, so it is shown
         with the real radical (刀, 子, 幺) rather than as its own radical.
    """
    raw = radical_of.get(character, "")
    number, extra = parse_radical_stroke(raw)
    if number <= 0:
        return 0, "", "", "", 0
    canonical = RADICALS[number - 1] if number <= len(RADICALS) else ""
    glyph = ""
    if extra == 0 and (character == canonical or "'" in raw):
        glyph = character
    if not glyph:
        for part in parts:
            part_number, _ = parse_radical_stroke(radical_of.get(part, ""))
            if part_number == number:
                glyph = part
                break
    if not glyph:
        glyph = canonical
    pinyin, hanviet = reading_for(glyph, readings, mandarin) if glyph else ("", "")
    return number, glyph, pinyin, hanviet, extra


def total_strokes_of(character: str, strokes: dict) -> int:
    value = strokes.get(character, "")
    try:
        return int(value.split()[0])
    except (IndexError, ValueError):
        return 0


def components_cell(parts: list, readings: dict, mandarin: dict) -> str:
    """`女 nǚ nữ` + `子 zǐ tử`, packed glyph/FIELD/pinyin/FIELD/hanviet."""
    packed = []
    for part in parts:
        pinyin, hanviet = reading_for(part, readings, mandarin)
        packed.append(FIELD.join((part, pinyin, hanviet)))
    return SEP.join(packed)


# --- Generation --------------------------------------------------------------


def generate(ids_path: str, unihan_path: str, dictionary_path: str,
             charset_path: str, out_db: str) -> None:
    for source in (ids_path, unihan_path, dictionary_path, charset_path):
        if not os.path.exists(source):
            sys.exit(f"error: cannot find '{source}'.")

    variants, expansions = load_ids(ids_path)
    radical_of, stroke_of, mandarin = load_unihan(unihan_path)
    readings, singles = load_readings(dictionary_path)
    targets = sorted(singles | load_charset(charset_path))

    rows = []
    stats = {"parts": 0, "atomic": 0, "incomplete": 0, "radical": 0,
             "no_data": 0, "part_count": []}
    for character in targets:
        parts, dropped, atomic = ([], 0, False)
        if character in variants:
            parts, dropped, atomic = parts_of(character, variants[character],
                                             expansions)
        number, glyph, pinyin, hanviet, extra = resolve_radical(
            character, parts, radical_of, readings, mandarin)
        if not number and not parts and not atomic:
            stats["no_data"] += 1
            continue
        rows.append((
            character,
            number,
            glyph,
            pinyin,
            hanviet,
            extra,
            total_strokes_of(character, stroke_of),
            components_cell(parts, readings, mandarin),
            int(atomic),
            int(dropped > 0),
        ))
        stats["parts"] += bool(parts)
        stats["atomic"] += atomic
        stats["incomplete"] += dropped > 0
        stats["radical"] += number > 0
        stats["part_count"].append(len(parts))

    conn = sqlite3.connect(out_db)
    # Build-time pragmas only: the shipped file is opened read-only.
    conn.execute("PRAGMA journal_mode = OFF")
    conn.execute("PRAGMA synchronous = OFF")
    cursor = conn.cursor()
    cursor.execute("DROP TABLE IF EXISTS characters;")
    cursor.execute(
        """
        CREATE TABLE characters (
            char            TEXT PRIMARY KEY,
            radical         INTEGER NOT NULL,
            radical_char    TEXT NOT NULL,
            radical_pinyin  TEXT NOT NULL,
            radical_hanviet TEXT NOT NULL,
            extra_strokes   INTEGER NOT NULL,
            total_strokes   INTEGER NOT NULL,
            components      TEXT NOT NULL,
            atomic          INTEGER NOT NULL,
            incomplete      INTEGER NOT NULL
        );
        """
    )
    cursor.executemany(
        "INSERT INTO characters (char, radical, radical_char, radical_pinyin, "
        "radical_hanviet, extra_strokes, total_strokes, components, atomic, "
        "incomplete) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);", rows)
    conn.commit()
    conn.close()

    counts = stats["part_count"]
    largest = max(counts) if counts else 0
    print(f"inserted {len(rows)} characters "
          f"({stats['no_data']} without any data skipped).")
    print(f"  parts: {stats['parts']} rows carry a decomposition "
          f"(max {largest} parts), {stats['atomic']} atomic, "
          f"{stats['incomplete']} incomplete.")
    print(f"  radical: {stats['radical']} rows carry a radical number.")
    print(f"database saved as: '{out_db}' "
          f"({os.path.getsize(out_db) / 1_048_576:.1f} MB).")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit(f"usage: {os.path.basename(sys.argv[0])} <IDS.TXT> "
                 f"<Unihan.zip> <dictionary.db> <charset.json> <output.db>")
    generate(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
