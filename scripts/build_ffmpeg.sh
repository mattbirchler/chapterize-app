#!/bin/sh
# Builds the ffmpeg and ffprobe that get embedded in the macOS app (see the
# "Embed ffmpeg (macOS)" build phase) from FFmpeg's own source, configured
# LGPL: no --enable-gpl, no --enable-nonfree, no external libraries. This is
# the build to ship. The binaries are gitignored; run this once on a fresh
# checkout (it takes a few minutes).
#
# Only what Enhance Audio uses is compiled in: audio decoders and demuxers
# for the files Chapterize opens, the arnndn / speechnorm / loudnorm filters,
# and PCM WAV output (the app encodes the MP3 itself with LAME). That also
# takes each binary from about 65 MB to a few MB.
#
# LGPL obligations when distributing: say that the app uses FFmpeg under the
# LGPL v2.1, and make this exact source and configuration available. The
# version and configure line below are that record; keep them in the repo.
set -eu

VERSION=8.1.3
SHA_URL="https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"

cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="${FFMPEG_BUILD_DIR:-$ROOT/build/ffmpeg-src}"
mkdir -p "$WORK" Vendor/ffmpeg
cd "$WORK"

if [ ! -d "ffmpeg-$VERSION" ]; then
  echo "Fetching FFmpeg $VERSION source..."
  curl -fsSL -o "ffmpeg-$VERSION.tar.xz" "$SHA_URL"
  tar -xf "ffmpeg-$VERSION.tar.xz"
fi
cd "ffmpeg-$VERSION"

MIN_MACOS=14.0
./configure \
  --arch=arm64 --cc=clang \
  --extra-cflags="-mmacosx-version-min=$MIN_MACOS" \
  --extra-ldflags="-mmacosx-version-min=$MIN_MACOS" \
  --extra-version=chapterize-lgpl \
  --disable-shared --enable-static \
  --disable-doc --disable-debug --disable-ffplay \
  --disable-network --disable-autodetect \
  --disable-everything \
  --enable-protocol=file,pipe \
  --enable-demuxer=mp3,wav,aiff,mov,flac,aac,caf \
  --enable-decoder=mp3,mp3float,aac,aac_latm,alac,flac,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_u8,pcm_s8 \
  --enable-parser=mpegaudio,aac,flac \
  --enable-muxer=wav,null \
  --enable-encoder=pcm_s16le,pcm_s24le \
  --enable-filter=arnndn,speechnorm,loudnorm,aresample,aformat,anull,volume

make -j"$(sysctl -n hw.ncpu)" ffmpeg ffprobe
cp -f ffmpeg ffprobe "$ROOT/Vendor/ffmpeg/"

cd "$ROOT/Vendor/ffmpeg"
./ffmpeg -hide_banner -version | head -3
if ./ffmpeg -hide_banner -version | grep -q -e "--enable-gpl" -e "--enable-nonfree"; then
  echo "ERROR: this build is not LGPL" >&2
  exit 1
fi
./ffmpeg -hide_banner -L 2>/dev/null | head -2
echo "Done. LGPL binaries in Vendor/ffmpeg/."
