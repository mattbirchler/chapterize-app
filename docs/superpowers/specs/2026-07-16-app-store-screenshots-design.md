# App Store Screenshots Pipeline — Design

**Date:** 2026-07-16
**Goal:** Replace the plain App Store screenshots with framed, marketing-quality screenshots for iPhone, iPad, and Mac, generated repeatably from the command line via a `fastlane screenshots` lane.

## What the screenshots must communicate

1. **Hero feature:** transcript-based chapter adding (tap a transcript line to drop a chapter there).
2. **Universal:** Chapterize is the best chapter editor available across iPhone, iPad, and Mac.
3. General editing: the chapter editor with built-in player, and YouTube-style text import.

## Screenshot set (per platform, in store order)

| # | Screen | Headline |
|---|--------|----------|
| 1 | Transcript view with chapter pills | "Turn your transcript into chapters" |
| 2 | Composite of iPhone + iPad + Mac frames | "Made for iPhone, iPad, and Mac" |
| 3 | Chapter editor (header, player, chapter list) | "Chapters, minus the busywork" |
| 4 | Import-from-text sheet with parsed preview | "Paste chapters from anywhere" |

Target resolutions: iPhone 6.9" 1320x2868 (iPhone 17 Pro Max sim), iPad 13" 2064x2752 (iPad Pro 13-inch M5 sim), Mac 2880x1800.

## Architecture

**Approach chosen:** a Debug-only in-app "screenshot demo mode" plus a simctl-driven capture script, wrapped in a fastlane lane. (Alternatives considered: fastlane `snapshot` with UI tests — rejected because seeding realistic app state through XCUITest is fragile, SnapshotHelper adds target churn, and `snapshot` cannot capture macOS at all; hand-taking screenshots in Xcode — rejected, not repeatable.)

### 1. Demo mode (app code, Debug builds only)

- `ScreenshotDemo.swift`: activated by `-ScreenshotDemo` launch argument. In Release builds all hooks compile to inert stubs and the demo resources are excluded via `EXCLUDED_SOURCE_FILE_NAMES`.
- Seeds a session before `AppState` restores: a bundled ~41-minute demo MP3, fictional show artwork, 8 chapters, and a full transcript (subtitles.json), written to a **separate working-copy root** (`WorkingCopy-Screenshots`) so a demo run never touches real user sessions on the Mac.
- `-ScreenshotScreen chapters|transcript|import` picks the visible screen: initial editor view mode, or auto-presenting the text import sheet (prefilled programmatically, not from clipboard, to avoid the iOS paste permission alert).
- `-ScreenshotOutput <path>` (macOS only): the app resizes its window to 1280x800, waits for the UI to settle, renders its own window to a PNG (no Screen Recording permission needed), and terminates.
- Tips and the toolbar onboarding sheet are suppressed in demo mode.

### 2. Capture (`scripts/capture_screenshots.sh`)

- iOS/iPadOS: build once for the simulator, then per device (iPhone 17 Pro Max, iPad Pro 13-inch (M5)): boot, force light appearance, override status bar to 9:41/full battery, install, launch per screen with demo args, `simctl io screenshot`.
- macOS: build Debug, launch per screen with `-ScreenshotOutput`; the app writes its own window capture.
- Raw output: `fastlane/screenshots/raw/`.

### 3. Frame + compose (`scripts/compose_screenshots.py`)

- Device bezels via the `frames` CLI (Apple Frames assets).
- Pillow composes final canvases at exact App Store sizes: gradient background, headline + subheadline in SF Pro, framed device below. The "universal" slide arranges all three framed devices on one canvas.
- Final output: `fastlane/screenshots/final/{iphone,ipad,mac}/`.

### 4. Fastlane

- New `screenshots` lane runs capture then compose. No upload; `deliver` can be added later once the set is approved.

## Demo content (fictional, store-safe)

- Show: "The Weekly Stack", episode "142: Our Favorite Podcast Setups", ~41:27 long.
- 8 chapters (Intro 0:00, Follow-up 1:58, New mics 6:41, Favorite setups 13:26, Apps we can't record without 24:12, Listener questions 31:05, Picks of the week 37:48, Outro 40:21).
- Transcript segments crafted so chapter pills are visible in the first screenful.
- Artwork generated once with Pillow (gradient + waveform motif), bundled as a Debug resource.

## Error handling / verification

- Capture script fails loudly per step (set -euo pipefail); the compositor validates input sizes before composing.
- Every final image is visually inspected before being declared done.
- Copy rules: no em dashes anywhere in marketing text.
