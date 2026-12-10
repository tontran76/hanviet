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
│   │                                #   (derives each lookup's script — see 3.5.1)
│   ├── DictionaryDatabase.swift    # read-only SQLite over dictionary.db
│   ├── StrokeDataStore.swift       # read-only SQLite over stroke_data.db
│   ├── CharacterDataStore.swift    # read-only SQLite over character_data.db
│   ├── LookupSession.swift         # cards + matches + readings + frequent words
│   │                                #   + structure (each card carries its own script)
│   ├── LookupResultView.swift      # Layer 1: dictionary results screen
│   ├── InputSearch.swift           # typed pinyin / Hán-Việt -> candidates
│   ├── InputCandidatesSheet.swift  # Layer 1: the candidate picker sheet
│   ├── LookupHistory.swift         # last 50 lookups (UserDefaults, host-tested)
│   ├── HistorySheet.swift          # Layer 1: history sheet (clock in the box)
│   ├── SettingsView.swift          # Layer 1: settings (diagnostics, about, licenses)
│   ├── LicensesView.swift          # Layer 1: third-party components + texts
│   ├── Licenses/                   # license texts, copied into the bundle (3.10.1)
│   │   ├── ATTRIBUTION.txt         # master list: component -> source -> license
│   │   └── …                       # one file per row of the Licenses screen
│   ├── Dictionary/
│   │   └── dictionary.db           # CVDICT + Hán-Việt + word freq + search
│   │                                #   keys (25 MB, committed, see 3.7, 3.9,
│   │                                #   and 3.12)
│   ├── StrokeData/
│   │   └── stroke_data.db          # stroke order (37 MB, committed, see 3.8)
│   ├── CharacterData/
│   │   └── character_data.db       # radical + strokes + parts (1.1 MB,
│   │                                #   committed, see 3.11)
│   ├── Native/
│   │   ├── preprocess.c/.h         # VERBATIM copy of src/cpp/ (zero drift)
│   │   ├── HandwrittenEngine.hpp/.cpp   # Layer 3: NCNN runner
│   │   └── HandwrittenEngineWrapper.h/.mm  # Layer 2: ObjC++ facade
│   ├── Model/                      # unified model, both scripts (see 3.5)
│   │   ├── model.ncnn.param  (7.5 KB,  in0 -> out0, 9574 logits)
│   │   ├── model.ncnn.bin    (14 MB, INT8)
│   │   └── charset.json      (9,574 characters: simplified + traditional)
├── third_party/                    # NOT in the synced group (vendored, gitignored)
│   ├── ncnn.xcframework            # ncnn-20260526-apple.zip (CPU-only)
│   └── openmp.xcframework          # required: ncnn references omp_* symbols
├── scripts/fetch_ncnn.sh           # downloads/unzips both xcframeworks
├── scripts/fetch_dictionary.sh     # refreshes dictionary.db (see 3.7)
├── scripts/gen_sqlite.py           # CVDICT + hanviet.csv + word freq -> db
├── scripts/fetch_stroke_data.sh    # refreshes stroke_data.db (see 3.8)
├── scripts/gen_stroke_db.py        # hanzi-writer-data -> stroke_data.db
├── scripts/fetch_character_data.sh # refreshes character_data.db (see 3.11)
├── scripts/gen_character_db.py     # IDS.TXT + Unihan.zip -> character_data.db
├── scripts/fetch_model.sh            # refreshes the unified model (3.5)
├── scripts/native_smoke.sh         # host-side end-to-end test (the model)
├── scripts/segmenter_test.sh       # host-side segmentation + pinyin test
├── scripts/script_detector_test.sh # host-side simplified/traditional detector
├── scripts/lookup_history_test.sh  # host-side lookup history store test
├── scripts/stroke_data_test.sh     # bundled stroke database test (host)
├── scripts/character_data_test.sh  # bundled character database + store (host)
├── scripts/input_search_test.sh    # typed pinyin / Hán-Việt search (host)
├── scripts/licenses_test.sh        # bundled license texts + their screen (host)
├── scripts/test_all.sh             # every suite in one command (--sim for the app)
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

The app ships **one handwriting model that reads both scripts** — simplified
and traditional glyphs come out of the same net (see 3.5.1 for how a lookup's
script is derived instead of selected). It lives inside the synchronized root
group, so Xcode's Resources build phase copies it into the app bundle root —
no manual phase entry:

| Directory | Param / bin / charset (bundle names) | Classes |
|---|---|---|
| `hanviet/Model/` | `model.ncnn.param` / `model.ncnn.bin` / `charset.json` | 9,574 |

Verify after a build:

```bash
ls "$BUILT_PRODUCTS_DIR/hanviet.app" | grep -E 'param|bin|json'
# charset.json  model.ncnn.bin  model.ncnn.param
```

Layer 3 runner contract: MobileNetV2, 1-channel 64×64 input on blob `in0`,
logits on blob `out0`, INT8 weights, and the *same* `preprocess.c` — the model
was trained with `hanviet-hccr/normalize.py`, a byte-identical port of that C
source. The charset holds 9,574 characters spanning both scripts, so
`HandwrittenEngine` and `RecognitionModel` hold exactly one
`HandwrittenEngineWrapper` (`model.ncnn` + `charset`) and nothing has to be
selected at recognition time. The pair is **committed** to the repo (like
`dictionary.db`): a fresh clone builds with no Python and no network. To
refresh it from its training repo (`hanviet-hccr`):

```bash
scripts/fetch_model.sh            # no-op while the files exist
scripts/fetch_model.sh --update   # re-copy the INT8 export
scripts/fetch_model.sh --update --src ~/git/hanviet-hccr
```

The INT8 export (`model-int8.param` + `model-int8.bin`) is used; the
non-quantized `model-opt.*` pair is the fallback if the bundled ncnn ever
rejects the INT8 net. `scripts/native_smoke.sh` runs the shipped model on
synthetic strokes and asserts the class count (9,574). One caution from
bringing the unified model in: a *broken* INT8 net still loads and answers, it
just answers the same thing for every drawing — always run the smoke test
after refreshing the model (the training repo's README documents the two
`ncnnoptimize`/calibration pitfalls that bite here).

#### 3.5.1 Script derivation (no switch — one model reads both)

There is no Simplified/Traditional picker anymore. The model recognizes either
glyph shape, so the script is derived from the *text*, at two levels:

* **Session level** — `RecognitionModel.lookup()` computes
  `ScriptDetector.derivedScript(for:fallback:)` over the whole input and stores
  it on the session (and in history). Decisive text decides (学习 → simplified,
  學習 → traditional); neutral (你好), mixed (學發) and empty input keep a
  sticky fallback — the last decisive script, `.simplified` at launch
  (`lastDecisiveScript`; `restoreScript` re-applies a history row's script).
  That target feeds the `NLTokenizer` language for segmentation and is the
  fallback for boxes that name no script.
* **Box level** — `LookupSession.build` derives the same way per word card and
  per character (`LookupWord.script` / `WordCharacter.script`), so each box on
  the results screen renders in its own script: its headword and which spelling
  `AlternateForms` treats as the alternate (学习 → 學習, 學習 → 学习). Its
  frequent words follow the *character's* decisive script, or Simplified when
  it names none — see 3.9. A **简/繁 pill** (`ScriptPill`) next to each
  header — and on each word card — names that script whenever the item's own
  text is decisive for one; script-neutral items show no pill rather than
  claiming a script they don't assert.

| Text box (`ScriptDetector`) | Derived target | Look up |
|---|---|---|
| `.empty` (empty / whitespace / punctuation only) | sticky fallback | disabled |
| `.simplified` | `.simplified` | enabled |
| `.traditional` | `.traditional` | enabled |
| `.ambiguous` (你好, 中, 今天) | sticky fallback | enabled |
| `.mixed` (学發) | sticky fallback (per box: each card's own script) | enabled |
| `.invalid(.nonChinese)` | sticky fallback | disabled + hint |

`RecognitionModel.textFieldDidChange(_:)` runs on every edit the user makes
**to the text box** — typing, pasting, the keyboard's clear — and which the
`TextField` binding routes there explicitly. It caps the input and
reclassifies it; `inputScript` drives `canLookup` (not `.empty`, not
`.invalid`), and `InputScript.problem` supplies the hint shown under the text
box ("Only Chinese characters can be looked up") in a fixed-height slot so the
canvas never resizes. Mixed input is deliberately *not* an error: one model
reads both scripts, so drawing 学 and then 發 is a normal flow, and the results
screen stays legible because every card and box labels itself.

Handwriting does not go through `textFieldDidChange`; a tapped candidate
refreshes the classification itself (`RecognitionModel.select` →
`refreshInputScript`), so the Look up button and the derived target always
match the box. Nothing needs locking anymore: with one model there is no
session for a stray candidate to be inconsistent with, and four characters in
the charset (乾 俱 著 藉) that `CFStringTransform` reads as traditional-only
simply produce a traditional-target box — which is correct, since that is the
glyph the user drew.

`hanviet/ScriptDetector.swift` is the classifier (host-tested; `form(of:in:)`
is also used by `LookupSession` as a display fallback): per character,
Foundation's `CFStringTransform` ("Traditional-Simplified" /
"Simplified-Traditional") tells simplified-only (发), traditional-only (發)
and common (中) apart; whitespace and punctuation are ignored; any other
non-Han token — latin, digits, emoji — reads as `.invalid(.nonChinese)`;
all-common text (你好) as `.ambiguous`; a mixture of the two scripts (学發) as
`.mixed` (valid); and nothing but whitespace/punctuation as `.empty`.

DEBUG builds log every lookup (`[HCCR-LOOKUP] text=… cards=…`, which is where
the derived target lands), and the `-HCCRAutoStrokeTest`,
`-HCCRAutoSelectTest`, `-HCCRSmallInkTest` and `-HCCRDetectionTest` launch
arguments exercise the recognition pipeline, candidate selection, the small-ink
pen rule (3.6) and the text-box rules headlessly (scrape the console for
`[HCCR]`, `[HCCR-SELECT]`, `[HCCR-SMALLINK]`, `[HCCR-DETECT]` — the last dumps
every case's classification, derived target and Look up gate).
`-HCCRDetectHintTest` parks a non-Chinese input in the box so the hint line
and the disabled Look up button can be screenshotted together.


**Startup.** `RecognitionModel` builds the engine on its inference queue
(`loadEngine()`), never in `init`: constructing it on the main actor blocked the
first frame for a few seconds on a cold launch (14 MB of INT8 weights plus the
charset), so the app sat on a blank window with no sign of life. `isStartingUp`
stays true until the engine lands, and `ContentView` covers everything with
`StartupView` — a spinner over an opaque background saying "Loading handwriting
model…" — which also swallows touches, so no stroke can be started against a
model that is not there yet. Ink present when the model arrives (only reachable
by bypassing the overlay) is recognized instead of dropped. The engine is
created on, and later used from, the same serial queue, so it is never touched
by two threads. `[HCCR] startup complete (engine=…)` marks the moment, and the
DEBUG launch hooks wait for it (`runDebugHook` → `waitUntilReady`) rather than
assuming a synchronous load. `-HCCRStartupDelay` holds the load for six seconds
so the startup screen itself can be screenshotted.

### 3.6 Rasterization: pen width vs. drawn size

`CanvasRenderer` (in `hanviet/DrawingCanvas.swift`) turns the strokes into the
grayscale image the engine takes: white paper, black round-cap strokes, drawn at
the same pen width the user draws with (`RecognitionModel.strokeWidth`, **10 pt**
— it was 12 pt until 2026-11-19 and 14 pt until 2026-10-24).

That raster **never follows the appearance** — but what the user draws on does.
`CanvasPalette` (same file) picks the on-screen paper, ink, guide lines and card
shadow per scheme: white paper with black ink in light mode, a raised `#1F1F1F`
(white 12 %) card with near-white ink (white 94 %) in dark mode, so a stroke
stays as legible there as black on white out of it (black ink on a dark canvas
would show nothing). The light-mode gray guides disappear into the dark paper, so
dark mode draws them in translucent white, and the card's drop shadow is dropped
altogether — a black shadow has nothing to darken on the black page — leaving the
`Color(.separator)` border to separate the canvas from the page. Only the
*display* changes: the engine still gets white paper + black ink, so recognition
is bit-for-bit the same in both appearances.

That pen width matters more than it looks. The engine's input is the ink's
*bounding box* scaled to a 56 px square (`preprocess.c`), so what the model sees
is the pen width **relative to the character**, not in points — and that ratio
decides recognition. Measured over 100 neutral characters with the shipped
models:

| pen / ink | 3.5 % | 4.5 % | 5.0 % | 5.5 % | 6.5 % | 8.0 % | 12 % | 16 % |
|---|---|---|---|---|---|---|---|---|
| simplified (3755)¹ | 99 | 98 | 97 | 98 | 97 | 95 | 10/24 | 1/24 |
| traditional (4803)¹ | 98 | 99 | 99 | 100 | 100 | 94 | 11/24 | 3/24 |

¹ measured with the previous per-script models. The unified 9,574-class model
(3.5) shares the cliff but is currently *worse* right at it: the same
small-中 drawing reads as 宙 ~69 % (see the `-HCCRSmallInkTest` note in
`RecognitionModel`) — a model-quality follow-up for the `hanviet-hccr`
training repo, not an app-pipeline issue.

(the last two columns are the 24-character sweep, included because they show
the cliff: past ~9 % the strokes merge and the model reads the blobs —
中 → 申, 口 → 田, 日 → 目.)

At 10 pt (12 pt before 2026-11-19, 14 pt before 2026-10-24) that cliff only comes
into reach for small writing: a character as tall as a third of the 370 pt canvas
is 8.1 % pen (9.8 % at 12 pt; 12.6 % at 14 pt, where a hand-drawn 中 scored
中 55 % / 申 33 %), and at a quarter of the canvas it is 10.8 % (the models read
呻/申). Half a canvas or more is ≤ 5.4 % and solid. So the raster is drawn at the
user's pen width as-is — no adjustment. A `RasterPen` cap at 5 % of the ink was
implemented and then removed again: the reported 中 → 申 failure turned out to be
the unpainted raster edge below, not the pen, and the app tests solidly at the
sizes people actually write at.

Measured with the built-in `-HCCRAutoStrokeTest` (it draws a fixed 十 and reports
the candidate row): 14 pt → 十 92 %, 12 pt → 十 83 %. Same answer, less certainty
each time, which is expected — the test glyph is thinner than the pen the
training corpus centres on. The 10 pt pen has not been re-measured yet (that
check needs a simulator, see `scripts/test_all.sh --sim sim_stroke`); if it costs
real accuracy on the phone, that is the number to look at first, and
`RecognitionModel.strokeWidth` is the one-line revert.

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

### 3.8 Stroke animation (HanziWriterKit, SwiftPM)

The lookup screen's stroke-order popup embeds **HanziWriterKit** — our own
WKWebView bridge around `hanzi-writer.js`, the same package the han-viet-learner
app uses, from
<https://github.com/tontran76/hanziwriter-kit> — added as the project's only
SwiftPM dependency:

| Object | Value |
|---|---|
| `XCRemoteSwiftPackageReference` (68138307) | `repositoryURL = https://github.com/tontran76/hanziwriter-kit`, `kind = upToNextMajorVersion`, `minimumVersion = 0.1.0` |
| `XCSwiftPackageProductDependency` (68138308) | product `HanziWriterKit`, in the target's `packageProductDependencies` |
| `PBXBuildFile` (68138309) | product reference in the `PBXFrameworksBuildPhase` (6813823C) |

The resolved revision is pinned in
`hanviet.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
(committed), so a checkout builds the same bridge the other app does. Resolution
needs network the first time; after that Xcode uses its package cache.

**Why the kit and not `hanziwriter-swift`:** this app used to vendor
`pepebecker/hanziwriter-swift` 0.1.0 — an older wrapper with no license
declared upstream, no loop control, and a `Resources` bundle layout
(`.copy("Resources")`) that `codesign` rejects for simulator builds. The kit is
the implementation the learner app had already grown: it takes stroke data
through a provider protocol (so this app feeds it from `stroke_data.db` and the
learner from `Resources/HanziData`), it can loop and cancel an animation, it
restores the host's resting colours after an animation instead of a hardcoded
transparent, and it ships the page with `.copy("Resources/HanziWriter")` inside
a package-owned bundle, so there is nothing to patch. `hanzi-writer.min.js`
itself is unchanged (3.7.3, MIT).

Runtime behaviour lives in `StrokeAnimationPopup` (the sheet),
`StrokeAnimationBox` (the canvas) and `StrokeCharDataProvider` (the SQLite →
CDN chain) in `hanviet/LookupResultView.swift`:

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
  header's trailing corner; forms that differ per reading (发 → 發 in its fa1
  row, 髮 in its fa4 row) stay on those rows, pushed to the box's trailing
  edge, and so does an entry spelled differently from the form at the corner
  (恒: the corner carries 恆, and the "variant of 恆|恒" entry — spelled 恒 in
  both scripts — carries 恒 on its own row), which is how a simplified box
  can show every definition's traditional spelling. A spelling the header
  already shows with nothing at the corner (中 → 中) is shown nowhere.
* Tapping a glyph presents **one shared popup** (`LookupResultView` owns
  the single `animatedCharacter` selection): a bottom sheet with a `.medium`
  detent that mounts one web view — a large square replaying the strokes on
  a loop in bright orange over a gray outline, with an orange ring — and
  dismisses by drag-down or Done, which unmounts the web view. The pace is
  tuned in `StrokeAnimationBox.mount()` through the kit's options:
  `strokeAnimationSpeed = 0.7` (hanzi-writer's multiplier — 1 is its default, so
  each stroke takes ~1.4× as long), `delayBetweenStrokes = 400` and
  `delayBetweenLoops = 2200`; the kit logs the exact JSON it sends to the page
  as `[HCCR-KIT] window.hw.configure(…)` in DEBUG builds, which is the fastest
  way to check the pacing took effect. Colours follow the kit's rule described
  in its README: `strokeColor`/`radicalColor` are the *resting* colours an
  animation returns to, and the animation's own colour is passed per call — an
  animation colour must never be pushed through the resting setter, or every
  later stroke keeps it (the bug that made a traced stroke in the learner stay
  orange). This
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
| `phrases` | single-character rows only: the fifty most frequent multi-character CVDICT words containing that character (or as many as exist), `U+001F`-joined, most frequent first | `DictionaryDatabase.phrases(for:)` → `WordCharacter.phrases` |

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
  exist in CVDICT, then the top **50** per character (`PHRASES_PER_CHAR`) are
  kept with a bounded heap per character. Every listed word therefore
  resolves, so its row can always be rendered. The lists ride on the
  character's own `entries` rows, so a traditional input character finds them
  through its entry's `simplified` spelling (and a character with no
  single-character row simply has no list).
* **Build time, not runtime** — deliberate. The corpus is *not* in the app
  bundle (5.5 MB and, like `freq`, under a licence with no declared terms), so
  a runtime list would mean shipping it and scanning 122 K rows on every
  lookup, per character — measured ~7 ms per character on the dev Mac (no
  index can back a substring match), vs ~0.01 ms for the prebuilt column, and
  it ranks ties differently. Baking 50 words per character instead costs
  ~355 KB of phrase TEXT (519,750 characters vs 165,178 at 10) and **~1 MB of
  database** (25.1 → 26.1 MB on disk), while a lookup stays one indexed query
  per character (`DictionaryDatabase.phrases(for:)`). Resolving the five-times
  longer lists adds ~11 ms to a four-character lookup (36.6 → 47.7 ms at `-O`
  on the dev Mac) — and that work is on the lookup queue, never the main actor.
  50 is the cap because the list is tap-to-expand: more rows stop being useful
  long before they stop being free, and a character whose candidates run out
  simply carries fewer (`习` has 47).
* Both values are joined with `U+001F` (unit separator) inside their TEXT
  column; `DictionaryDatabase.listField` splits them back out.
* UI: each character box shows the first three words and expands to the whole
  list (up to 50) on tap (`HanBox.collapsedPhraseCount`). The words arrive
  resolved on `WordCharacter.phrases`, so expanding is pure view state and
  never blocks; tapping the box's animation square still drives the stroke
  animation, and tapping anywhere else in the box toggles the list.
* The list's main spelling follows the *character's* own script
  (`PhraseWord.script`): 說 → 說話 as the headword with 说话 at the corner. A
  character written the same in both scripts (狗, 中) names no script, so its
  list reads in Simplified with the Traditional spelling as the alternate —
  狗's 猎狗 leads and 獵狗 rides the corner — rather than inheriting the
  session's fallback, which would show the traditional list unannounced (the
  box carries no 简/繁 pill to explain it).

### 3.10 Settings screen (about, licenses, diagnostics) and the history sheet

The header's gear button (`ContentView.settingsButton`, in the corner the
latency chip used to occupy) presents `SettingsView` as a sheet: a Form in a
NavigationStack, sectioned so more sections can be appended later without
reshuffling the screen. All three sections are fixed size — nothing grows with
use — which is why the history is no longer one of them.

There is no "default character mode" row anymore: one model reads both scripts
and each lookup's script is derived from its text (3.5.1), so there is nothing
left to configure.

* **Diagnostics** — the per-stage latency the header chip used to show
  (`latencyMs` / preprocess / NCNN), moved here so removing the chip loses no
  numbers.
* **About** — version (`CFBundleShortVersionString` + build), then what is
  bundled: dictionary 122,596 entries, characters 14,665, stroke order 9,510,
  model 9,574 classes (INT8). The counts are the row counts of the three
  databases and of `charset.json`, i.e. the same figures the host tests pin, and
  the footnote repeats the one caveat worth repeating: the Vietnamese glosses
  are machine-translated from CC-CEDICT.
* **Licenses** — a link to `LicensesView` (3.10.1).

**History moved out of Settings** into its own sheet (`hanviet/HistorySheet.swift`),
because it is an input aid rather than a setting: it is opened by the clock
inside the *text box* (`ContentView.historyButton`), and that icon is **hidden
while the keyboard is up** — with the field focused the box is a typing surface,
the icon would sit next to the caret competing with it, and the keyboard covers
the list anyway. Both states keep the same row height, so showing or hiding the
icon never resizes the box (and therefore never resizes the canvas).

The store keeps the last 50 successful dictionary lookups, newest first
(`LookupHistoryStore` in `hanviet/LookupHistory.swift`). One entry is one tap of
the Look up button that produced a results screen: the text, its pinyin and
Hán-Việt readings, the script it was rendered in and the date (`HistoryEntry`).
The readings come from the session the lookup already built —
`LookupSession.readings` (`LookupReadings`), one card's first entry that has a
reading, joined into one phrase ("xué xí · học tập"; a headword CVDICT has no
Hán-Việt reading for shows the pinyin alone, e.g. 学生 → "xué sheng") — so
recording costs no second dictionary pass. The history row shows them under the
text; a lookup stored by a build that predates them decodes with no readings
(the two keys are optional in `HistoryEntry.init(from:)`, so the older history
is not thrown away) and simply shows one line. Storage is JSON in UserDefaults
(`lookupHistory.v1`) — 50 short entries are a few KB, so there is nothing to
gain from SQLite; corrupt data decodes to an empty history. Re-looking up the
same text in the same script moves the existing entry to the front instead of
stacking a duplicate, refreshing its readings. Tapping a row restores the text,
re-applies the recorded script as the sticky fallback
(`RecognitionModel.restoreScript`, so script-neutral text re-looks-up the same
way), dismisses the sheet and re-runs the lookup; Clear History asks for
confirmation first.

The store is pure Foundation (no UI types) and host-tested by
`scripts/lookup_history_test.sh`, which compiles `Segmenter.swift`,
`ScriptDetector.swift` and `LookupHistory.swift` unchanged.

#### 3.10.1 Third-party licenses (`hanviet/Licenses/`)

`LicensesView` lists the bundled components — data first, then code — and opens
each one's license text, which ships in `hanviet/Licenses/` and is copied into
the app bundle by the target's synchronized folder (no network, no web view).
`ATTRIBUTION.txt` is the master list, reachable from the screen as *Full
attribution list*, and says what each component is used for.

| component | license | what it is |
|---|---|---|
| CVDICT (`ph0ngp/CVDICT`) | CC BY-SA 4.0 | headwords, definitions, Hán-Việt readings; 122,596 entries |
| hanviet-pinyin-wordlist | MIT | the Hán-Việt reading column |
| BCC word frequency (BLCU) | none declared — attribution shipped | the `freq` ranking column and the frequent-word lists |
| hanzi-writer-data 2.0.0 | Arphic Public License | stroke outlines/order, 9,510 characters |
| Unihan 18.0.0 (Unicode) | Unicode License v3 | `kRSUnicode` radicals, stroke counts, `kMandarin` |
| BabelStone IDS.TXT 16.0 | free use, no attribution required | character parts |
| Hanzi Writer (JS) | MIT | the stroke-order animation |
| HanziWriterKit (`tontran76/hanziwriter-kit`) | MIT | the WKWebView bridge |
| ncnn (Tencent) | BSD 3-Clause (+ zlib/BSD-2 components) | the NN runtime |
| libomp (LLVM) | Apache 2.0 with LLVM exceptions | OpenMP runtime ncnn links against |
| Handwritten (`Ismantic/Handwritten`) | Apache 2.0 | the C/C++ preprocessing + ncnn runner this app ports |

The model files themselves were trained in the `hanviet-hccr` repo with that
pipeline, so they are not a third-party asset. SQLite, NLTokenizer, WKWebView
and SwiftUI come from iOS and are not third party.

`scripts/licenses_test.sh` pins the screen against the folder: every
`Entry(id:)` has a bundled file, every bundled file is reachable from the
screen, none is a stub, and — when a built app is available — each one resolves
through `Bundle(path:)` byte for byte with the same two-step lookup the view
does (`Licenses` subdirectory first, then the flattened bundle root).

### 3.11 Character structure: radical, strokes and parts (character_data.db)

Each character box on the results screen carries one compact line of structure
above its readings — the radical **as that character writes it** (讠 for 说, 女
for 好, 马 for 骑) with pinyin and Hán-Việt and the character's stroke count:

```
Radical  子  zǐ · tử · 8 strokes
```

The parts are only in the stroke-order sheet: with the readings, the
definition and the frequent-word list already in the box, a row of part chips
made it busy. The sheet repeats the radical larger, adds the parts with their
own readings under it, and — when the entries agree on one other-script
spelling — lets that glyph be tapped to animate *that* spelling instead
(学 ⇄ 學). The structure section follows the glyph being drawn (the
alternate's row is read on demand, since the lookup session only carries the
character that was looked up). The sheet opens at the large detent when there
is structure to show, and still drags down to medium.

The sheet **presents immediately**: the web view is not mounted until 300 ms
after the sheet is on screen, and `AnimationPlaceholder` — a spinner in the same
orange square — stays *over* the square until hanzi-writer reports that it has
the character's stroke data (`HanziEngineEvent.characterLoaded` →
`animationReady`), then fades out. Before this, creating the first `WKWebView` in
a process (WebKit's content process plus parsing `hanzi-writer.js`) blocked the
presentation by a second or more on an iPhone 13 Pro Max, and the freshly
created web view sat blank for a few seconds more, which read as an empty orange
box. The same gate covers switching to the other-script glyph, which needs a
fresh writer. (A static glyph stood in for the spinner at first; handing over
from a finished-looking character to the stroke animation read as a jump.)

The animation's guide strokes need **appearance-aware colors**: `systemGray5`
resolves to `#2C2C2E` in dark mode, i.e. it disappears into the square's
`tertiarySystemBackground` fill, so the strokes are drawn from an explicit hex
per scheme (`#E5E5EA` light, `#4A4A4E` dark). JavaScript draws them from a plain
string, so they cannot be dynamic colors.

**No positional information is stored or shown.** The part list says *which*
pieces a character has, never where they sit: 好 is 女 + 子, not "女 on the
left". The IDS operator glyphs (⿰ ⿱ ⿴ …) exist only inside the generator and
are thrown away before the database is written.

`character_data.db` is **committed** to this repo (like `dictionary.db` and
`stroke_data.db`): a fresh clone builds with no Python and no network, and the
box never blocks on a database at display time. Regenerate it when a source
changes:

```bash
scripts/fetch_character_data.sh            # no-op while the db is present
scripts/fetch_character_data.sh --update   # re-download + rebuild
```

* Generator: `scripts/gen_character_db.py <IDS.TXT> <Unihan.zip>
  <dictionary.db> <charset.json> <out.db>`. Regeneration writes
  `character_data.db.tmp` and renames it into place.
* Sources, both cached in the gitignored `third_party/`:
  * **IDS.TXT** — BabelStone, *Ideographic Description Sequences (IDS) for CJK
    Unified Ideographs*, <https://babelstone.co.uk/CJK/IDS.TXT> (Unicode 16.0,
    97,680 ideographs). Its own header grants **personal and commercial use
    with no attribution required**, and waives copyright on the presentation
    format — this is what makes it usable here at all (CHISE/cjkvi IDS data is
    GPL and Make Me a Hanzi's dictionary is LGPL).
  * **Unihan.zip** — Unicode Han Database, pinned to **18.0.0**
    (`.../Public/18.0.0/ucd/Unihan.zip`); read straight out of the archive for
    `kRSUnicode` (radical + additional strokes), `kTotalStrokes` and
    `kMandarin`. Under the **Unicode License v3**: commercial use allowed, the
    copyright notice must ship with the documentation.
  * `dictionary.db` supplies every **Hán-Việt** reading, matched to the pinyin
    of the CVDICT row (相 xiāng → tương; 女 → nữ). `charset.json` widens the
    scope to the recognition model's characters.
* Scope: CVDICT's single-character headwords ∪ the model charset (14,701
  characters, 14,665 with data, 1.1 MB). Components whose codepoints the
  system font cannot draw (Extension B and later — 𥫗, 𤣩, 𧾷 …) are
  normalized to the familiar character where the mapping is unambiguous
  (`COMPONENT_FORMS`: 𥫗→竹, 𤣩→玉, 𧾷→足, 𠆢→人, 𧘇→衣, 𰃮→龸) and otherwise
  dropped, in which case the row is marked `incomplete` and the UI appends
  `…` — a partial list never reads as a complete one (學 shows `子 …`, never
  "學 = 子"). 915 of 14,665 rows are incomplete, 70 are atomic (一, 女).
* Parts are **unit-aware**: an operand that is already a standalone character
  stays whole (想 = 相 + 心), and only compound operands are expanded
  (赢's ⿲月贝凡 becomes 月 + 贝 + 凡), so a part is never a raw IDS fragment.
  Implementation: `parse_radical_stroke`, `operands`, `expand` and
  `parts_of` in `scripts/gen_character_db.py`.
* Readings: pinyin from `kMandarin` (lowercase; CVDICT's first row can be a
  proper noun — 相 is `Xiāng` there), Hán-Việt from the CVDICT row whose
  pinyin matches, falling back to the character's first row. Hán-Việt cells
  with alternatives (`tử, tý`) keep the first, since a chip has no room.
* The radical never crosses scripts (`resolve_radical`), in three steps:
  1. a character written in its radical's abbreviated/simplified form names
     *itself* — Unihan flags those with an apostrophe in `kRSUnicode`
     (马 `187'.0`, 贝 `154'.0`, 门 `169'.0`, 讠 `149'.0`, 丬 `90.0/90'.0`) —
     and so does a canonical radical character (女 `38.0`, 刀 `18.0`);
  2. otherwise the radical is taken from the character's own parts, where it
     carries its positional form (讠 for 说, 马 for 骑, 女 for 好);
  3. only a radical buried inside a compound part falls back to the Kangxi
     table — which is why 刁 (`18.0`, no apostrophe: it merely has 刀's stroke
     count) shows 刀 rather than passing itself off as the radical. Radical 47
     is listed as 川, its common form, instead of the archaic 巛.
* Schema — one row per character, only what the UI shows:

  ```sql
  CREATE TABLE characters (
      char            TEXT PRIMARY KEY,
      radical         INTEGER NOT NULL,  -- Kangxi number 1-214 (0 = unknown)
      radical_char    TEXT NOT NULL,     -- as written: 讠 for 说
      radical_pinyin  TEXT NOT NULL,
      radical_hanviet TEXT NOT NULL,
      extra_strokes   INTEGER NOT NULL,
      total_strokes   INTEGER NOT NULL,
      components      TEXT NOT NULL,     -- 女␞nǚ␞nữ␟子␞zǐ␞tử
      atomic          INTEGER NOT NULL,
      incomplete      INTEGER NOT NULL
  );
  ```

  `components` items are joined by `U+001F` and pack glyph `U+001E` pinyin
  `U+001E` Hán-Việt; `CharacterDataStore.parts(from:)` splits them keeping
  the empty readings.
* `hanviet/CharacterData/*.db` sits inside the synchronized root group, so
  Xcode bundles it like the other databases (verify:
  `ls "$BUILT_PRODUCTS_DIR/hanviet.app" | grep character_data`).
* Queries are read-only, one throwaway connection per call, always off the
  main actor: `LookupSession.build` resolves each character's `structure`
  alongside its entries and word list (`CharacterDataStore` is a stateless
  Sendable value type). A missing database degrades to no structure line.
* Verified by `scripts/character_data_test.sh`: the database's shape and
  contents (no `？`, no IDS operator and no multi-glyph part can leak into a
  cell, the atomic/incomplete counts, and 好 = 女 nǚ nữ + 子 zǐ tử) plus
  `tests/character_data_test.swift`, which compiles `CharacterDataStore.swift`
  unchanged and pins 好 / 想 / 说 / 学 / 學 / 一 and the incomplete marker.
  `scripts/segmenter_test.sh` additionally asserts the session-level wiring
  (好's character box carries radical 女 nữ and parts 女子).

### 3.12 Typed pinyin / Hán-Việt (the candidate sheet)

The text box takes romanised input as well as Han characters: typing `xuexi`,
`xué xí`, `xue2xi2` or `hoc tap` and tapping **Look up** opens a sheet of
candidate headwords instead of the dictionary screen. Picking one writes its
spelling into the box and runs the ordinary lookup, so the results screen,
history, segmentation and every rule on this page stay exactly as they were.

**Routing** (`ScriptDetector`): `InputScript` gained `.romanized` — Latin
letters, tone digits, spaces and the apostrophe, accepted with or without tone
marks (the range test in `isLatinScalar` allows Latin-1/Extended-A/B and the
Vietnamese block, so `xué xí` and `đạo` count). `.romanized` is lookupable and
names no script, so the sticky fallback still decides which spelling the sheet
leads with. Han mixed with Latin (`学xi`) stays `.invalid(.nonChinese)` — it is
neither a word nor a reading. The input cap is mode-dependent
(`RecognitionModel.inputLimit`): **8** characters for Han (the results card row)
and **24** for romanised text, which is keystrokes rather than word characters.

**Search keys** (`scripts/gen_sqlite.py` → `entries`, mirrored by
`InputSearch.key(for:kind:)` — keep the two in step):

| column | rule | example |
|---|---|---|
| `pinyin_key` | lowercase, marks and tone digits folded away, only letters/digits kept, ü spellings (`u:`, `v`, `ǚ`) all → `u` | `xué xí` → `xuexi`, `nv3` → `nu` |
| `hanviet_key` | the same folding (incl. `đ` → `d`, which NFD does not decompose), **v kept** — a letter in Vietnamese — first reading per syllable | `học tập` → `hoctap`, `việt` → `viet`, `đạo` → `dao` |
| `freq` | corpus count of the headword (BCC multi-domain list, 79,946 rows have one) | `学习` 154,633 |

Both keys are indexed (`idx_pinyin_key`, `idx_hanviet_key`) and queried as a
range — `key >= q AND key < q + "\u{10FFFF}"` — so a lookup is an index seek,
not a scan. Cost: `dictionary.db` 17 MB → **25 MB** (26.1 MB on disk).

**Query** (`DictionaryDatabase.candidates(matching:kind:limit:)`): order by
*exact key hit first*, then `freq` desc, then shorter spelling, then id — typing
`xuexi` opens on 学习 rather than 学习班, and `yi` on 一 rather than a rare
character. Results are deduplicated **by spelling** (中 read `trung` and `trúng`
is one choice to make; the reading shown is the best-ranked one), headwords
longer than the 8-character box cap are skipped, and the list is capped at 40
per kind. Queries shorter than `InputSearch.minimumLength` (2) are not searched.

**Tones are honoured when they are typed.** A query carrying marks (`hải`,
`hǎo`, `học tập`) or **pinyin tone digits** (`guan4li4`, `xue2xi2`, converted to
`guànlì` / `xuéxí` at query time) is matched against the stored reading *with its
marks kept* — the same range trick over the display column with its separators
folded away (`lower(replace(pinyin,' ',''))`,
`lower(replace(hanviet, char(31), ''))`), so `hải` lists 海 and its compounds but
never hài/hại, `hǎo` never surfaces hào, and `guan4li4` opens on 惯例 (guàn lì)
instead of 管理 (guǎn lǐ). An unmarked query (`hai`, `hao`, `guanli`) keeps the
toneless match, which is what makes it list every variant — `hai` includes 鞋
(hài) and 害 (hại), `guanli` opens on 管理 by frequency. Exact-toned hits sort
above the rest. Numbered pinyin is placed by the standard rule — mark a, then e,
then o, else the last of i/u/ü (`gui3` → guǐ, `liu2` → liú), with `v`/`u:` read
as ü (`lv4` → lǜ) and digits 0/5 leaving the syllable unmarked.

**An unmarked Hán-Việt query is tone-specific too** — in Vietnamese the absence
of a mark *is* a tone (ngang, the level one), unlike pinyin where an unmarked
syllable means "any tone". So the readings spelled exactly as typed lead:
`phong` opens 风 · 封 · 疯 · 蜂 · 峰 (all `phong`) and only then ranks
`phóng`/`phòng` by frequency, instead of 放 (phóng) taking the top spot.
Nothing is filtered — type `phóng` or `phòng` and the toned match narrows to that
tone, leave it off and the other tones follow below. `dao` therefore leads with
摇/遥 (`dao`) and leaves 道 (`đạo`) further down: the way to ask for 道 is `đạo`.

**Which romanisation is searched** comes from the marks
(`InputSearch.romanization(for:)`), so a Vietnamese query is not buried under
pinyin hits:

| typed | verdict | why |
|---|---|---|
| `hải`, `học`, `đạo`, `việt` | **Hán-Việt only** | hook above (ả), dot below (ạ), tilde (ã), đ, ơ/ư, â/ê/ô, ă — marks or letters pinyin does not use |
| `hǎo`, `nǚ`, `lǜ`, `guan4li4` | **Pinyin only** | caron (ǎ), diaeresis (ü), macron (ā), and tone digits — a pinyin convention Vietnamese never uses |
| `xuexi`, `hai`, `hoc tap`, `xué` | **both** | no marks, or only the acute/grave the two systems share |

`hải` therefore opens a Hán-Việt-only sheet (40 readings, led by 海) instead of a
wall of pinyin matches for "hai"; `hǎi` opens the pinyin one. A query carrying
marks from both systems stays `both` — nothing typed is silently dropped.

**The sheet** (`InputCandidatesSheet`): `Look up` on romanised input sets
`RecognitionModel.candidateRequest`, and the sheet shows each romanisation as
its **own tab** — a query that matched both (`hai`, `ma`) would otherwise bury
the Hán-Việt list under dozens of pinyin rows, and someone who meant the
Vietnamese reading would have to scroll past all of them. When both matched the
tab bar carries the hit counts ("Pinyin 40" / "Hán-Việt 40"); when the marks
picked one (the common case) there is no tab bar at all, just its label over the
list. Each row is **two lines**: a header with the **simplified spelling on the
left and the traditional one on the right** (17 pt, primary, same size and
colour — the tab already says which script the lookup is in), then the readings
`xué xí · học tập` and the start of the definition beneath, full width. Keeping
the two spellings apart rather than side by side in one run is what makes the
column readable: the eye lands on 学习 at the left edge and finds 學習 at the
same place on every row. Tapping a row closes the sheet, fills the box and looks
the word up; Done closes it unchanged. An empty result shows "No matches" with
the query quoted.

Known limits, all intended: an *unmarked pinyin* reading cannot pick a tone
(`mǎ`/`má` share the key, so 吗 the most frequent wins the top spot — type the
tone to narrow it; Hán-Việt behaves the other way, see above); the 4,228 entries
with no Hán-Việt reading cannot be found by Hán-Việt; accented capitals inside a
stored reading (`Ả`) are not case-folded by SQLite's ASCII-only `lower()`, which
affects a handful of rare entries; and the sheet is a picker, not a
typo-tolerant search — there is no fuzzy matching.

Verified by `scripts/input_search_test.sh` (key normalisation + real queries:
`xuexi` → 学习, `ma` → 吗, `yi` → 一, `hoc tap` → 学习, `trung` → 中, `việt` →
越, `phong` → 风, 封 (the ngang-tone readings above 放), `đ`/`v`/tone-digit
handling, dedupe, cap, empty sections, the pinyin/Hán-Việt/both detection, and
tone-preserving matching — `hải` lists only `hải…`, `hǎo` only `hǎo…`, while
`hai`/`hao` still list every variant),
`scripts/script_detector_test.sh` (`.romanized`, mixed input, scripts other than
Latin stay invalid) and `scripts/segmenter_test.sh` (the untouched dictionary
paths). `-HCCRInputTest` logs the detection for a set of sample queries, types
`guan4li4` (or whatever query follows the flag — `-HCCRInputTest phong`), runs
Look up and logs `[HCCR-INPUT]` for scripted screenshots.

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
scripts/test_all.sh [--sim]       # every suite below in one command
scripts/native_smoke.sh           # Layer 3 + the real model end-to-end (host)
scripts/stroke_collector_test.sh  # stroke separation + raster pen rule (host)
scripts/segmenter_test.sh         # segmentation + pinyin + CVDICT queries (host)
scripts/script_detector_test.sh   # simplified/traditional input detector (host)
scripts/lookup_history_test.sh    # lookup history store behind settings (host)
scripts/stroke_data_test.sh       # bundled stroke database contents (host)
scripts/character_data_test.sh    # bundled radical/part database + store (host)
scripts/input_search_test.sh      # typed pinyin / Hán-Việt candidate search (host)
scripts/licenses_test.sh          # bundled license texts + Licenses screen (host)
```

There is no XCTest target: every suite is a host binary that compiles the
production sources and asserts on them, so the whole set runs in ~10 s without
a simulator. `scripts/test_all.sh` runs the nine of them in order and prints
one `PASS` / `FAIL` line each (per-suite output in
`/tmp/hanviet_tests/<suite>.log`, the tail of a failing one echoed, non-zero
exit if anything failed). `--sim` adds the eight DEBUG launch-argument checks —
it builds and installs the app first, on the booted simulator (booting the
first available iPhone when none is running; `SIM_DEVICE=<name|UDID>` picks
another), then waits for each hook's `[HCCR-…] -> PASS` line with
`SIM_TIMEOUT` (default 60 s) per check. With `--sim` the build happens first and
the host suites follow, because `licenses_test` compares the *shipped* resources
with what is on disk — it needs the product these sources produce, not the
previous build's:

```bash
scripts/test_all.sh --list          # the 9 host suites + 8 simulator checks
scripts/test_all.sh input_search    # one host suite
scripts/test_all.sh sim_input       # one simulator check (implies --sim)
scripts/test_all.sh --sim           # everything, ~40 s including the build
```

It also repairs the stale build database from §6 before installing, so a
`BUILD SUCCEEDED` that compiled nothing cannot pass silently.

`scripts/input_search_test.sh` compiles the production `InputSearch.swift` and
`DictionaryDatabase.swift` unchanged and pins the romanised-input search
(section 3.12): the key normalisation the build applies (`xué xí` → `xuexi`,
`xue2xi2` → `xuexi`, `nv3` → `nu`, `đạo` → `dao`, `việt` → `viet`, apostrophes
and hyphens dropped), numbered→marked pinyin (`guan4li4` → `guànlì`, `gui3` →
guǐ, `liu2` → liú, `lv4` → lǜ, `ma5` → ma) and the real queries — `xuexi` → 学习
first, `ma` → 吗, `yi` → 一 (corpus frequency beating dictionary order),
`guan4li4` → 惯例 while unmarked `guanli` still opens on 管理, `hoc tap` → 学习,
`trung` → 中, `việt` → 越, `phong` → 风 then 封 (ngang tone first, 放 below) —
plus dedupe by spelling, the 40-row cap, the 8-character headword limit, the
two-letter minimum, empty sections, the pinyin/Hán-Việt/both detection and
tone-preserving matching (`hải` lists only `hải…`, `hǎo` only `hǎo…`, while
`hai`/`hao` still list every variant).

`scripts/character_data_test.sh` checks `hanviet/CharacterData/character_data.db`
(section 3.11): the schema, the row count, that no component cell can hold a
`？`, an IDS operator or a multi-glyph part, the atomic/incomplete counts, and
that 好 decodes as 女 nǚ nữ + 子 zǐ tử; then it compiles
`CharacterDataStore.swift` unchanged with `tests/character_data_test.swift` and
pins 好 / 想 / 说 / 学 / 學 / 一, the readings on radical and parts, and the
incomplete marker that drives the UI's ellipsis.

`scripts/script_detector_test.sh` compiles the production `Segmenter.swift`
and `ScriptDetector.swift` unchanged and pins the classifier the app runs on
every text-box edit: 学习 → simplified, 學習 → traditional, 学發 → mixed
(valid — one model reads both), `abc学习`/`123`/emoji → non-Chinese,
你好/中 → ambiguous (valid in both), punctuation/whitespace ignored, and the
four simplified-charset characters that read as traditional (乾 俱 著 藉). It
also pins the rules `RecognitionModel` derives from it — `isLookupable` (only
`.empty` and `.invalid` disable Look up) and `derivedScript` (decisive text
wins; neutral/mixed/empty keeps the sticky fallback).

`scripts/lookup_history_test.sh` compiles the production `Segmenter.swift`,
`ScriptDetector.swift` and `LookupHistory.swift` unchanged and pins the
lookup history behind the history sheet (section 3.10): newest-first order,
the pinyin + Hán-Việt readings recorded with each lookup (both halves, pinyin
only, and none at all), the move-to-front dedup of the same (text, script)
pair and its readings refresh, the 50-entry cap with the newest surviving,
clear, the UserDefaults round trip (texts, readings, ids and sub-second dates
— the store encodes dates as seconds-since-reference doubles, since ISO-8601
would truncate), storage written before the readings existed (which decodes
with empty readings rather than as corrupt data) and the corrupt-data fallback
to an empty history.

`scripts/licenses_test.sh` compiles `tests/licenses_test.swift` (Foundation
only) and checks the licenses screen against its folder (section 3.10.1): it
parses every `Entry(id:)` out of `LicensesView.swift`, asserts each one has a
bundled non-stub file, asserts no bundled file is unreachable, and — when a
built `hanviet.app` is present (the newest in DerivedData, or the path given as
`$1`) — loads each file through `Bundle(path:)` with the view's own two-step
lookup and compares it to the file on disk byte for byte. That is what catches
the one easy mistake here: a text added to `hanviet/Licenses/` that the release
build never copied into the bundle.

The app's **own** code is MIT (`LICENSE` at the repo root, © 2026 tontran76);
that license covers the Swift/C/C++/ObjC++ sources, the scripts and these docs,
not the bundled data or binaries — CVDICT stays CC BY-SA 4.0 (so
`dictionary.db`, a derivative, does too), and the rest keep the terms listed in
§3.10.1.

`scripts/segmenter_test.sh` compiles the production `Segmenter.swift`,
`ScriptDetector.swift`, `DictionaryDatabase.swift` and `LookupSession.swift`
unchanged; with `hanviet/Dictionary/dictionary.db` present it also exercises
real CVDICT lookups (exact match on both Han columns, prefix scans, and the
full `LookupSession.build` pipeline), the preconverted display-form pinyin,
the precomputed Hán-Việt readings
(tone-differentiated readings, the all-or-nothing word join, the
syllable-count refusal), the frequent-word lists (`phrases(for:)` order
and limit, every listed word resolving, the same list riding on
`WordCharacter.phrases`, and each word's own script — 学's Simplified, a
traditional-only 說's Traditional, and a script-neutral 狗/中's Simplified
even inside a traditional session), the session's own readings (`LookupReadings`: 学习 →
"xué xí · học tập", a two-card input read as one phrase, and a headword without
a Hán-Việt reading keeping the pinyin alone) and the other-script layout rule
(`AlternateForms`: in a simplified box 发's 發/髮 → per reading row and 学习's
學習 → the header's corner; 恒 → 恆 at the corner while its "variant of" entry
carries its own 恒 on that row; in a traditional box 學習 → 学习 at the corner,
with a form the header already shows shown nowhere — against synthetic
entries and against real ones), plus the per-box script derivation (学發 → two
cards carrying `.simplified` and `.traditional`, neutral 中 falling back to
the session target). Segmentation is the hybrid design:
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

xcrun simctl launch booted com.tontran76.hanviet -HCCRHistoryTest
# console: [HCCR-HISTORY] entries=2 focused=no   (the history sheet is open)

xcrun simctl launch booted com.tontran76.hanviet -HCCRHistoryTestFocus
# console: [HCCR-HISTORY] focusing the box (clock must be hidden)
# the screenshot must show the 0/8 counter but no clock icon

xcrun simctl launch booted com.tontran76.hanviet -HCCRSettingsTest
xcrun simctl launch booted com.tontran76.hanviet -HCCRSettingsTest licenses
# console: [HCCR-SETTINGS] presenting settings licenses=yes
#          [HCCR-SETTINGS] pushed licenses=yes   (Settings → Licenses)
```

The UI-only hooks exist for screenshots: `-HCCRHistoryTest` seeds two entries
and presents the history sheet, `-HCCRHistoryTestFocus` focuses the text box
instead (to check the clock icon disappears), and `-HCCRSettingsTest` presents
Settings — followed by `licenses` it pushes the licenses screen. None of them
looks anything up, so they need no model.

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

**`BUILD SUCCEEDED` but the app did not change**
xcodebuild's incremental database can go stale: the build reports success while
compiling nothing (`grep SwiftCompile` on the log finds no lines) and
`simctl install` then keeps reinstalling the previous binary, which reads as
"my code change did nothing". Drop the database and rebuild:

```bash
rm -rf ~/Library/Developer/Xcode/DerivedData/hanviet-*/Build/Intermediates.noindex/XCBuildData
```

`scripts/test_all.sh --sim` detects this case on its own (a source newer than
`hanviet.app/hanviet.debug.dylib` with no compile steps in the log) and forces
the rebuild.

**Grepping the app binary finds nothing you just added**
Debug builds keep the compiled code in `hanviet.app/hanviet.debug.dylib`; the
`hanviet.app/hanviet` executable is a ~72 KB launcher. Search the `.dylib`.


