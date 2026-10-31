#!/usr/bin/env bash
# Every hanviet test in one command.
#
#   scripts/test_all.sh                 # the eight host-side suites (~12 s)
#   scripts/test_all.sh --sim           # + the in-simulator checks (~1 min):
#                                       #   builds and installs the app first
#   scripts/test_all.sh input_search    # named suites only
#   scripts/test_all.sh --sim sim_input # one simulator check
#   scripts/test_all.sh --list          # what can be run
#
# The host suites compile the production sources with swiftc/clang and run
# real assertions, so they need nothing but the Xcode toolchain, sqlite3 and
# python3. The simulator checks are the DEBUG launch-argument hooks: each one
# drives the UI, prints a "[HCCR-…] -> PASS/FAIL" verdict to the console, and
# fails here when that verdict never arrives.
#
# Env: SIM_TIMEOUT (seconds per check, default 60), SIM_DEVICE (name or UDID
# to boot when no simulator is running, default: the first available iPhone).
set -uo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$SELF")/.."

HOST_SUITES=(
  native_smoke
  stroke_collector_test
  segmenter_test
  script_detector_test
  lookup_history_test
  stroke_data_test
  character_data_test
  input_search_test
  licenses_test
)

# name | launch arguments | console pattern that means PASS
# (the [ ] of the log tags are escaped: unescaped, grep reads them as a
#   character range and refuses to run)
SIM_CHECKS=(
  "sim_detect|-HCCRDetectionTest|\[HCCR-DETECT\] summary failures=0 -> PASS"
  "sim_stroke|-HCCRAutoStrokeTest|\[HCCR-AUTO\] strokes=.* -> PASS"
  "sim_select|-HCCRAutoSelectTest|\[HCCR-SELECT\] tap2 .* -> PASS"
  "sim_smallink|-HCCRSmallInkTest|\[HCCR-SMALLINK\] top=.* -> PASS"
  "sim_input|-HCCRInputTest phong|\[HCCR-INPUT\] text=phong .*hanviet=[1-9]"
  "sim_lookup|-HCCRALookupTest|\[HCCR-LOOKUP\] text=[^ ]+ cards=[1-9]"
  "sim_history|-HCCRHistoryTest|\[HCCR-HISTORY\] entries=2 focused=no"
  "sim_licenses|-HCCRSettingsTest licenses|\[HCCR-SETTINGS\] pushed licenses=yes"
)

BUNDLE_ID=com.tontran76.hanviet
SIM_TIMEOUT="${SIM_TIMEOUT:-60}"
BUILD_LOG=/tmp/hanviet_test_build.log
WORK=/tmp/hanviet_tests
mkdir -p "$WORK"

SIM_NAMES=()
for spec in "${SIM_CHECKS[@]}"; do SIM_NAMES+=("${spec%%|*}"); done

PASSED=()
FAILED=()

green() { [[ -t 1 ]] && printf '\033[32m%s\033[0m' "$1" || printf '%s' "$1"; }
red() { [[ -t 1 ]] && printf '\033[31m%s\033[0m' "$1" || printf '%s' "$1"; }

usage() {
  sed -n '2,18p' "$SELF" | sed 's/^# \{0,1\}//'
  echo
  echo "host suites:"
  printf '  %s\n' "${HOST_SUITES[@]}"
  echo "simulator checks (need --sim):"
  printf '%s\n' "${SIM_CHECKS[@]}" | cut -d'|' -f1 | sed 's/^/  /'
}

# --------------------------------------------------------------------------
# Host suites
# --------------------------------------------------------------------------

# Runs one script, keeps its output, prints a one-line verdict.
run_host_suite() {
  local name=$1 log="$WORK/$1.log" start=$SECONDS
  if ! [[ -x "scripts/$name.sh" ]]; then
    printf '%-4s %-24s %s\n' host "$name" "$(red "FAIL (no scripts/$name.sh)")"
    FAILED+=("$name")
    return
  fi
  if scripts/"$name".sh >"$log" 2>&1; then
    printf '%-4s %-24s %s  %ss\n' host "$name" "$(green PASS)" "$((SECONDS - start))"
    PASSED+=("$name")
  else
    printf '%-4s %-24s %s  %ss  (log: %s)\n' \
      host "$name" "$(red FAIL)" "$((SECONDS - start))" "$log"
    tail -n 12 "$log" | sed 's/^/       /'
    FAILED+=("$name")
  fi
}

# --------------------------------------------------------------------------
# Simulator checks
# --------------------------------------------------------------------------

booted_device() {
  python3 - <<'PY'
import json, subprocess
out = subprocess.check_output(["xcrun", "simctl", "list", "devices", "booted", "-j"])
for runtime in json.loads(out)["devices"].values():
    for device in runtime:
        print(device["udid"])
        raise SystemExit
PY
}

first_available_device() {
  python3 - "${SIM_DEVICE:-}" <<'PY'
import json, subprocess, sys
wanted = sys.argv[1]
try:
    out = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"])
except subprocess.CalledProcessError:
    raise SystemExit
devices = json.loads(out)["devices"]
for runtime in sorted(devices, reverse=True):
    for device in devices[runtime]:
        if wanted and wanted not in (device["name"], device["udid"]):
            continue
        if not wanted and "iPhone" not in device["name"]:
            continue
        print(device["udid"])
        raise SystemExit
PY
}

# xcodebuild's incremental database occasionally goes stale: it reports
# "BUILD SUCCEEDED" without compiling anything while the sources are newer
# than the product, which silently keeps reinstalling the previous binary.
# A checkout of HanziWriterKit next door counts as a source too (it is a remote
# package now, so this is skipped where the sibling does not exist) — a stale
# package build means new Swift but an old binary, which shows up as JS that
# "is not a function" (the page resource updates, the controller does not).
stale_build_database() {
  local binary="$1/hanviet.debug.dylib"   # Debug builds keep the code here
  [[ -f "$binary" ]] || binary="$1/hanviet"
  grep -qE 'SwiftCompile|CompileSwiftSources' "$BUILD_LOG" && return 1
  [[ -n "$(find hanviet ../hanziwriter-kit/Sources \
              -name '*.swift' -newer "$binary" -print -quit 2>/dev/null)" ]]
}

# Builds the app for the running simulator, installs it, echoes the .app path.
build_and_install() {
  local udid=$1 settings app bucket
  local -a build=(xcodebuild -project hanviet.xcodeproj -scheme hanviet
                  -configuration Debug
                  -destination "platform=iOS Simulator,id=$udid"
                  CODE_SIGNING_ALLOWED=NO build)

  "${build[@]}" >"$BUILD_LOG" 2>&1 || {
    echo "xcodebuild failed — see $BUILD_LOG" >&2
    tail -n 15 "$BUILD_LOG" >&2
    return 1
  }

  settings="$(xcodebuild -project hanviet.xcodeproj -scheme hanviet \
    -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -showBuildSettings 2>/dev/null)"
  app="$(printf '%s\n' "$settings" \
    | awk -F' = ' '/ TARGET_BUILD_DIR = /{d=$2} / WRAPPER_NAME = /{w=$2} END{print d"/"w}')"
  [[ -d "$app" ]] || { echo "no build product at '$app'" >&2; return 1; }

  if stale_build_database "$app"; then
    bucket="$(cd "$app/../../.." && pwd)/Intermediates.noindex/XCBuildData"
    echo "note - stale build database, forcing a rebuild ($bucket)" >&2
    rm -rf "$bucket"
    "${build[@]}" >"$BUILD_LOG" 2>&1 || {
      echo "xcodebuild failed — see $BUILD_LOG" >&2
      return 1
    }
  fi

  xcrun simctl install "$udid" "$app" || { echo "simctl install failed" >&2; return 1; }
  echo "$app"
}

STREAM_PID=""
cleanup_stream() {
  [[ -n "$STREAM_PID" ]] || return 0
  kill "$STREAM_PID" 2>/dev/null
  wait "$STREAM_PID" 2>/dev/null
  STREAM_PID=""
}
trap cleanup_stream EXIT INT TERM

# Launches the app with a hook's arguments and waits for its verdict in the
# console stream. A "-> FAIL" or a non-zero failure summary ends the wait
# early instead of burning the whole timeout.
run_sim_check() {
  local spec=$1 name args pattern log verdict=timeout
  name="${spec%%|*}"
  spec="${spec#*|}"
  args="${spec%%|*}"
  pattern="${spec#*|}"
  log="$WORK/$name.log"
  local start=$SECONDS

  : >"$log"
  xcrun simctl spawn "$UDID" log stream --style compact --level info \
    --predicate 'eventMessage CONTAINS "HCCR"' >"$log" 2>&1 &
  STREAM_PID=$!
  sleep 1.5                                # let the stream attach first
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1
  # shellcheck disable=SC2086  # the launch arguments are separate words
  xcrun simctl launch "$UDID" "$BUNDLE_ID" $args >/dev/null 2>&1

  local deadline=$((SECONDS + SIM_TIMEOUT))
  while ((SECONDS < deadline)); do
    if grep -qE -- "$pattern" "$log"; then verdict=pass; break; fi
    if grep -qE -- '-> FAIL|summary failures=[1-9]' "$log"; then verdict=fail; break; fi
    sleep 0.5
  done
  cleanup_stream
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1

  if [[ "$verdict" == pass ]]; then
    printf '%-4s %-24s %s  %ss\n' sim "$name" "$(green PASS)" "$((SECONDS - start))"
    PASSED+=("$name")
  else
    printf '%-4s %-24s %s  %ss  (log: %s)\n' \
      sim "$name" "$(red "FAIL ($verdict)")" "$((SECONDS - start))" "$log"
    grep -E 'HCCR' "$log" | tail -n 8 | sed 's/^/       /'
    FAILED+=("$name")
  fi
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

WANT_SIM=0
SELECTED=()
for arg in "$@"; do
  case "$arg" in
    --sim) WANT_SIM=1 ;;
    -h|--help) usage; exit 0 ;;
    --list)
      printf '%s\n' "${HOST_SUITES[@]}"
      printf '%s\n' "${SIM_CHECKS[@]}" | cut -d'|' -f1
      exit 0
      ;;
    -*) echo "unknown option: $arg" >&2; usage >&2; exit 2 ;;
    *) SELECTED+=("$arg") ;;
  esac
done

known_names() {
  printf '%s\n' "${HOST_SUITES[@]}"
  printf '%s\n' "${SIM_NAMES[@]}"
}

# "input_search" is accepted for "input_search_test", so the suites can be named
# the way the docs mention them instead of by script file name.
matches() {
  local requested=$1 candidate=$2
  [[ "$candidate" == "$requested" || "$candidate" == "${requested}_test" ]]
}

is_known() {
  local candidate
  for candidate in "${HOST_SUITES[@]}" "${SIM_NAMES[@]}"; do
    matches "$1" "$candidate" && return 0
  done
  return 1
}

is_sim() {
  local candidate
  for candidate in "${SIM_NAMES[@]}"; do
    matches "$1" "$candidate" && return 0
  done
  return 1
}

for name in ${SELECTED[0]+"${SELECTED[@]}"}; do
  if ! is_known "$name"; then
    echo "unknown test: $name (try --list)" >&2
    exit 2
  fi
  # Asking for a simulator check by name implies --sim.
  is_sim "$name" && WANT_SIM=1
done

# No names given means everything; otherwise only what was asked for.
selected() {
  local name=$1 candidate
  ((${#SELECTED[@]} == 0)) && return 0
  for candidate in "${SELECTED[@]}"; do
    matches "$candidate" "$name" && return 0
  done
  return 1
}

echo "hanviet tests"

SIM_SELECTED=()
for spec in "${SIM_CHECKS[@]}"; do
  selected "${spec%%|*}" && SIM_SELECTED+=("$spec")
done

if ((${#SIM_SELECTED[@]} > 0)) && ((WANT_SIM == 0)); then
  echo "note - ${#SIM_SELECTED[@]} simulator check(s) skipped (pass --sim to run them)"
fi

if ((WANT_SIM == 1)) && ((${#SIM_SELECTED[@]} > 0)); then
  if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  UDID="$(booted_device)"
  if [[ -z "$UDID" ]]; then
    UDID="$(first_available_device)"
    if [[ -z "$UDID" ]]; then
      echo "no simulator available — boot one in Xcode or set SIM_DEVICE" >&2
      exit 1
    fi
    echo "booting simulator $UDID"
    xcrun simctl boot "$UDID" >/dev/null 2>&1
    xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1
  fi
  echo "simulator $UDID"
  if ! app="$(build_and_install "$UDID")"; then
    echo "$(red 'build/install failed') — simulator checks not run" >&2
    exit 1
  fi
  echo "app $app"
fi

# The host suites run after the build (when --sim prepared it): licenses_test
# compares the shipped resources with what is on disk, so it needs the product
# these sources produce rather than the previous build's.
for suite in "${HOST_SUITES[@]}"; do
  selected "$suite" && run_host_suite "$suite"
done

if ((WANT_SIM == 1)) && ((${#SIM_SELECTED[@]} > 0)); then
  for spec in "${SIM_SELECTED[@]}"; do
    run_sim_check "$spec"
  done
fi

echo
if ((${#FAILED[@]} == 0)); then
  echo "$(green "ALL ${#PASSED[@]} TESTS PASSED")"
  exit 0
fi
echo "$(red "${#FAILED[@]} FAILED") of $(( ${#PASSED[@]} + ${#FAILED[@]} )): ${FAILED[*]}"
exit 1

