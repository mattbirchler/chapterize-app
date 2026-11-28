# Waveform Visualization Design

## Overview

Remove subtitles from video export entirely. Replace with a real-time audio waveform visualization (rounded pillars style) that responds to the volume of the audio, rendered full-width on the right panel of the video frame.

## Part 1: Remove Subtitles from Video Export

Remove all subtitle-related code from the video export pipeline. Subtitles remain in the app for SRT export and transcript features — only video export references are removed.

### Changes

- **`VideoConfiguration`**: Remove `includeSubtitles` property. Update `default` static.
- **`VideoExportView`**: Remove subtitles toggle from settings section. Remove subtitle-related preview mockup code (`subtitleLabel`). Stop passing subtitles to `VideoPreviewMockup`.
- **`VideoPreviewMockup`**: Remove `subtitles` parameter and `subtitleLabel` view.
- **`VideoFrameRenderer`**: Remove `subtitles` init parameter, `drawSubtitleInline`, `activeSubtitle`. Remove subtitle measurement/drawing from `drawRightPanel`.
- **`VideoExportService`**: Remove `subtitles` parameter from `export()`.
- **`AppState`**: Stop passing `generatedSubtitles` to `VideoExportService.export()`.

### Not removed

- `Subtitle` model — used by SRT/VTT export and transcript features
- `SRTGenerationService`, `SRTDownloadButton`, transcript views — unrelated to video export

## Part 2: Audio Waveform Visualization

### Style

Rounded pillars: ~16 wide bars with 4pt corner radius, rising from the bottom of the waveform area. Bars use the user's chosen accent color with a vertical gradient (full accent at base, slightly lighter at top via reduced opacity or lighter tint).

### Placement

Full width of the right panel, positioned between the chapter list (or title if no chapters) and the progress bar. Occupies approximately 60pt height (scaled by resolution).

### Data Pipeline

**New file: `AudioLevelExtractor.swift`**

A service that pre-analyzes an audio file and returns per-frame RMS volume levels.

- Input: audio file URL, target sample rate (frames per second, e.g. 30)
- Process: Use `AVAssetReader` with Linear PCM output settings. Read sample buffers, compute RMS amplitude for each frame-sized window (1/fps seconds of audio = sampleRate/fps samples per window).
- Output: `[Float]` array where each element is the RMS level (0.0–1.0, normalized) for one video frame.
- Called once before rendering begins. The array length equals the total frame count.

### Rendering

**In `VideoFrameRenderer`:**

- New init parameter: `audioLevels: [Float]`
- New method `drawWaveform(in:currentTime:)`:
  - Computes which frame index corresponds to `currentTime`
  - Draws 16 rounded-rect bars across the waveform area width
  - Each bar's height is driven by nearby audio level samples (each bar samples a slightly different offset from the current frame to create organic variation — e.g., bar `i` reads from `frameIndex + i - 8`)
  - Minimum bar height: 4pt (never fully disappears during silence)
  - Maximum bar height: full waveform area height
  - Bar color: accent color with vertical gradient
  - Bars have 3pt spacing between them

**In `drawRightPanel`:**

- Replace subtitle measurement/drawing with waveform measurement/drawing
- Waveform area is included in the vertical centering calculation

### Integration

**In `VideoExportService`:**

- Before starting the render loop, call `AudioLevelExtractor.extract(from: audioSourceURL, fps: 30)` to get the levels array
- Pass the levels array to `VideoFrameRenderer` init

### Preview Mockup

**In `VideoPreviewMockup` (VideoExportView):**

- Replace the subtitle view with a static waveform preview: 16 rounded bars at fixed heights that suggest the feature without animation
- Uses the accent color from config

## Out of Scope

- Subtitle model or SRT features
- Changes to audio encoding or export format
- Frequency-based visualization (only volume/RMS)
