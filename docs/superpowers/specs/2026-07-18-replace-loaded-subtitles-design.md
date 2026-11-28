# Replace loaded subtitles via drag — design

## Goal

Let users drag in an SRT/VTT file to replace the subtitles even when a
transcript is already loaded. Dropping swaps the existing subtitles for the new
file's, immediately, with no confirmation.

## Background

The model already supports the swap: `DocumentState.importSRTFile(from:)`
cancels any in-progress transcription and assigns `generatedSubtitles` from the
dropped file wholesale. The only thing preventing a replace today is a view
gate: the floating `SRTDropChip` is enabled only when no transcript is on
screen (`isEnabled: !isTranscriptVisible` in `EpisodeEditorView`), so once a
transcript shows there is no drop target for a new file.

## Changes

All changes are view-level; `importSRTFile` is unchanged.

1. **Re-enable the drop chip whenever an episode is loaded.**
   In `EpisodeEditorView`, change the `SRTDropChipOverlay` gate from
   `isEnabled: !isTranscriptVisible` to `isEnabled: appState.currentEpisode != nil`.
   The chip still only appears while a file is being dragged over the editor;
   this just stops suppressing it once a transcript exists. Works for both the
   Mac/iPad side-by-side layout and the iPhone transcript tab (same gate).

2. **Reflect replace vs import in the chip copy.**
   Thread a `hasExistingTranscript: Bool` through `SRTDropChipOverlay` into
   `SRTDropChip`. The chip's secondary line reads:
   - `to import transcript` when there is no transcript yet (current text).
   - `to replace transcript` when subtitles are already loaded.
   `EpisodeEditorView` passes `hasExistingTranscript: !appState.generatedSubtitles.isEmpty`.

## Non-goals

- No change to `importSRTFile` or the "Import Transcript from SRT" toolbar
  menu item (both already replace).
- No confirmation dialog before replacing.

## Testing

View-level change (chip visibility + label), verified by a manual build and
drag: with a transcript loaded, drag a new SRT/VTT over the editor, confirm the
chip appears reading "to replace transcript", drop it, and confirm the
transcript pane updates to the new file's contents. The replace path itself is
already exercised by existing import behavior.
