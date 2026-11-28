# Now Playing Card

**Date:** 2026-07-17
**Status:** Approved

## Goal

Replace the utilitarian `PlayerControlsView` bar with a floating Now Playing
card that is genuinely pleasant to use: a waveform scrubber with precise
seeking, chapter-aware navigation, and playback speed control, presented as a
glass card floating above the editor content.

## Placement

- A new `NowPlayingCard` view replaces `PlayerControlsView` on both platforms.
- The card is attached via `safeAreaInset(edge: .bottom)` at the
  `EpisodeEditorView` level, outside the wide layout's `HStack`, so it:
  - spans the full editor width in both the compact and 50-50 layouts,
  - does not move or resize when a transcript column appears,
  - never covers content (lists scroll to a stop above it).
- Visual treatment: rounded rectangle, `.regularMaterial` background, subtle
  shadow, padding on all sides so it reads as floating.
- Shown only when an episode is loaded.
- `PlayerControlsView` is removed from `editorStack` (the stack becomes
  header, content, add-chapter row). `iPhonePlaybackButtonsView` is deleted;
  the card is the single player surface on all platforms.

## Card contents

Main row:
- Transport cluster: previous chapter, skip back 15s, play/pause, skip
  forward 30s, next chapter. Play/pause is the largest control and animates
  its symbol swap (`contentTransition(.symbolEffect(.replace))`).
- Elapsed time (monospaced), waveform scrubber (flexible width), remaining
  time (monospaced).
- Playback speed menu: 0.75x, 1x, 1.25x, 1.5x, 1.75x, 2x; the label shows the
  current value (e.g. "1.5x").
- Add-chapter-at-playhead button (keeps the existing `chapterOffset`
  reaction-time compensation and `pendingChapterTime` flow).

Footer line:
- Current chapter shown as a `Menu` labeled "<Chapter title> · <n> of <total>"
  whose items are all chapters; selecting one seeks to that chapter.
- Hidden when there are no chapters.

Existing keyboard shortcuts keep working: Space (play/pause), Command+]
(+30s), Command+[ (-15s), Command+M (add chapter at playhead).

## Waveform scrubber

New `WaveformScrubberView`:
- Renders a `[Float]` level array as vertical bars in a `Canvas`. Bars behind
  the playhead are tinted with the accent color; bars ahead are secondary
  gray.
- Chapter boundaries are drawn as taller, slim markers over the bars.
- Interactions:
  - Tap/click seeks directly to the tapped position (absolute seeking; the
    old bar only supported relative dragging).
  - Dragging scrubs absolutely; the playhead follows the pointer.
  - On release within a small distance (a few points) of a chapter boundary,
    the position snaps to that boundary.
  - macOS: hovering shows a tooltip with the time and, when available, the
    chapter title under the cursor.
- Disabled when duration is zero.
- While levels are unavailable (still computing, or file still converting) it
  renders the current flat capsule style as a placeholder; the waveform fades
  in when ready.

## Waveform data pipeline

- `DocumentState` gains `@Published var waveformLevels: [Float]?`.
- After an audio file finishes loading (or after background conversion
  completes), `DocumentState` runs `AudioLevelExtractor.extract(from:fps:)`
  at 1 fps off the main actor, then downsamples to a fixed bar count
  (target 300 bars) by bucketing maxima.
- The downsampled array is cached as `waveform.json` in the document's UUID
  working directory and restored with the session, so extraction runs once
  per file.
- The downsampling function is a pure, unit-testable helper.

## Playback speed

- `AudioPlayerService` gains a published `playbackRate: Float` (default 1.0),
  persisted globally via `@AppStorage`-backed storage so it survives
  launches and applies across documents.
- Applied when `play()` is called and immediately when changed during
  playback (setting `AVPlayer.rate`).
- iOS Now Playing info reports the current rate.

## Edge cases

- No chapters: chapter-skip buttons disabled (as today), chapter menu and
  boundary markers absent.
- Zero duration: scrubber disabled.
- Converting document: placeholder scrubber until conversion completes, then
  levels compute and the waveform appears.
- Document switching: the card reflects the selected document; the existing
  audio reload flow already handles loading the right file, and
  `waveformLevels` comes from the selected `DocumentState`.

## Testing

- Unit tests: waveform downsampling/bucketing helper; snap-to-chapter
  resolution logic (given a release position, chapter list, and snap
  threshold, returns the snapped time).
- Build verification on macOS and iOS from the command line; manual
  interaction testing in Xcode by the user.

## Not changing

- `AudioPlayerService` transport logic (play/pause/seek/skip methods).
- `AudioLevelExtractor` (reused as-is; downsampling happens in the caller).
- Add-chapter flow, chapter offset setting, session persistence beyond the
  new waveform cache file.
- Video export and transcript clip export.
