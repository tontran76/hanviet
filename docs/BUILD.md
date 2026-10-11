# hanviet — iOS build configuration (NCNN + native C pipeline)

Offline real-time handwritten Chinese recognition for iOS, ported from
`Ismantic/Handwritten`. This document is **Deliverable 3**: the exact Xcode
(and optional CMake) configuration needed to link `ncnn.xcframework`, compile
the repo's shared `preprocess.c`, and embed the model bundle assets.

## 1. Layout

**Minimum OS: iOS 26.0** (`IPHONEOS_DEPLOYMENT_TARGET = 26.0` in both target
configs; `SUPPORTED_PLATFORMS = iphoneos iphonesimulator`). The vendored
`ncnn`/`openmp` xcframework binaries declare `minos 13.0`, so they impose no
additional floor. No iOS 27-only APIs are used — the project builds clean for
the 26.0 floor (the compiler emits no availability diagnostics).

```
hanviet/
├── hanviet/                        # PBXFileSystemSynchronizedRootGroup
│   ├── hanviet-Bridging-Header.h   # Deliverable 1: Swift <-> ObjC(++) bridge
│   ├── ContentView.swift           # Layer 1: UI + async pipeline
│   ├── DrawingCanvas.swift         # Layer 1: canvas + debounce + rasterizer
│   ├── Segmenter.swift             # input -> dictionary word cards (hybrid:
│   │                                #   NLTokenizer boundaries + CVDICT repair)
│   ├── ScriptDetector.swift        # simplified/traditional input classification
│   ├── DictionaryDatabase.swift    # read-only SQLite over dictionary.db
│   ├── StrokeDataStore.swift       # read-only SQLite over stroke_data.db
│   ├── LookupSession.swift         # cards + matches + readings + frequent words
│   ├── LookupResultView.swift      # Layer 1: dictionary results screen
│   ├── LookupHistory.swift         # last 50 lookups (UserDefaults, host-tested)
│   ├── SettingsView.swift          # Layer 1: settings sheet (history + default)
│   ├── Dictionary/
│   │   └── dictionary.db           # CVDICT + Hán-Việt + word freq (17 MB,
│   │                                #   committed, see 3.7 and 3.9)
│   ├── StrokeData/
│   │   └── stroke_data.db          # stroke order (37 MB, committed, see 3.8)
│   ├── Native/
│   │   ├── preprocess.c/.h         # VERBATIM copy of src/cpp/ (zero drift)
│   │   ├── HandwrittenEngine.hpp/.cpp   # Layer 3: NCNN runner
│   │   └── HandwrittenEngineWrapper.h/.mm  # Layer 2: ObjC++ facade
│   ├── Model/                      # simplified model (copied to bundle root)
│   │   ├── model.ncnn.param  (7.6 KB,  in0 -> out0, 3755 logits)
│   │   ├── model.ncnn.bin    (4.1 MB, INT8)
│   │   └── charset.json      (3,755 characters)
│   └── ModelTraditional/           # traditional model (see 3.5)
│       ├── model-trad.ncnn.param  (7.5 KB,  in0 -> out0, 4803 logits)
│       ├── model-trad.ncnn.bin    (8.1 MB, INT8)
│       └── charset-trad.json      (4,803 characters)
├── third_party/                    # NOT in the synced group (vendored, gitignored)
│   ├── ncnn.xcframework            # ncnn-20260526-apple.zip (CPU-only)
│   └── openmp.xcframework          # required: ncnn references omp_* symbols
├── scripts/fetch_ncnn.sh           # downloads/unzips both xcframeworks
├── scripts/fetch_dictionary.sh     # refreshes dictionary.db (see 3.7)
├── scripts/gen_sqlite.py           # CVDICT + hanviet.csv + word freq -> db
├── scripts/fetch_stroke_data.sh    # refreshes stroke_data.db (see 3.8)
├── scripts/gen_stroke_db.py        # hanzi-writer-data -> stroke_data.db
├── scripts/fetch_traditional_model.sh  # refreshes the traditional model (3.5)
├── scripts/native_smoke.sh         # host-side end-to-end test (both models)
├── scripts/segmenter_test.sh       # host-side segmentation + pinyin test
├── scripts/script_detector_test.sh # host-side simplified/traditional detector
├── scripts/lookup_history_test.sh  # host-side lookup history store test
├── scripts/stroke_data_test.sh     # bundled stroke database test (host)
└── tests/engine_smoke.cpp
```

## 2. Deliverable 1 — Bridging header rules

`hanviet/hanviet-Bridging-Header.h` imports **only** the plain ObjC header:

```objc
#import "Native/HandwrittenEngineWrapper.h"
```

Build setting (target *hanviet*, **both** Debug and Release):

```
SWIFT_OBJC_BRIDGING_HEADER = hanviet/hanviet-Bridging-Header.h;
```

Rules:
1. Never import C++/STL into the bridging header — Swift cannot parse it.
   All C++ (`HandwrittenEngine`, `ncnn::Net`, `std::vector`) stays inside
   `HandwrittenEngineWrapper.mm`.
2. Paths are relative to the header's own directory (`hanviet/`).
3. `.mm`, `.cpp`, `.c`, `.swift` added anywhere under `hanviet/` are compiled
   automatically (synchronized folder) — no PBXBuildFile bookkeeping needed.

## 3. Xcode configuration breakdown

### 3.1 Fetch dependencies

```bash
scripts/fetch_ncnn.sh     # -> third_party/ncnn.xcframework + openmp.xcframework
```

### 3.2 Link the xcframeworks (Frameworks build phase)

| Object | Value |
|---|---|
| `PBXFileReference` | `path = third_party/ncnn.xcframework; sourceTree = SOURCE_ROOT; lastKnownFileType = wrapper.xcframework` (same for `openmp.xcframework`) |
| `PBXFrameworksBuildPhase` (6813823C) | both file refs as `PBXBuildFile` |

Xcode resolves the correct slice per destination automatically
(`ios-arm64` device / `ios-arm64_x86_64-simulator` / `macos-*` / `xros-*`) and
passes `-F <slice dir>` + `-framework ncnn` for you.

### 3.3 Header search paths (must be SDK-conditional)

ncnn ships headers as `ncnn.framework/Headers/ncnn/*.h`, so plain `-F` framework
lookup does **not** find `<ncnn/net.h>`; an `-I` path is required. Also
`platform.h` differs per slice (ARM NEON flags on device vs AVX flags on
simulator/macOS), so the path must switch per SDK:

```
HEADER_SEARCH_PATHS = ("$(inherited)",
    "$(SRCROOT)/third_party/ncnn.xcframework/ios-arm64/ncnn.framework/Headers");
HEADER_SEARCH_PATHS[sdk=iphonesimulator*] = ("$(inherited)",
    "$(SRCROOT)/third_party/ncnn.xcframework/ios-arm64_x86_64-simulator/ncnn.framework/Headers");
HEADER_SEARCH_PATHS[sdk=macosx*]           = ("$(inherited)",
    "$(SRCROOT)/third_party/ncnn.xcframework/macos-arm64_x86_64/ncnn.framework/Headers");
HEADER_SEARCH_PATHS[sdk=xros*]             = ("$(inherited)",
    "$(SRCROOT)/third_party/ncnn.xcframework/xros-arm64/ncnn.framework/Headers");
HEADER_SEARCH_PATHS[sdk=xrsimulator*]      = ("$(inherited)",
    "$(SRCROOT)/third_party/ncnn.xcframework/xros-arm64_x86_64-simulator/ncnn.framework/Headers");
```

### 3.4 Other flags

```
OTHER_LDFLAGS          = ("$(inherited)", "-lc++");          # C++ runtime for .mm/.cpp
OTHER_CFLAGS           = ("$(inherited)", "-Wno-quoted-include-in-framework-header");
OTHER_CPLUSPLUSFLAGS   = ("$(inherited)", "-Wno-quoted-include-in-framework-header");
CLANG_CXX_LANGUAGE_STANDARD = gnu++20;                        # project-level
```

`openmp.xcframework` must be linked too: `nm -u libncnn.a | grep omp_` shows
undefined `_omp_get_thread_num` etc. (ncnn is built with `NCNN_OPENMP=ON`).

### 3.5 Model assets (bundle embedding)

The app ships **one handwriting model per script** — simplified and
traditional — and picks between them with the Simplified/Traditional switch
(see 3.5.1). Both live inside the synchronized root group, so Xcode's
Resources build phase copies them into the app bundle root — no manual phase
entry. Because the sync group copies `hanviet/**` **flat** and lookups are by
name (`Bundle.main.path(forResource:ofType:)`), the two asset sets must use
distinct file names or they would collide:

| Script | Directory | Param / bin / charset (bundle names) | Classes |
|---|---|---|---|
| Simplified | `hanviet/Model/` | `model.ncnn.param` / `model.ncnn.bin` / `charset.json` | 3,755 |
| Traditional | `hanviet/ModelTraditional/` | `model-trad.ncnn.param` / `model-trad.ncnn.bin` / `charset-trad.json` | 4,803 |

Verify after a build:

```bash
ls "$BUILT_PRODUCTS_DIR/hanviet.app" | grep -E 'param|bin|json'
# charset-trad.json  charset.json
# model-trad.ncnn.bin  model-trad.ncnn.param
# model.ncnn.bin       model.ncnn.param
```

Both are built by the same Layer 3 runner: MobileNetV2, 1-channel 64×64 input
on blob `in0`, logits on blob `out0`, INT8 weights, and the *same*
`preprocess.c` — the traditional model was trained with
`traditional-hccr/normalize.py`, a byte-identical port of that C source. So
`HandwrittenEngine` is agnostic to which one it holds;
`RecognitionModel.init` builds one `HandwrittenEngineWrapper` per asset set
and only the selected script's engine runs a given recognition (they share
the one serial inference queue). Loading both costs ~13 MB of weights and
neither is touched while the other runs.

Both pairs are **committed** to the repo (like `dictionary.db`): a fresh clone
builds with no Python and no network. To refresh the traditional model from
its training repo (`traditional-hccr`):

```bash
scripts/fetch_traditional_model.sh            # no-op while the files exist
scripts/fetch_traditional_model.sh --update   # re-copy the INT8 export
scripts/fetch_traditional_model.sh --update --src ~/git/traditional-hccr
```

The INT8 export (`model-int8.param` + `model-int8.bin`) is used; the
non-quantized `model-opt.*` pair is the fallback if the bundled ncnn ever
rejects the INT8 net. `scripts/native_smoke.sh` runs both shipped models on
synthetic strokes and asserts the class counts (3,755 / 4,803).

#### 3.5.1 Script switch (auto-detected, then locked)

The Simplified/Traditional picker selects which model recognizes the drawn
character *and* which script the results screen treats as the headword. The
mode follows the text box:

| Text box (`ScriptDetector`) | Picker | Mode | Look up |
|---|---|---|---|
| `.empty` (empty / whitespace / punctuation only) | **enabled** | user's choice | disabled |
| `.simplified` | locked → Simplified | set to Simplified | enabled |
| `.traditional` | locked → Traditional | set to Traditional | enabled |
| `.ambiguous` (你好, 中, 今天) | locked | unchanged | enabled |
| `.invalid(.mixed)` | locked | unchanged | disabled + hint |
| `.invalid(.nonChinese)` | locked | unchanged | disabled + hint |

`RecognitionModel.textFieldDidChange(_:)` runs on every edit the user makes
**to the text box** — typing, pasting, the keyboard's clear — and which the
`TextField` binding routes there explicitly. It caps the input, classifies it
and, when the result is decisively simplified or traditional, sets `script`.
The lock itself is derived, not stored: `canToggleMode` is
`!inputScript.locksMode`, i.e. true only on an empty box, which is what
disables the picker (`.disabled(!model.canToggleMode)`). So as soon as there
is text its script has been detected and the mode is pinned to it — the two
scripts can never be mixed; clear the box to change modes.
`InputScript.isLookupable` (not `.empty`, not `.invalid`) gates the Look up
button, and `InputScript.problem` supplies the hint shown under the text box
("Only Chinese characters can be looked up" / "Input mixes simplified and
traditional characters") in a fixed-height slot so the canvas never resizes.

Script-neutral text (`.ambiguous`) is valid whichever mode is active, so it
leaves the mode where it was and is simply locked along with the rest
(identical headwords in both scripts; only the expanded frequent-word lists
follow the mode). Text that cannot be resolved — a mixture like 学發, or a
non-Han token like `abc` — locks the switch too and disables Look up until it
is corrected; a consequence is that CVDICT's latin rows (`3C`, `3P`, `%`)
can no longer be looked up.

Only typing/pasting drives the switch. A **recognized character never does**:
tapping a candidate calls `RecognitionModel.select`, which refreshes
`inputScript` (so the box locks and Look up is re-validated) but never touches
`script`. That edit is an *output* of the selected model, and four characters
in the simplified charset (乾 俱 著 藉) are read as traditional by
`CFStringTransform`, so a tap could otherwise jump a simplified session to
Traditional — whose model cannot read simplified glyph shapes.

Switching the mode **clears the candidate row** (`RecognitionModel.scriptDidChange`,
wired to ContentView's `.onChange(of: model.script)`): its characters were
read by the other model, so leaving them selectable would let a simplified
candidate land in a traditional session once the box is empty again — the
mode lock would be defeated by the row. With strokes still on the canvas it
then **re-runs recognition on them**, so drawing a character in one mode and
switching to the other shows that model's reading of the same drawing — no
need to draw it again. Strokes are not text, so this composes with the lock:
with the box empty the picker is enabled, and a drawn character can be
re-read at will until it is tapped into the box. Each pass is stamped
(`recognitionGeneration`) so a slow in-flight run can never land on top of the
newer one.

`hanviet/ScriptDetector.swift` is the classifier (host-tested; `form(of:in:)`
is also used by `LookupSession` as a display fallback): per character,
Foundation's `CFStringTransform` ("Traditional-Simplified" /
"Simplified-Traditional") tells simplified-only (发), traditional-only (發)
and common (中) apart; whitespace and punctuation are ignored; any other
non-Han token — latin, digits, emoji — reads as `.invalid(.nonChinese)`, a
mixture of the two scripts as `.invalid(.mixed)`, all-common text (你好) as
`.ambiguous`, and nothing but whitespace/punctuation as `.empty`.

DEBUG builds log which pipeline each stroke uses
(`[HCCR] recognize script=simplified usingSimplifiedEngine=yes`), and the
`-HCCRAutoStrokeTest`, `-HCCRAutoSelectTest`, `-HCCRModeSwitchTest`,
`-HCCRSmallInkTest` and `-HCCRDetectionTest` launch arguments exercise the
recognition pipeline, candidate selection, the mode-switch re-run, the small-ink
pen rule (3.6) and the text-box rules headlessly (scrape the console for
`[HCCR]`, `[HCCR-SELECT]`, `[HCCR-MODESWITCH]`, `[HCCR-SMALLINK]`,
`[HCCR-DETECT]`). `-HCCRDetectHintTest` just parks a mixed-script input in the
box so the hint line, the locked picker and the disabled Look up button can be
screenshotted together.


### 3.6 Rasterization: pen width vs. drawn size

`CanvasRenderer` (in `hanviet/DrawingCanvas.swift`) turns the strokes into the
grayscale image the engine takes: white paper, black round-cap strokes, drawn at
the same pen width the user draws with (`RecognitionModel.strokeWidth`, 14 pt).

That pen width matters more than it looks. The engine's input is the ink's
*bounding box* scaled to a 56 px square (`preprocess.c`), so what the model sees
is the pen width **relative to the character**, not in points — and that ratio
decides recognition. Measured over 100 neutral characters with the shipped
models:

| pen / ink | 3.5 % | 4.5 % | 5.0 % | 5.5 % | 6.5 % | 8.0 % | 12 % | 16 % |
|---|---|---|---|---|---|---|---|---|
| simplified (3755) | 99 | 98 | 97 | 98 | 97 | 95 | 10/24 | 1/24 |
| traditional (4803) | 98 | 99 | 99 | 100 | 100 | 94 | 11/24 | 3/24 |

(the last two columns are the 24-character sweep, included because they show
the cliff: past ~9 % the strokes merge and the model reads the blobs —
中 → 申, 口 → 田, 日 → 目.)

At 14 pt that cliff only comes into reach for small writing: a character as tall
as a third of the 370 pt canvas is 12.6 % pen (a hand-drawn 中 there scores
中 55 % / 申 33 %), and at a quarter of the canvas it is 17 % (the models read
呻/申). Half a canvas or more is ≤ 8 % and solid. So the raster is drawn at the
user's pen width as-is — no adjustment. A `RasterPen` cap at 5 % of the ink was
implemented and then removed again: the reported 中 → 申 failure turned out to be
the unpainted raster edge below, not the pen, and the app tests solidly at the
sizes people actually write at.

`RasterCanvas.pixelSize(for:)` handles the other half of the rasterization: the
canvas is **rounded up to whole pixels** before rendering. The layout hands the
canvas fractional sizes (339.33 pt once the results row is on screen, while a
fresh canvas is a whole 370), and `UIGraphicsImageRenderer` allocates
`ceil(size)` pixels — so filling a 339.33 pt rect left the last column and row
unpainted, i.e. dark. `preprocess.c` crops to the ink bounding box, so those
stray pixels *became* the ink and the real strokes were squeezed into a fraction
of the 64×64 input (a small 中 came back as 斑, in both modes). Rounding up makes
the white fill cover the whole bitmap. This is pinned by the same host test.

That fractional size came from the canvas being resized by the results row, so
the canvas is now **constant**: `ContentView.resultPanel` is pinned to exactly
one candidate card high by laying out an invisible prototype card (see
`candidateCard(for:)`), which is the only state-dependent part of the layout. The
VStack spacing is 10 pt to pay for the taller panel, so the canvas stays at its
full 370×370 in the empty state *and* while the candidate row is on screen —
`-HCCRAutoSelectTest` asserts exactly that
(`[HCCR-SELECT] canvas 370.0x370.0 -> 370.0x370.0 -> PASS (constant)`). Without
the pin the canvas used to shrink to 339.33 pt (itself fractional) as soon as
results appeared.

### 3.7 Dictionary (CVDICT SQLite)

The lookup flow queries a single SQLite file: `entries` holds the 122,596
CVDICT rows plus each row's Hán-Việt readings and, on single-character rows,
that character's most frequent words (see 3.9). One table, one database — a
lookup never opens a second file or derives a reading at runtime.

| Object | Value |
|---|---|
| `PBXFileReference` (68138306) | `libsqlite3.tbd`, `sourceTree = SDKROOT`, `path = usr/lib/libsqlite3.tbd` |
| `PBXBuildFile` (68138305) | in the `PBXFrameworksBuildPhase` (6813823C) alongside ncnn/openmp |

Swift accesses it with `import SQLite3` (SDK Clang module) — the explicit
`.tbd` entry keeps the link visible and independent of autolinking.

`dictionary.db` is **committed** to this repo (like `model.ncnn.bin`): a
fresh clone builds with no Python and no network. The script below exists to
*refresh* it when any of the three upstream sources changes:

```bash
scripts/fetch_dictionary.sh            # no-op while the db is present
scripts/fetch_dictionary.sh --update   # re-download every source + rebuild
scripts/fetch_dictionary.sh --update --dir ~/git/CVDICT   # local CVDICT.u8
```

* Generator: `scripts/gen_sqlite.py <CVDICT.u8> <hanviet.csv> <word-freq.txt>
  <out.db>` — folds all three sources into the `entries` table plus the
  `idx_simplified` / `idx_traditional` indexes that back
  `DictionaryDatabase`'s exact lookups and prefix range scans.
* Sources and the columns they fill, each with an environment override:
  * `traditional`, `simplified`, `pinyin`, `definition` ← `CVDICT.u8`
    (`--dir` / `CVDICT_DIR` / `CVDICT_URL`);
  * `hanviet` ← `hanviet.csv` (`HANVIET_CSV` / `HANVIET_URL`);
  * `phrases` ← the BCC multi-domain word-frequency list (`WORD_FREQ_FILE` /
    `WORD_FREQ_URL`).
* `CVDICT.u8` comes from a local checkout when `--dir <path>` (or
  `CVDICT_DIR`) is supplied — handy for testing an upstream fix before it
  lands on GitHub; otherwise from
  `https://raw.githubusercontent.com/ph0ngp/CVDICT/main/CVDICT.u8`. All
  downloads are cached in the gitignored `third_party/` (`CVDICT/`,
  `hanviet-wordlist/`, `bcc-word-freq/`).
* Regeneration writes `dictionary.db.tmp` and renames it into place, so a
  failed run can never leave a half-written database in the tree.
* CVDICT writes pinyin with number tones; the generator stores the diacritic
  display form in the `pinyin` column (`xue2 xi2` → `xué xí`) and applies the
  same conversion to the `[...]` cross-reference pinyin inside Vietnamese
  definitions (`... 拜拜[bai2 bai2]` → `... 拜拜[bái bái]`), so the UI renders
  both verbatim — `hanviet/Pinyin.swift` was retired with the move. Tone
  marks follow standard pinyin orthography (mark a, then e, then o, else the
  last i/u/ü: `guo2` → `guó`, not the retired Swift's `gúo`). Only
  `[...]` spans are rewritten inside definitions: bare digits in the
  surrounding Vietnamese are chemical formulas (`C11H15NO2`) or cycle years,
  never pinyin. The Hán-Việt join still runs on the numbered form, which is
  what `hanviet.csv` is keyed by.
* Known data quirk: upstream line 67267 (`澳洲廣播電臺`, double `[[` in the
  pinyin) is unparsable and skipped — 122,596 of 122,597 rows load, same as
  the original conversion.
* `hanviet/Dictionary/*.db` sits inside the synchronized root group, so Xcode
  copies it into the app bundle root like the model assets. Verify after a
  build: `ls "$BUILT_PRODUCTS_DIR/hanviet.app" | grep db`.
* Queries run read-only, one throwaway connection per call, always off the
  main actor (`DictionaryDatabase` is a stateless Sendable value type;
  `RecognitionModel.lookup()` calls it on its serial background queue).
* Input is capped at 8 characters (`RecognitionModel.maxInputCharacters`),
  which bounds both the segmenter window and the results screen's card row.

### 3.8 Stroke animation (hanziwriter-swift, SwiftPM)

The lookup screen's stroke-order popup embeds
[`hanziwriter-swift`](https://github.com/pepebecker/hanziwriter-swift) 0.1.0 —
a WKWebView wrapper around `hanzi-writer.js` and the project's only SwiftPM
dependency:

| Object | Value |
|---|---|
| `XCLocalSwiftPackageReference` (68138307) | `relativePath = Packages/hanziwriter-swift` — a vendored copy of `hanziwriter-swift` 0.1.0 |
| `XCSwiftPackageProductDependency` (68138308) | product `HanziWriter`, in the target's `packageProductDependencies` |
| `PBXBuildFile` (68138309) | product reference in the `PBXFrameworksBuildPhase` (6813823C) |

It is a *local* package, so resolution needs no network and there is no
`Package.resolved`.

**Why it is vendored:** upstream 0.1.0 declares `resources: [.copy("Resources")]`,
which leaves a folder named `Resources/` at the top of
`HanziWriter_HanziWriter.bundle`. `codesign` rejects that flat layout with
`bundle format unrecognized, invalid, or unsuitable`, so **simulator** builds —
which ad-hoc sign the bundle — died at `Command CodeSign failed with a nonzero
exit code`, while device builds (which never sign that bundle) succeeded. The
vendored copy uses `.process("Resources")` instead, giving a flat bundle, and
drops the matching `subdirectory: "Resources"` argument from the two
`url(forResource:)` calls in `Sources/HanziWriter/HanziWriter.swift`.

Runtime behaviour lives in `StrokeAnimationPopup` (the sheet) and
`StrokeAnimationBox` (the canvas) in `hanviet/LookupResultView.swift`:

* Only single-Han-character boxes get a stroke-order glyph — a square in
  the header row, replacing the header text, that draws the character
  statically (no web view). Exactly one glyph per header, for the input
  character: one character can map to 2–5 forms in the other script
  (790 of 10,995 single-character keys in CVDICT), so a second glyph could
  only ever show one arbitrary variant. Words and latin text keep the text
  header (the looked-up text; readings render underneath as full-width rows).
* Where a box shows its spelling in the *other* script is decided by
  `AlternateForms` (`hanviet/LookupSession.swift`, host-tested), relative to
  the session's target: in simplified mode the traditional forms are the
  alternates (学习 → 學習, 学 → 學), in traditional mode the simplified ones
  are (學習 → 学习). The one form the entries agree on is shown once, at the
  header's trailing corner, and no reading row repeats it; forms that differ
  per reading (发 → 發 in its fa1 row, 髮 in its fa4 row) stay on those rows,
  pushed to the box's trailing edge; a spelling the header already shows
  (中 → 中) is shown nowhere.
* Tapping a glyph presents **one shared popup** (`LookupResultView` owns
  the single `animatedCharacter` selection): a bottom sheet with a `.medium`
  detent that mounts one web view — a large square replaying the strokes on
  a loop in bright orange over a gray outline, with an orange ring — and
  dismisses by drag-down or Done, which unmounts the web view. This
  replaces the old per-box focus, so the app mounts one web view per
  animation instead of one per character box; switching word cards dismisses
  the sheet (`revalidateAnimation`). The web view renders with hit testing
  disabled so it never swallows the sheet's controls.
* Before the web view is released the library's script message handlers are
  removed: HanziWriter and its WKWebView retain each other, so without that
  every play would leak a web view.

Stroke geometry is generated from the
[`hanzi-writer-data`](https://github.com/chanind/hanzi-writer-data) npm
package (the very data the CDN serves) and **committed** as its own SQLite
file, like `dictionary.db` — animation works fully offline:

| Object | Value |
|---|---|
| `hanviet/StrokeData/stroke_data.db` | 9,510 characters, ~37 MB, in the synchronized root group (copied to the bundle root) |
| `StrokeDataStore` | read-only point lookups: one throwaway connection + one indexed row per play, the same pattern as `DictionaryDatabase` |

```bash
scripts/fetch_stroke_data.sh            # no-op while the db is present
scripts/fetch_stroke_data.sh --update   # re-download + regenerate
```

* Generator: `scripts/gen_stroke_db.py` — one `strokes(char, data)` row per
  character, `data` being the upstream JSON re-serialized compactly; the
  npm tarball is cached in the gitignored `third_party/hanzi-writer-data/`.
* Resolution order in `StrokeAnimationBox.charDataLoader`: bundled db →
  CDN (only characters the bundle lacks) → idle system-font glyph.
* DEBUG-only `-HCCRStrokeTest` opens the first character's stroke-order
  popup as soon as a lookup resolves, for scripted screenshot runs (pair
  with `-HCCRALookupTest`, which cycles 学习 → 学 → 发 at 8 s each — the
  three results layouts — or `-HCCRTraditionalLookupTest`, which cycles
  學習 → 學 → 發 in Traditional mode), and `-HCCRStrokeOffline` forbids the
  CDN step so those runs prove the bundle alone drives the animation.

### 3.9 Hán-Việt readings + frequent words (columns in `entries`)

Two per-row extras are precomputed by `scripts/gen_sqlite.py`, so the app
resolves both with the same query that fetches the headword:

| Column | Contents | Consumed by |
|---|---|---|
| `hanviet` | the entry's Sino-Vietnamese syllables, one per character, `U+001F`-joined (empty = none) | `DictionaryDatabase.fetch`, shown as `學習 xué xí · học tập` |
| `phrases` | single-character rows only: the ten most frequent multi-character CVDICT words containing that character, `U+001F`-joined, most frequent first | `DictionaryDatabase.phrases(for:)` → `WordCharacter.phrases` |

Hán-Việt data: [`ph0ngp/hanviet-pinyin-wordlist`](https://github.com/ph0ngp/hanviet-pinyin-wordlist)
(**MIT**, © 2024 Phong Phan) — Chinese → Sino-Vietnamese readings keyed by
*traditional* character + numbered pinyin, precisely so the right Hán-Việt
sound can be picked per reading (中 `zhong1` → trung vs `zhong4` → trúng).
Sources cited upstream: Hán Nôm dictionary, Trần Văn Chánh, Nguyễn Quốc Hùng,
Thiều Chửu, CC-CEDICT.

* The CSV's Python-list `hanviet` column (`['trung']`, `['phật', 'phất']`,
  `[]` = no reading) is parsed at build time; pinyin is normalized exactly
  like the retired `HanVietStore.normalize` (lowercase, the trailing
  neutral-tone digit stripped). Rows with pinyin `*` mean "always reads this
  way" (一 → nhất) and are consulted only when the character has no row at all
  for the requested pinyin.
* The join is **all-or-nothing**, character by character: the headword's
  *traditional* characters are zipped with its pinyin syllables and the word
  gets readings only when every one resolves, so a partial join can never
  read as a wrong word (学习 must show "học tập", never just "học").
  Syllable-count mismatches (兛 `shi2 ke4`) and non-Han headwords get none.
  Zipping the traditional spelling is what lets 龟 `gui1` resolve to quy
  through 龜 — a simplified-only key could not.
* Frequent words: the BCC/BLCU multi-domain corpus list (`token,count`, one
  simplified word per line, most frequent first, cached in the gitignored
  `third_party/bcc-word-freq/`) is filtered to multi-character words that
  exist in CVDICT, then the top ten per character are kept with a bounded
  heap per character. Every listed word therefore resolves, so its row can
  always be rendered. The lists ride on the character's own `entries` rows, so
  a traditional input character finds them through its entry's `simplified`
  spelling (and a character with no single-character row simply has no list).
* Both values are joined with `U+001F` (unit separator) inside their TEXT
  column; `DictionaryDatabase.listField` splits them back out.
* UI: each character box shows the first three words and expands to all ten
  on tap (`HanBox.collapsedPhraseCount`). The words arrive resolved on
  `WordCharacter.phrases`, so expanding is pure view state and never blocks;
  tapping the box's animation square still drives the stroke animation, and
  tapping anywhere else in the box toggles the list.

### 3.10 Settings screen (lookup history + default character mode)

The header's gear button (`ContentView.settingsButton`, in the corner the
latency chip used to occupy) presents `SettingsView` as a sheet: a Form in a
NavigationStack, sectioned so more settings can be appended later without
reshuffling the screen. History is **last** — it grows with every lookup and
would push the fixed-size settings down the screen if it sat on top.

* **Character** — the default Simplified/Traditional mode, stored under
  `RecognitionModel.defaultScriptDefaultsKey` and read by
  `RecognitionModel.init` at launch. Changing it applies immediately through
  `applyDefaultScript`, which obeys the same lock as the on-screen picker
  (`canToggleMode`): with text in the box the mode is pinned to the input's
  script and is not moved. Typing/pasting auto-detection keeps its existing
  rules — the default only decides the mode while the box is empty.
* **Diagnostics** — the per-stage latency the header chip used to show
  (`latencyMs` / preprocess / NCNN), moved here so removing the chip loses no
  numbers.
* **History** — the last 50 successful dictionary lookups, newest first
  (`LookupHistoryStore` in `hanviet/LookupHistory.swift`). One entry is one
  tap of the Look up button that produced a results screen: the text, the
  script it was rendered in and the date (`HistoryEntry`). Storage is JSON in
  UserDefaults (`lookupHistory.v1`) — 50 short entries are a few KB, so there
  is nothing to gain from SQLite; corrupt data decodes to an empty history.
  Re-looking up the same text in the same script moves the existing entry to
  the front instead of stacking a duplicate. Tapping a row restores the text
  and script, dismisses the sheet and re-runs the lookup; a Clear row empties
  the store.
* **Character** — the default Simplified/Traditional mode, stored under
  `RecognitionModel.defaultScriptDefaultsKey` and read by
  `RecognitionModel.init` at launch. Changing it applies immediately through
  `applyDefaultScript`, which obeys the same lock as the on-screen picker
  (`canToggleMode`): with text in the box the mode is pinned to the input's
  script and is not moved. Typing/pasting auto-detection keeps its existing
  rules — the default only decides the mode while the box is empty.
* **Diagnostics** — the per-stage latency the header chip used to show
  (`latencyMs` / preprocess / NCNN), moved here so removing the chip loses no
  numbers.

The store is pure Foundation (no UI types) and host-tested by
`scripts/lookup_history_test.sh`, which compiles `Segmenter.swift`,
`ScriptDetector.swift` and `LookupHistory.swift` unchanged.

## 4. Optional CMake equivalent

CMake is only needed if you build the native core as a separate static library
(mirrors `android/app/src/main/jni/CMakeLists.txt`):

```cmake
cmake_minimum_required(VERSION 3.22)
project(hccr_ios LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)

# 1) ncnn: either a vendored source build ...
add_subdirectory(${CMAKE_SOURCE_DIR}/third_party/ncnn ncnn_build)
# ... or the prebuilt xcframework:
#   target_link_libraries(hccr_core PRIVATE "${NCNN_XCFRAMEWORK}")

# 2) shared C preprocessing + C++ runner (exactly the iOS app sources)
add_library(hccr_core STATIC
    ${CMAKE_SOURCE_DIR}/hanviet/Native/preprocess.c
    ${CMAKE_SOURCE_DIR}/hanviet/Native/HandwrittenEngine.cpp)
target_include_directories(hccr_core PUBLIC ${CMAKE_SOURCE_DIR}/hanviet/Native)
target_link_libraries(hccr_core PUBLIC ncnn)
```

In practice the app links ncnn directly from Xcode (sections 3.2–3.4), so no
CMake step is required to build or run hanviet.

## 5. Validation

```bash
scripts/native_smoke.sh           # Layer 3 + both real models end-to-end (host)
scripts/stroke_collector_test.sh  # stroke separation + raster pen rule (host)
scripts/segmenter_test.sh         # segmentation + pinyin + CVDICT queries (host)
scripts/script_detector_test.sh   # simplified/traditional input detector (host)
scripts/lookup_history_test.sh    # lookup history store behind settings (host)
scripts/stroke_data_test.sh       # bundled stroke database contents (host)
```

`scripts/script_detector_test.sh` compiles the production `Segmenter.swift`
and `ScriptDetector.swift` unchanged and pins the classifier the app runs on
every text-box edit: 学习 → simplified, 學習 → traditional, 学發 → mixed,
`abc学习`/`123`/emoji → non-Chinese, 你好/中 → ambiguous (valid in both),
punctuation/whitespace ignored, and the four simplified-charset characters
that read as traditional (乾 俱 著 藉). It also pins the two rules
`RecognitionModel` derives from it — `locksMode` (only `.empty` leaves the
Simplified/Traditional switch unlocked) and `isLookupable` (only `.empty` and
`.invalid` disable Look up).

`scripts/lookup_history_test.sh` compiles the production `Segmenter.swift`,
`ScriptDetector.swift` and `LookupHistory.swift` unchanged and pins the
lookup history behind the settings screen (section 3.10): newest-first order,
the move-to-front dedup of the same (text, script) pair, the 50-entry cap
with the newest surviving, clear, the UserDefaults round trip (texts, ids
and sub-second dates — the store encodes dates as seconds-since-reference
doubles, since ISO-8601 would truncate) and the corrupt-data fallback to an
empty history.

`scripts/segmenter_test.sh` compiles the production `Segmenter.swift`,
`ScriptDetector.swift`, `DictionaryDatabase.swift` and `LookupSession.swift`
unchanged; with `hanviet/Dictionary/dictionary.db` present it also exercises
real CVDICT lookups (exact match on both Han columns, prefix scans, and the
full `LookupSession.build` pipeline), the preconverted display-form pinyin,
the precomputed Hán-Việt readings
(tone-differentiated readings, the all-or-nothing word join, the
syllable-count refusal), the frequent-word lists (`phrases(for:)` order
and limit, every listed word resolving, the same list riding on
`WordCharacter.phrases`) and the other-script layout rule
(`AlternateForms`: in simplified mode 发's 發/髮 → per reading row and 学习's
學習 → the header's corner; in traditional mode 學習 → 学习 at the corner,
with a form the header already shows shown nowhere — against synthetic
entries and against real ones). Segmentation is the hybrid design:
NLTokenizer (zh-Hans/zh-Hant per the target script) proposes boundaries,
forward maximum matching against the CVDICT key set repairs them, so every
card maps to a real entry.

Stroke separation regression test (two strokes used to merge into one): the
unit test compiles the production `hanviet/StrokeCollector.swift` unchanged and
asserts that a second stroke starting right after `endStroke()` never extends
the first one — it also pins `RasterCanvas` (the whole-pixel bitmap from 3.6):
the rounding, the per-axis rounding, an already-whole canvas, and the 768 px
long-edge cap. In-simulator end-to-end checks:

```bash
xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoStrokeTest
# console: [HCCR-AUTO] strokes=2 ... -> PASS (separated)
#          [HCCR] result top=十 count=5 latency=...

xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoSelectTest
# console: [HCCR-SELECT] canvas 370.0x370.0 -> 370.0x370.0 -> PASS (constant)

xcrun simctl launch booted com.tontran76.hanviet -HCCRSmallInkTest
# console: [HCCR-SMALLINK] simplified top=中 ... -> PASS
#          [HCCR-SMALLINK] traditional top=中 -> PASS
```

Measured on the host (Apple silicon, macOS slice): **0.45 ms average** per
recognition (preprocess 0.02 ms + NCNN forward 0.43 ms) over 50 runs — well
under the 5 ms target; A-series device cores are typically faster.

Reference build (simulator):

```bash
xcodebuild -project hanviet.xcodeproj -scheme hanviet \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Known cosmetic warning: `preprocess.h:29 [-Wdocumentation]` — inherited from
the upstream header, which is kept **byte-identical** to
`Handwritten/src/cpp/preprocess.h` for preprocessing parity (verified with
`diff`); the comment was intentionally not "fixed".

## 6. Troubleshooting

**`'UIKit/UIKit.h' file not found` / `Unable to resolve module dependency: 'UIKit'`**
The target was being compiled for **macOS**. The Xcode app template defaults to
`SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx xros xrsimulator"`, so
Xcode's run destination silently becomes "My Mac", where UIKit does not exist
(this is a UIKit-based iOS app). Fix (already applied to this project):

```
SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";   # target Debug + Release
TARGETED_DEVICE_FAMILY = "1,2";                     # iPhone + iPad (7 = visionOS)
```

Then in Xcode pick an iOS Simulator destination (e.g. **iPhone 18 Pro**) in the
scheme toolbar before ⌘R / ⌘B. Building for `platform=macOS` now fails fast
with "My Mac's macOS platform doesn't match hanviet.app's supported platforms"
instead of a misleading header error.


