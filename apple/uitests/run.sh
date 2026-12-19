#!/usr/bin/env bash
# The UI walkthrough: builds the iOS app and its UI tests, then opens the main
# menu on an iPad and an iPhone in each configuration and saves screenshots and
# notes (the sidebar's width, its rows' heights) to apple/uitests/out/ (not committed).
#
#   apple/uitests/run.sh                    every configuration
#   apple/uitests/run.sh ipad-dark-land     only the ones named (see CONFIGS)
#   KEEP_SIMS=1 apple/uitests/run.sh        leave the simulators it made
#   BESTSHOT_UI_DD=<dir>                    keep the build between runs
#   BESTSHOT_UI_OUT=<dir>                   where the screenshots go
#   BESTSHOT_UI_HAVE_LOCK=1                 the caller holds ~/claude-dd/sim.lock already
#   BESTSHOT_UI_ONLY="A/test B"             which tests (default MainMenuWalkthrough/testMainMenu;
#                                           TriageTopBar is Triage's bar and its Share)
#
# Needs the Rust core built first (scripts/build-core.sh). It runs on fresh
# simulators, whose Photos library has only Apple's sample pictures.
# On Dan's Mac, one simulator run at a time: it waits for ~/claude-dd/sim.lock
# when that folder exists, and one xcodebuild at a time.
set -euo pipefail
cd "$(dirname "$0")/.."
APPLE="$PWD"
OUT="${BESTSHOT_UI_OUT:-$APPLE/uitests/out}"
WORK="$(mktemp -d -t bestshot-ui)"
DD="${BESTSHOT_UI_DD:-$WORK/dd}"
RUNTIME="${BESTSHOT_UI_RUNTIME:-$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-26-[0-9]*' | tail -1)}"
mkdir -p "$OUT"

# name            device look  orientation text size
CONFIGS=(
  "ipad-dark-land   pad    dark  landscape   -"
  "ipad-dark-port   pad    dark  portrait    -"
  "ipad-light-land  pad    light landscape   -"
  "ipad-ax-land     pad    dark  landscape   UICTContentSizeCategoryAccessibilityXXXL"
  "iphone-dark      phone  dark  portrait    -"
  "iphone-light     phone  light portrait    -"
  "iphone-ax        phone  dark  portrait    UICTContentSizeCategoryAccessibilityXXXL"
)
ONLY=()
for t in ${BESTSHOT_UI_ONLY:-MainMenuWalkthrough/testMainMenu}; do ONLY+=("-only-testing:BestShotUITests/$t"); done
WANT=("$@")

PHONE=""; PAD=""; LOCKED=""
cleanup() {
  if [[ -z "${KEEP_SIMS:-}" ]]; then
    for s in $PHONE $PAD; do xcrun simctl shutdown "$s" >/dev/null 2>&1 || true; xcrun simctl delete "$s" >/dev/null 2>&1 || true; done
  fi
  [[ -n "$LOCKED" ]] && rmdir "$HOME/claude-dd/sim.lock" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

[[ -d Frameworks/BestShotCore.xcframework ]] || { echo "no Rust core: run scripts/build-core.sh first" >&2; exit 1; }

echo "== build (waiting for other builds)"
while pgrep -x xcodebuild >/dev/null; do sleep 20; done
xcodegen generate -q >/dev/null
nice -n 10 xcodebuild -project BestShot.xcodeproj -scheme BestShotUITests -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DD" -jobs 2 build-for-testing -quiet CODE_SIGNING_ALLOWED=NO \
  COMPILATION_CACHE_ENABLE_CACHING=NO COMPILER_INDEX_STORE_ENABLE=NO > "$OUT/build.log" 2>&1 \
  || { tail -40 "$OUT/build.log" >&2; exit 1; }

echo "== simulators (waiting for the lock)"
if [[ -d "$HOME/claude-dd" && -z "${BESTSHOT_UI_HAVE_LOCK:-}" ]]; then
  for _ in $(seq 180); do mkdir "$HOME/claude-dd/sim.lock" 2>/dev/null && { LOCKED=1; break; }; sleep 20; done
  [[ -n "$LOCKED" ]] || { echo "the simulator lock stayed taken for an hour" >&2; exit 1; }
fi
boot() {
  xcrun simctl boot "$1"
  xcrun simctl bootstatus "$1" >/dev/null
  # Photo analysis eats the CPU on a fresh simulator.
  xcrun simctl spawn "$1" launchctl kill SIGTERM system/com.apple.mediaanalysisd >/dev/null 2>&1 || true
}
want() { [[ ${#WANT[@]} -eq 0 ]] && return 0; for w in "${WANT[@]}"; do [[ "$w" == "$1" ]] && return 0; done; return 1; }
FAILED=0
for c in "${CONFIGS[@]}"; do
  read -r name device look orient text <<< "$c"
  want "$name" || continue
  if [[ $device == phone ]]; then
    [[ -n "$PHONE" ]] || { PHONE=$(xcrun simctl create "bestshot-ui-phone" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$RUNTIME"); boot "$PHONE"; }
    sim=$PHONE
  else
    [[ -n "$PAD" ]] || { PAD=$(xcrun simctl create "bestshot-ui-pad" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB "$RUNTIME"); boot "$PAD"; }
    sim=$PAD
  fi
  xcrun simctl ui "$sim" appearance "$look"
  # Each configuration opens on a first launch: no projects, Photos not yet asked.
  # The walkthrough allows Photos at the prompt; the simulator's library holds
  # only Apple's sample pictures, and it opens none.
  xcrun simctl uninstall "$sim" com.caddickbrown.bestshot >/dev/null 2>&1 || true
  echo "== $name"
  [[ $text == - ]] && text=""
  if TEST_RUNNER_BESTSHOT_UI_RUN=$name TEST_RUNNER_BESTSHOT_UI_OUT="$OUT" TEST_RUNNER_BESTSHOT_UI_ORIENT=$orient \
     TEST_RUNNER_BESTSHOT_UI_TEXT=$text \
     xcodebuild -project BestShot.xcodeproj -scheme BestShotUITests -destination "id=$sim" -derivedDataPath "$DD" \
     test-without-building "${ONLY[@]}" > "$OUT/$name-test.log" 2>&1; then
    echo "   passed"
    # Screenshots come out in the portrait frame: turn the landscape ones upright.
    if [[ $orient == landscape ]]; then
      python3 -c 'import sys; from PIL import Image
for f in sys.argv[1:]: Image.open(f).rotate(90, expand=True).save(f)' "$OUT/$name"-*.png 2>/dev/null || true
    fi
  else
    FAILED=1; echo "   failed: $OUT/$name-test.log"
  fi
done
echo "screenshots and notes: $OUT"
exit $FAILED
