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
│   ├── DictionaryDatabase.swift    # read-only SQLite over dictionary.db
│   ├── HanVietStore.swift          # read-only SQLite over hanviet.db
│   ├── StrokeDataStore.swift       # read-only SQLite over stroke_data.db
│   ├── LookupSession.swift         # cards + matches + character readings
│   ├── LookupResultView.swift      # Layer 1: dictionary results screen
│   ├── Pinyin.swift                # "xue2 xi2" -> "xué xí"
│   ├── Dictionary/
│   │   └── dictionary.db           # CVDICT (15 MB, committed, see 3.6)
│   ├── StrokeData/
│   │   └── stroke_data.db          # stroke order (37 MB, committed, see 3.7)
│   ├── HanVietData/
│   │   └── hanviet.db              # Hán-Việt readings (400 KB, committed, see 3.8)
│   ├── Native/
│   │   ├── preprocess.c/.h         # VERBATIM copy of src/cpp/ (zero drift)
│   │   ├── HandwrittenEngine.hpp/.cpp   # Layer 3: NCNN runner
│   │   └── HandwrittenEngineWrapper.h/.mm  # Layer 2: ObjC++ facade
│   └── Model/                      # copied into app bundle (Resources phase)
│       ├── model.ncnn.param  (7.6 KB,  in0 -> out0, 3755 logits)
│       ├── model.ncnn.bin    (4.1 MB, INT8)
│       └── charset.json      (3,755 characters)
├── third_party/                    # NOT in the synced group (vendored, gitignored)
│   ├── ncnn.xcframework            # ncnn-20260526-apple.zip (CPU-only)
│   └── openmp.xcframework          # required: ncnn references omp_* symbols
├── scripts/fetch_ncnn.sh           # downloads/unzips both xcframeworks
├── scripts/fetch_dictionary.sh     # refreshes CVDICT dictionary.db (see 3.6)
├── scripts/gen_sqlite.py           # CVDICT.u8 -> dictionary.db generator
├── scripts/fetch_stroke_data.sh    # refreshes stroke_data.db (see 3.7)
├── scripts/gen_stroke_db.py        # hanzi-writer-data -> stroke_data.db
├── scripts/fetch_hanviet.sh        # refreshes hanviet.db (see 3.8)
├── scripts/gen_hanviet_sqlite.py   # hanviet.csv -> hanviet.db generator
├── scripts/native_smoke.sh         # host-side end-to-end model test
├── scripts/segmenter_test.sh       # host-side segmentation + pinyin test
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

`hanviet/Model/*` lives inside the synchronized root group, so Xcode's
Resources build phase copies them into the app bundle root — no manual phase
entry. Verify after a build:

```bash
ls "$BUILT_PRODUCTS_DIR/hanviet.app" | grep -E 'param|bin|json'
# charset.json  model.ncnn.bin  model.ncnn.param
```

At runtime they are resolved with `Bundle.main.path(forResource:ofType:)`
(see `RecognitionModel.init`).

### 3.6 Dictionary (CVDICT SQLite)

The lookup flow queries the CVDICT Hán-Việt dictionary (122,596 entries)
from a 15 MB SQLite file bundled as a resource.

| Object | Value |
|---|---|
| `PBXFileReference` (68138306) | `libsqlite3.tbd`, `sourceTree = SDKROOT`, `path = usr/lib/libsqlite3.tbd` |
| `PBXBuildFile` (68138305) | in the `PBXFrameworksBuildPhase` (6813823C) alongside ncnn/openmp |

Swift accesses it with `import SQLite3` (SDK Clang module) — the explicit
`.tbd` entry keeps the link visible and independent of autolinking.

`dictionary.db` is **committed** to this repo (like `model.ncnn.bin`): a
fresh clone builds with no Python and no network. The script below exists to
*refresh* it when upstream CVDICT publishes new entries:

```bash
scripts/fetch_dictionary.sh            # no-op while the db is present
scripts/fetch_dictionary.sh --update   # re-download CVDICT.u8 + regenerate
```

* Generator: `scripts/gen_sqlite.py` (parameterized copy of the script
  written in the CVDICT repo) — `CVDICT.u8` -> `entries` table plus the
  `idx_simplified` / `idx_traditional` indexes that back
  `DictionaryDatabase`'s exact lookups and prefix range scans.
* `CVDICT.u8` comes from `--dir <path>/CVDICT.u8` (or the `CVDICT_DIR`
  environment variable) when a local CVDICT checkout is supplied — handy for
  testing an upstream fix before it lands on GitHub; otherwise from
  `https://raw.githubusercontent.com/ph0ngp/CVDICT/main/CVDICT.u8`, cached
  in the gitignored `third_party/CVDICT/` (`CVDICT_URL` overrides).
* Regeneration writes `dictionary.db.tmp` and renames it into place, so a
  failed run can never leave a half-written database in the tree.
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

### 3.7 Stroke animation (hanziwriter-swift, SwiftPM)

The lookup screen's per-character stroke-order animation embeds
[`hanziwriter-swift`](https://github.com/pepebecker/hanziwriter-swift) 0.1.0 —
a WKWebView wrapper around `hanzi-writer.js` and the project's only SwiftPM
dependency:

| Object | Value |
|---|---|
| `XCRemoteSwiftPackageReference` (68138307) | `https://github.com/pepebecker/hanziwriter-swift.git`, `upToNextMajorVersion 0.1.0` |
| `XCSwiftPackageProductDependency` (68138308) | product `HanziWriter`, in the target's `packageProductDependencies` |
| `PBXBuildFile` (68138309) | product reference in the `PBXFrameworksBuildPhase` (6813823C) |

`hanviet.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
pins 0.1.0; the first build resolves the package from the network
(`xcodebuild -resolvePackageDependencies -project hanviet.xcodeproj -scheme hanviet`).

Runtime behaviour lives in `StrokeAnimationBox` (`hanviet/LookupResultView.swift`):

* Only single-Han-character boxes get animation boxes — in the header row,
  replacing the header text. Exactly one box per header, drawing the
  input character: a simplified character can map to 2–5 traditional
  forms (790 of 10,995 single-character keys in CVDICT), so a second
  "traditional" box could only ever show one arbitrary variant. The
  traditional spelling lives on the reading rows instead — one headword
  per entry when it differs from the simplified spelling (发 reads 發 in
  one row, 髮 in the next). Words and latin text keep the text header
  (the looked-up text; readings render underneath as full-width rows).
  Focus drives the boxes exclusively, one at a time
  (`CharacterBoxList` owns it): tap a box to focus it and replay its
  strokes on a loop in bright orange (with an orange ring), tap again —
  or let another box / a word card take focus — to stop; stopping
  unmounts the web view. The web view renders with hit testing disabled,
  so the tap reaches the box's gesture even mid-animation (WKWebView
  would otherwise swallow it).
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
* DEBUG-only `-HCCRStrokeTest` focuses the first character's animation box
  for scripted screenshot runs (pair with `-HCCRALookupTest`), and
  `-HCCRStrokeOffline` forbids the CDN step so those runs prove the bundle
  alone drives the animation.

### 3.8 Hán-Việt reading list (hanviet.db)

Every reading row can show the Sino-Vietnamese pronunciation next to the
pinyin (`學習 xué xí · học, tập`) because the app bundles a second, much
smaller SQLite file:

| Object | Value |
|---|---|
| `hanviet/HanVietData/hanviet.db` | `hanviet(char, pinyin, reading)` — 11,530 readings from 11,213 source rows, ~400 KB, in the synchronized root group (copied to the bundle root) |
| `HanVietStore` | read-only point lookups: one throwaway connection + one indexed row per reading, the same pattern as `DictionaryDatabase` |

Data: [`ph0ngp/hanviet-pinyin-wordlist`](https://github.com/ph0ngp/hanviet-pinyin-wordlist)
(**MIT**, © 2024 Phong Phan) — a list of Chinese → Sino-Vietnamese readings
keyed by *traditional* character + numbered pinyin, precisely so the right
Hán-Việt sound can be picked per reading (中 `zhong1` → trung vs `zhong4`
→ trúng). Sources cited upstream: Hán Nôm dictionary, Trần Văn Chánh,
Nguyễn Quốc Hùng, Thiều Chửu, CC-CEDICT.

```bash
scripts/fetch_hanviet.sh            # no-op while the db is present
scripts/fetch_hanviet.sh --update   # re-download hanviet.csv + regenerate
```

* Generator: `scripts/gen_hanviet_sqlite.py` — parses the CSV's Python-list
  `hanviet` column (`['trung']`, `['phật', 'phất']`, `[]` = no reading) and
  normalizes pinyin exactly like `HanVietStore.normalize` (lowercase, the
  trailing neutral-tone digit stripped). Rows with pinyin `*` mean "always
  reads this way" (一 → nhất) and are only consulted when the character has
  no row at all for the requested pinyin.
* The CSV is cached in the gitignored `third_party/hanviet-wordlist/`
  (`HANVIET_CSV` / `HANVIET_URL` override source and location).
* Lookup lives in `DictionaryDatabase.attachingHanViet(to:)`: the headword's
  characters are zipped with its pinyin syllables, **all-or-nothing** —
  a word only gets readings when every character resolves, so a partial
  join can never read as a wrong word (学习 must show "học tập", never just
  "học"). Syllable-count mismatches (兛 `shi2 ke4`) and non-Han headwords
  get none.
* The db is optional: `DictionaryDatabase(path:hanvietPath:)` accepts `nil`
  and entries then carry an empty `hanviet`, so the UI shows the pinyin
  alone — degradation, not failure.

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
scripts/native_smoke.sh           # Layer 3 + real model end-to-end (host)
scripts/stroke_collector_test.sh  # stroke separation unit test (host)
scripts/segmenter_test.sh         # segmentation + pinyin + CVDICT queries (host)
scripts/stroke_data_test.sh       # bundled stroke database contents (host)
```

`scripts/segmenter_test.sh` compiles the production `Segmenter.swift`,
`Pinyin.swift`, `DictionaryDatabase.swift`, `HanVietStore.swift` and
`LookupSession.swift` unchanged; with `hanviet/Dictionary/dictionary.db`
present it also exercises real CVDICT lookups (exact match on both Han
columns, prefix scans, and the full `LookupSession.build` pipeline), and
with `hanviet/HanVietData/hanviet.db` present the Hán-Việt readings too
(wildcard vs exact rows, tone-differentiated readings, the all-or-nothing
word join). Segmentation is the hybrid design:
NLTokenizer (zh-Hans) proposes boundaries, forward maximum matching against
the CVDICT key set repairs them, so every card maps to a real entry.

Stroke separation regression test (two strokes used to merge into one): the
unit test compiles the production `hanviet/StrokeCollector.swift` unchanged and
asserts that a second stroke starting right after `endStroke()` never extends
the first one. In-simulator end-to-end check:

```bash
xcrun simctl launch booted com.tontran76.hanviet -HCCRAutoStrokeTest
# console: [HCCR-AUTO] strokes=2 ... -> PASS (separated)
#          [HCCR] result top=十 count=5 latency=...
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


