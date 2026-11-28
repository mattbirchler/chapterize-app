#!/bin/sh
# Build phase "Embed ffmpeg (macOS)" for both Mac app targets (ChapterPod and
# ChapterizeDirect). Embeds the bundled ffmpeg/ffprobe into the macOS app. The
# sandboxed app cannot read /opt/homebrew, so Enhance Audio needs its own copies.
if [ "$PLATFORM_NAME" != "macosx" ]; then exit 0; fi
SRC="$SRCROOT/Vendor/ffmpeg"
if [ ! -x "$SRC/ffmpeg" ] || [ ! -x "$SRC/ffprobe" ]; then
  echo "warning: Vendor/ffmpeg binaries missing. Run scripts/build_ffmpeg.sh to enable Enhance Audio."
  exit 0
fi
# A release must ship the LGPL build, never a GPL one.
if [ "$CONFIGURATION" = "Release" ] && "$SRC/ffmpeg" -hide_banner -version | grep -q -e "--enable-gpl" -e "--enable-nonfree"; then
  echo "error: Vendor/ffmpeg is a GPL build. Run scripts/build_ffmpeg.sh before a release build."
  exit 1
fi
DEST="$CODESIGNING_FOLDER_PATH/Contents/MacOS"
mkdir -p "$DEST"
cp -f "$SRC/ffmpeg" "$SRC/ffprobe" "$DEST/"
if [ -n "$EXPANDED_CODE_SIGN_IDENTITY" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime --entitlements "$SRC/inherit.entitlements" "$DEST/ffmpeg" "$DEST/ffprobe"
fi
