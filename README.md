# HanViet

An offline iPhone/iPad app for looking up Chinese characters and words from
handwriting, Pinyin or Hán-Việt readings — with Vietnamese definitions.

Draw a Chinese character with your finger and the app recognises it (simplified
or traditional, one model for both), or type Pinyin/Hán-Việt to find the
headword you mean. Look anything up and you get the pinyin, the Hán-Việt
reading, the Vietnamese definition, the character's radical and parts, its most
frequent compounds, and an animated stroke-order diagram.

Everything — the dictionary, the character data, the stroke data and the
recognition model — ships inside the app, so recognition and lookup work fully
offline. There are no accounts and no analytics, and the only network access is
one optional fallback: if you animate a character that is not among the 9,510
in the bundled stroke database, its stroke data is fetched from jsDelivr's
`hanzi-writer-data` CDN (and the animation is simply unavailable offline).

## Features

- **Handwriting recognition** — draw on the canvas; the top candidates appear
  with their probabilities after a 200 ms pause. One INT8 ncnn model covers
  both simplified and traditional glyphs (9,574 output classes), and inference
  runs on a background queue so the UI never stalls.
- **Editable text box** — tap a candidate to append it (tap a different card
  in the same row to swap the character you just placed), or type/paste Han
  characters yourself. Capped at 8 characters so the result cards stay
  readable.
- **Romanised input** — type Pinyin (`xuexi`, `xué xí`, `xue2 xi2`) or
  Hán-Việt (`học tập`, `hải`) and pick the headword from a candidate sheet.
  The tone marks route the query: Hán-Việt-only marks search Hán-Việt, pinyin
  marks search Pinyin, an unmarked spelling searches both (in separate tabs).
  Exact matches come first.
- **Dictionary lookup** — the input is segmented into word cards (Natural
  Language tokenizer repaired against the dictionary), each card resolving to
  CVDICT entries with pinyin, Hán-Việt readings and Vietnamese definitions.
  Simplified and traditional spellings are cross-referenced: a simplified box
  shows the traditional form (学习 → 學習) and vice versa.
- **Character details** — for single characters: radical (as the character
  writes it, e.g. 讠 for 说), stroke count, parts, and that character's most
  frequent dictionary words.
- **Stroke-order animation** — tap a character box to loop the stroke-order
  animation (HanziWriterKit, with hanzi-writer and the stroke data bundled
  locally), including the other script's glyph (学 ⇄ 學). Characters outside
  the bundled stroke database fall back to the `hanzi-writer-data` CDN.
- **Lookup history** — the last 50 successful lookups, newest first, persisted
  across launches; tap a row to run it again, with its readings shown.
- **Settings** — per-stage recognition timings (total, preprocess, ncnn),
  an About list of what is bundled, and the third-party license texts.
- **Dark mode** — the canvas follows the system appearance while the image
  handed to the recogniser always stays white paper + black ink, as trained.

## Repository layout

| Path | What it is |
|---|---|
| `hanviet.xcodeproj` | The Xcode project (app target `hanviet`, display name **HanViet**) |
| `hanviet/` | SwiftUI app sources, the native engine, the bundled data and license texts |
| `tests/` | Host-side test programs (Swift and C++) compiled directly by the test scripts |
| `scripts/` | Data fetchers/generators (`fetch_*.sh`, `gen_*.py`) and the test runner |
| `docs/` | Static App Store pages — `privacy.html` (Privacy Policy URL) and `support.html` (Support URL), served by GitHub Pages |
| `third_party/` | Vendored binary dependencies — **gitignored**, fetched by script |

Inside `hanviet/`:

| File | Role |
|---|---|
| `ContentView.swift` | Main screen, `RecognitionModel` (the app's state machine) and the DEBUG self-tests |
| `DrawingCanvas.swift` | SwiftUI canvas, `CanvasRenderer` (strokes → raster), `CanvasPalette` |
| `StrokeCollector.swift` | Stroke separation, point storage and the bitmap size rules (`RasterCanvas`) |
| `Native/` | C++ engine + `preprocess.c` + Objective-C++ wrapper bridging to the model |
| `ScriptDetector.swift` | Simplified/traditional/mixed/romanised classification of the text box |
| `Segmenter.swift` | Splits input into dictionary word cards (NLTokenizer + dictionary repair) |
| `DictionaryDatabase.swift` | Read-only SQLite access to `dictionary.db` |
| `InputSearch.swift` | Pinyin / Hán-Việt key normalisation for the candidate sheet |
| `InputCandidatesSheet.swift` | The romanised-input picker |
| `LookupSession.swift` | Everything the results screen needs, precomputed off the main actor |
| `LookupResultView.swift` | Results screen, character boxes and the stroke-animation popup |
| `LookupHistory.swift`, `HistorySheet.swift` | Persisted lookup history and its sheet |
| `CharacterDataStore.swift` | Reader for `character_data.db` (radicals, parts, stroke counts) |
| `StrokeDataStore.swift` | Reader for `stroke_data.db` (stroke outlines/medians) |
| `SettingsView.swift`, `LicensesView.swift` | Settings sheet and the licenses screen |
| `Dictionary/`, `CharacterData/`, `StrokeData/`, `Model/` | The bundled databases and model (see below) |

## Requirements

- A current **Xcode** release (the project targets the toolchain's recommended
  iOS deployment target and supports iPhone and iPad; Swift 5 language mode
  with default `MainActor` isolation, `gnu++20` for the native engine).
- `sqlite3` and `python3` (both ship with macOS) — only for the data
  regeneration scripts and the host-side tests.

## Getting started

```bash
git clone https://github.com/tontran76/hanviet.git
cd hanviet
scripts/fetch_ncnn.sh          # downloads ncnn + openmp xcframeworks into third_party/
open hanviet.xcodeproj
```

Then pick an iOS Simulator (or your device; set a signing team for a device
build) and run. Xcode creates the `hanviet` scheme automatically on first open —
no scheme file is committed, and nothing else needs resolving: the dictionary,
stroke data, character data and model are all checked in, and the only SwiftPM
dependency (`HanziWriterKit`, pinned in `Package.resolved`) is fetched by Xcode.

`third_party/` is the one thing a fresh clone is missing. It is gitignored
because the two xcframeworks are large binaries; `scripts/fetch_ncnn.sh` pulls
Tencent's ncnn release (`ncnn.xcframework`, `openmp.xcframework`). The build
will fail to link the native engine until it has been run.

## How it works

The app is organised in three layers:

1. **Input and UI (SwiftUI, main actor).** `DrawingCanvas` records strokes with
   a `DragGesture`; on touch-up a 200 ms debounce fires `onSettled`.
   `CanvasRenderer` rasterises the strokes to a whole-pixel bitmap using the
   same pen width the user drew with (10 pt), so what you see is what the model
   gets. The drawing feeds `RecognitionModel`, which owns the candidate row, the
   text box, lookup state and history.
2. **Recognition plumbing (background queue).** `HandwrittenEngineWrapper`
   (Objective-C++) converts the bitmap to greyscale and hands it to the C/C++
   engine.
3. **Native engine (C++/C + ncnn).** `preprocess.c` crops to the ink, scales to
   the canvas and normalises to the exact 64×64 float input the model was
   trained on; `HandwrittenEngine.cpp` runs ncnn, applies softmax and returns
   the top-k candidates with per-stage timings. The same C preprocessing source
   is shared with the training/Android pipeline so there is no preprocessing
   drift. A cold launch loads the model off the main thread behind a spinner.

Lookup follows a separate path on the same serial background queue:
`Segmenter` splits the text into word cards (NLTokenizer boundaries repaired
against the dictionary key set), `LookupSession.build` resolves every card
against `dictionary.db` up front and attaches each character's structure from
`character_data.db`, and the main actor only receives the finished session.

Simplified vs traditional is never a setting: `ScriptDetector` classifies the
text box on every edit, the results screen renders in that script (falling back
to the last decisive script when the text is ambiguous), and both spellings are
cross-referenced in the results.

## Bundled data

| Asset | Size | Contents | Source | License |
|---|---|---|---|---|
| `hanviet/Dictionary/dictionary.db` | 25 MB | 122,596 entries: headwords, definitions, pinyin, Hán-Việt readings, frequent compounds, word-frequency rank | CVDICT + hanviet-pinyin-wordlist + jieba word frequencies | CC BY-SA 4.0 (CVDICT), MIT (wordlist), MIT (jieba) |
| `hanviet/CharacterData/character_data.db` | 1.1 MB | 14,665 characters: radical, stroke counts, parts, readings | Unihan 18.0.0 + BabelStone IDS.TXT | Unicode License v3, BabelStone free use |
| `hanviet/StrokeData/stroke_data.db` | 37 MB | 9,510 characters: stroke outlines, medians and order | hanzi-writer-data 2.0.0 (Make Me a Hanzi) | Arphic Public License |
| `hanviet/Model/` | 14 MB | `model.ncnn.param` / `model.ncnn.bin` (INT8) + `charset.json` — 9,574 classes | Trained for this app on the Handwritten (HCCR) pipeline | Apache 2.0 (pipeline) |
| `third_party/ncnn.xcframework`, `openmp.xcframework` | — | ncnn + OpenMP runtimes, linked statically | Tencent/ncnn release | BSD 3-Clause, Apache 2.0 with LLVM exceptions |

Every file above except `third_party/` is committed, so a clone builds without
running Python or downloading any data asset. The `scripts/fetch_*.sh` scripts
exist to **regenerate** the bundled assets when an upstream source changes:

```bash
scripts/fetch_dictionary.sh --update        # re-download CVDICT + wordlist + word freq, rebuild dictionary.db
scripts/fetch_stroke_data.sh --update       # re-download hanzi-writer-data, rebuild stroke_data.db
scripts/fetch_character_data.sh --update    # re-download Unihan + IDS, rebuild character_data.db
scripts/fetch_model.sh --update --src ~/git/hanviet-hccr   # re-copy the exported model from the training repo
```

Without `--update` each script is a no-op when its output already exists.
Downloads are cached in the gitignored `third_party/`. The generators live in
this repo (`scripts/gen_sqlite.py`, `scripts/gen_character_db.py`,
`scripts/gen_stroke_db.py`), so the databases are reproducible.

The handwriting model is trained separately in the sibling `hanviet-hccr`
repository, which exports the INT8 ncnn files `fetch_model.sh` copies in.

## Tests

```bash
scripts/test_all.sh                 # the 9 host-side suites (~12 s)
scripts/test_all.sh --sim           # + the 8 in-simulator checks (~1 min)
scripts/test_all.sh segmenter       # named suites only
scripts/test_all.sh --sim sim_input # one simulator check
scripts/test_all.sh --list          # what can be run
```

**Host suites** compile the production sources with `swiftc`/`clang` (exactly
the code the app ships) and run real assertions against the bundled databases.
They need only the Xcode toolchain, `sqlite3` and `python3`, and each can be
run on its own as `scripts/<name>.sh`:

| Suite | Covers |
|---|---|
| `native_smoke` | Builds the real engine (`HandwrittenEngine.cpp` + `preprocess.c` + ncnn macOS slice) and runs the bundled INT8 model on synthetic strokes. Requires `third_party/ncnn.xcframework`. |
| `stroke_collector_test` | Stroke separation (`StrokeCollector`) |
| `segmenter_test` | Word segmentation, dictionary lookup and sessions (`Segmenter`, `DictionaryDatabase`, `LookupSession`) |
| `script_detector_test` | Simplified/traditional/romanised classification (`ScriptDetector`) |
| `lookup_history_test` | History ordering, dedup, 50-entry cap, persistence |
| `stroke_data_test` | `stroke_data.db` completeness and decoding (`StrokeDataStore`) |
| `character_data_test` | `character_data.db` completeness and decoding (`CharacterDataStore`) |
| `input_search_test` | Pinyin / Hán-Việt key normalisation and candidate queries |
| `licenses_test` | Every license shown in the app resolves to a bundled file (and, if a built `.app` exists, byte-for-byte through the bundle) |

**Simulator checks** are DEBUG-only launch-argument hooks: each drives the UI,
prints a `[HCCR-…] -> PASS/FAIL` verdict to the console, and fails the runner
if the verdict never arrives. `--sim` builds and installs the app first.
Environment: `SIM_TIMEOUT` (seconds per check, default 60), `SIM_DEVICE` (name
or UDID to boot when no simulator is running).

| Check | Launch argument | Verifies |
|---|---|---|
| `sim_detect` | `-HCCRDetectionTest` | Text-box rules: script detection, lookup gate, hints |
| `sim_stroke` | `-HCCRAutoStrokeTest` | Two simulated strokes stay separate (十) |
| `sim_select` | `-HCCRAutoSelectTest` | Candidate tap inserts, canvas clears, row kept; second tap swaps in place; canvas never resizes |
| `sim_smallink` | `-HCCRSmallInkTest` | Small-ink recognition regression (中 at a third of the canvas) |
| `sim_input` | `-HCCRInputTest phong` | Romanised input opens the candidate sheet with matches |
| `sim_lookup` | `-HCCRALookupTest` | Real lookups produce a results screen with cards |
| `sim_history` | `-HCCRHistoryTest` | History sheet lists seeded entries |
| `sim_licenses` | `-HCCRSettingsTest licenses` | Settings pushes the Licenses screen |

Other DEBUG launch arguments are handy for scripted screenshots or manual
checks: `-HCCRTraditionalLookupTest` (traditional results layouts),
`-HCCRDetectHintTest` (leaves an invalid input to capture the hint and disabled
Look up button), `-HCCRHistoryTestFocus` (history icon hidden while typing),
`-HCCRKeyboardTest`, `-HCCRStartupDelay` (holds the startup spinner for a few
seconds), `-HCCRStrokeTest` (opens the first character's stroke-order popup),
`-HCCRStrokeAlternate` (opens it on the other script's glyph) and
`-HCCRStrokeOffline` (forbids the CDN fallback, proving the bundled stroke
database alone drives the animation). They are compiled out of release builds.

## Licensing

The app's own code is **MIT licensed** — see [`LICENSE`](LICENSE).

The bundled data and the native runtime carry their own obligations, all
summarised in [`hanviet/Licenses/ATTRIBUTION.txt`](hanviet/Licenses/ATTRIBUTION.txt)
and shown in the app under **Settings → Licenses** (the full texts ship next to
it in `hanviet/Licenses/`). In short:

- **CVDICT** (headwords, definitions, Hán-Việt readings) — CC BY-SA 4.0. The
  Vietnamese glosses are machine-translated from CC-CEDICT, so some
  translations may be inaccurate; the share-alike term follows the dictionary
  data.
- **hanviet-pinyin-wordlist** — MIT. **jieba** (word frequencies) — MIT.
- **hanzi-writer-data 2.0.0** / Make Me a Hanzi (stroke outlines and order) —
  Arphic Public License.
- **Unihan 18.0.0** — Unicode License v3. **BabelStone IDS.TXT** — free for
  personal and commercial use.
- **Hanzi Writer** and **HanziWriterKit** — MIT. **ncnn** — BSD 3-Clause.
  **libomp** — Apache 2.0 with LLVM exceptions. **Handwritten (HCCR)** — Apache
  2.0 (the preprocessing/ncnn pipeline this app ports).

## Credits

Thanks to Phong Phan (CVDICT, hanviet-pinyin-wordlist), David Chanin (Hanzi
Writer, hanzi-writer-data, Make Me a Hanzi), Andrew West (BabelStone IDS), the
Unicode Consortium, Sun Junyi (jieba), Tencent (ncnn) and Ismantic
(Handwritten).
