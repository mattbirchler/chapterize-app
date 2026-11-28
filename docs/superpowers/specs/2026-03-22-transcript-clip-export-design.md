# Transcript Clip Video Export — Design Spec

## Overview

Allow users to select individual transcript segments and export them as a short MP4 video clip. The video uses a full-width transcript-focused layout with karaoke-style highlighting — all selected segments are visible, with the currently active segment highlighted as playback progresses.

## User Journey

1. User opens the transcript view (`TranscriptChapterView`) with a generated transcript loaded.
2. User taps a toolbar button ("Export Clip") which presents `TranscriptClipExportView` as a modal sheet.
3. The sheet shows a scrollable list of all transcript segments with checkboxes for multi-select.
4. A live preview mockup at the top updates to reflect the selected segments in the karaoke layout.
5. User configures appearance settings (color scheme, resolution, accent color) — same controls as the existing video export.
6. User taps "Export Clip":
   - The time window is determined: first selected segment's `startTime` → last selected segment's `endTime`.
   - Audio is trimmed from the source MP3 for that window.
   - Frames are rendered at 15fps with parallel batch rendering.
   - All selected segments are visible in every frame; the active one is highlighted.
7. On export completion:
   - **macOS:** File save dialog (`fileExporter`).
   - **iOS:** Share sheet (`ShareLink`).

## Video Frame Layout (Layout B — Full-Width Transcript)

The frame is divided into three vertical zones:

### Top Bar (~10% of frame height)
- Small artwork thumbnail (rounded square), left-aligned.
- Show name (small, secondary color) and episode title (bold, primary color) to the right of the artwork.
- Compact — just enough to brand the clip.

### Center Zone (~70% of frame height)
- All selected segments rendered as text blocks, vertically stacked.
- Karaoke highlighting based on current playback time:
  - **Past segments** (segment fully played): secondary/dimmed text color.
  - **Active segment** (currently playing): accent color text, bold weight, subtle accent-colored highlight background.
  - **Upcoming segments** (not yet started): muted/tertiary text color.
- **Between-segment hold:** If `currentTime` falls between one segment's `endTime` and the next selected segment's `startTime`, the previous segment remains highlighted. There is always something visually active on screen.
- **Overflow scrolling:** If total text height exceeds the center zone, a vertical offset is applied to keep the active segment vertically centered, clamped so content doesn't scroll past top or bottom edges.

### Bottom Bar (~20% of frame height)
- Waveform visualization: 16 bars with gradient fill, same as existing video export.
- Progress bar: track + filled portion based on elapsed time within the clip.
- Time labels: elapsed time (left) and remaining time as countdown (right).

## Architecture

### New Files

#### `Services/TranscriptClipExportService.swift`
Modeled after `VideoExportService`. Responsibilities:
- AVAssetWriter setup (H.264 video + AAC audio) — same as existing.
- AVAssetReader with `timeRange` set to `CMTimeRange(start: firstSegmentStart, end: lastSegmentEnd)` for audio trimming.
- Presentation times offset so the clip starts at 0:00 regardless of where the segments fall in the full episode.
- Parallel batch frame rendering using a concurrent DispatchQueue (batch size = active processor count), same pattern as the existing video export.
- Pre-extracts audio levels via `AudioLevelExtractor` for the clip's time range only.
- Progress callback for UI updates.

#### `Services/TranscriptClipRenderer.swift`
Modeled after `VideoFrameRenderer`. Responsibilities:
- Renders Layout B frames using Core Graphics + Core Text.
- Takes: selected subtitles, episode metadata (title, show name, artwork), `VideoConfiguration`, audio levels, and `clipStartTime` (offset for time math).
- Pre-caches artwork CGImage, fonts, and static attributed strings in `init`.
- Frame rendering is a pure function of `currentTime` — safe for parallel execution.
- Implements karaoke highlight logic:
  1. Find the active segment: last selected subtitle whose `startTime - clipStartTime <= currentTime`.
  2. If `currentTime` exceeds the active segment's adjusted `endTime` but is before the next selected segment's adjusted `startTime`, hold the current segment as active.
  3. Assign colors: past = secondary, active = accent + highlight bg, upcoming = tertiary.
- Implements vertical scroll offset when segments overflow the center zone.

#### `Views/TranscriptClipExportView.swift`
Modal sheet presented from `TranscriptChapterView`. Contains:
- **Segment selector:** Scrollable list of all transcript segments with checkboxes. Each row shows timestamp + text. Selected rows get a visual indicator.
- **Live preview mockup:** A SwiftUI view (not Core Graphics) showing an approximation of the video layout with the currently selected segments. Updates as selection changes.
- **Settings controls:** Color scheme picker (light/dark), resolution picker (720p/1080p), accent color picker. Reuses `VideoConfiguration` model as-is.
- **Action section:** Export button with progress indicator, cancel/close link. Same state machine pattern as `VideoExportView` (idle → exporting → completed/failed).
- **Platform-specific sharing:**
  - macOS: `.fileExporter` with `MP4Document`, same pattern as existing.
  - iOS: `ShareLink` with the exported file URL.

### Modified Files

#### `Views/TranscriptChapterView.swift`
- Add a toolbar button (e.g., "Export Clip" with a `film.stack` or similar SF Symbol) to the `transcriptHeader`.
- Button presents `TranscriptClipExportView` as a sheet.
- Only visible when `appState.generatedSubtitles` is non-empty.

#### `AppState.swift`
Add clip export state management parallel to existing video export:
- `@Published var clipExportState: ClipExportState` (idle/exporting/completed(URL)/failed(String))
- `@Published var clipExportProgress: Double`
- `func startClipExport(subtitles: [Subtitle], config: VideoConfiguration)`
- `func cancelClipExport()`
- `func resetClipExport()`

### Unchanged Files
- `VideoConfiguration.swift` — reused as-is for color scheme, resolution, accent color.
- `VideoExportService.swift` — untouched, fully independent.
- `VideoFrameRenderer.swift` — untouched, fully independent.
- `AudioLevelExtractor.swift` — reused as-is. The clip export service passes the clip's time range worth of audio, or extracts levels for the full file and slices the relevant range.

## Rendering Details

### Time Offset Math
The clip's internal clock starts at 0. Given `clipStartTime = firstSelectedSubtitle.startTime`:
- Frame time `t` maps to source time `clipStartTime + t`.
- A subtitle is "active" when `subtitle.startTime - clipStartTime <= t`.
- The clip's total duration = `lastSelectedSubtitle.endTime - clipStartTime`.

### Audio Trimming
`AVAssetReader.timeRange` is set to `CMTimeRange(start: CMTime for clipStartTime, end: CMTime for lastEndTime)`. The writer session starts at `.zero`. Presentation times for both video and audio are offset by `-clipStartTime`.

### Frame Rate
15 fps, consistent with the updated full video export.

### Parallel Rendering
Same batch pattern as `VideoExportService`: concurrent DispatchQueue, `DispatchGroup`, batch size = `ProcessInfo.processInfo.activeProcessorCount`. Each `renderFrame(at:)` call is a pure function with its own pixel buffer and CGContext.

## Scope Exclusions
- No word-level highlighting — highlighting is per-segment, not per-word.
- No crossfade/transition effects between segments.
- No audio stitching — continuous audio from first to last selected segment.
- No speaker labels or diarization display.
