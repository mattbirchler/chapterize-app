#!/bin/bash
# Captures raw App Store screenshots for iPhone, iPad, and Mac using the
# Debug-only screenshot demo mode (-ScreenshotDemo). Part of `fastlane screenshots`.
#
#   scripts/capture_screenshots.sh            # everything
#   scripts/capture_screenshots.sh mac        # just the Mac windows
#   scripts/capture_screenshots.sh ios        # just the simulators
#   scripts/capture_screenshots.sh duo        # one simulator: iphone, duo or ipad
#   scripts/capture_screenshots.sh mac magic  # one screen, while iterating
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=birchtree.ChapterPod
RAW="$PWD/fastlane/screenshots/raw"
IPHONE_DEVICE="iPhone 17 Pro Max"
IPAD_DEVICE="iPad Pro 13-inch (M5)"
DUO_DEVICE="iPhone Duo"
WHAT="${1:-all}"
# Optional second argument limits the capture to one screen while iterating.
ONLY="${2:-}"

# screen:appearance. The Mac set leads with the editor and gives the two
# "let the Mac do the work" screens a dark window so the gallery has contrast.
MAC_SCREENS="chapters:light transcript:light magic:dark enhance:dark shows:light export:light"
# Same story on iOS minus Enhance (Mac only). Demo mode keeps the seeded
# selection on compact width, so a phone lands on the editor or the show
# detail instead of the list.
IOS_SCREENS="chapters:light transcript:light magic:dark shows:light export:light import:light"

mkdir -p "$RAW"

capture_sim() {
  # name, simulator device type, and the display to capture: empty for a
  # single-screen device, 3 for the iPhone Duo's inner display (1 is the
  # outer). The Duo renders the inner display only while it is open, and
  # simctl has no pose command: open it in Xcode's Device Hub first, or the
  # capture is a black image, which this script treats as a failure.
  local name=$1 device=$2 display=${3:-} udid
  # SIM_UDID pins one simulator (handy when another job owns the usual one);
  # otherwise prefer an already-booted device of this type, else the first
  # available.
  udid="${SIM_UDID:-}"
  if [ -z "$udid" ]; then
    udid=$(xcrun simctl list devices available | grep "$device (" | grep "Booted" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' || true)
  fi
  if [ -z "$udid" ]; then
    udid=$(xcrun simctl list devices available | grep "$device (" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
  fi
  echo "==> Capturing $name ($device, $udid)"

  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl status_bar "$udid" override --time "9:41" \
    --batteryState discharging --batteryLevel 100 --cellularBars 4 --wifiBars 3
  # Keep the swipe-typing tutorial out of shots if a keyboard ever appears
  xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences \
    DidShowContinuousPathIntroduction -bool true 2>/dev/null || true
  xcrun simctl install "$udid" "$SIM_APP"

  for entry in $IOS_SCREENS; do
    screen="${entry%%:*}"
    [ -n "$ONLY" ] && [ "$screen" != "$ONLY" ] && continue
    appearance="${entry##*:}"
    xcrun simctl ui "$udid" appearance "$appearance"
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    # A simulator that has only just booted reports ready before its home
    # screen can open an app ("the system shell probably crashed"), so the
    # launch is retried instead of failing the whole run.
    local launched=""
    for _ in 1 2 3 4 5 6; do
      if xcrun simctl launch "$udid" "$BUNDLE_ID" -ScreenshotDemo 1 -ScreenshotScreen "$screen" >/dev/null 2>&1; then
        launched=1; break
      fi
      sleep 5
    done
    if [ -z "$launched" ]; then
      echo "ERROR: could not launch the app for '$screen' on $device" >&2
      exit 1
    fi
    sleep 10
    local out="$RAW/${name}_${screen}.png"
    xcrun simctl io "$udid" screenshot ${display:+--display="$display"} "$out" >/dev/null 2>&1
    if python3 -c "
import sys; from PIL import Image
sys.exit(0 if Image.open('$out').convert('L').getextrema()[1] > 0 else 1)"; then
      echo "    captured ${name}_${screen}.png"
    else
      echo "ERROR: ${name}_${screen}.png is black; is the $device open?" >&2
      exit 1
    fi
  done

  xcrun simctl ui "$udid" appearance light
  xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
}

case "$WHAT" in
  all|ios|iphone|duo|ipad)
    echo "==> Building for iOS Simulator"
    xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -configuration Debug \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath build/DerivedData -quiet build
    SIM_APP=build/DerivedData/Build/Products/Debug-iphonesimulator/Chapterize.app
    ;;
esac
case "$WHAT" in all|ios|iphone) capture_sim iphone "$IPHONE_DEVICE" ;; esac
case "$WHAT" in all|ios|ipad) capture_sim ipad "$IPAD_DEVICE" ;; esac
# The Duo is opt-in: no Duo set ships yet, and the pose has to be opened by
# hand in Device Hub first.
case "$WHAT" in duo) capture_sim duo "$DUO_DEVICE" 3 ;; esac

if [ "$WHAT" = "all" ] || [ "$WHAT" = "mac" ]; then
  echo "==> Building for macOS"
  xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet build
  MAC_APP=build/DerivedData/Build/Products/Debug/Chapterize.app
  # The sandboxed app can only write inside its own container
  MAC_SHOT_DIR="$HOME/Library/Containers/$BUNDLE_ID/Data/Library/Application Support/ChapterPod/Screenshots"

  for entry in $MAC_SCREENS; do
    screen="${entry%%:*}"
    [ -n "$ONLY" ] && [ "$screen" != "$ONLY" ] && continue
    appearance="${entry##*:}"
    name="mac_${screen}.png"
    containerFile="$MAC_SHOT_DIR/$name"
    rm -f "$containerFile"
    echo "==> Capturing $name ($appearance)"
    "$MAC_APP/Contents/MacOS/Chapterize" -ScreenshotDemo 1 -ScreenshotScreen "$screen" \
      -ScreenshotAppearance "$appearance" \
      -ScreenshotOutput "$name" &
    pid=$!
    for _ in $(seq 1 30); do
      [ -f "$containerFile" ] && break
      sleep 1
    done
    wait "$pid" 2>/dev/null || true
    if [ ! -f "$containerFile" ]; then
      echo "ERROR: macOS capture failed for '$screen'" >&2
      exit 1
    fi
    cp "$containerFile" "$RAW/$name"
  done
fi

echo "==> Raw captures complete: $RAW"
