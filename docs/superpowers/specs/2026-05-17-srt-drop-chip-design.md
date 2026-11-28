# SRT Drop Chip — Design

**Date:** 2026-05-17
**Status:** Approved
**Scope:** Replace the full-window SRT drop overlay in `EpisodeEditorView` with a small, drag-activated chip in the bottom-right corner.

## Problem

`EpisodeEditorView` currently registers `.onDrop(of: [.fileURL])` on the entire editor and renders a full-window `srtDropOverlay` whenever a file is dragged into the window. This causes two issues:

1. **UX:** The overlay obscures the whole document during any drag, even when the user is dragging a chapter image to a chapter row.
2. **Lag:** `.fileURL` matches every dragged file, including images. The root SRT drop target and the per-row `.onDrop(of: [.image])` on `ChapterRowView` / `EpisodeHeaderView` both activate for the same drag, fight over `isTargeted` state, and re-render the full-screen overlay on every hover transition.

## Goals

- SRT/VTT drops remain discoverable and easy.
- Chapter image drops on chapter rows and the episode artwork are uncontested — no parent drop target interferes.
- No full-window overlay; the chapter list stays visible during drag.

## Non-goals

- Replacing or changing the existing "Import Transcript from SRT" menu item or `fileImporter`.
- Changing the underlying `AppState.importSRTFile(from:)` logic.
- Changing image-drop behavior on chapter rows / artwork.

## Design

### Behavior

- The existing `srtDropOverlay` is removed entirely.
- `EpisodeEditorView` keeps a root-level `.onDrop(of: [.fileURL])` whose sole purpose is to drive an `@State var isFileDragActive: Bool` via its `isTargeted` binding. Its drop handler returns `false` — it never consumes a drop.
- Because the root drop is non-consuming, child drop targets (chapter row images, artwork) continue to take precedence and no longer compete with the editor-level target.
- When `isFileDragActive` becomes `true`, a compact chip slides in from the bottom-right corner of the editor. When it becomes `false`, the chip slides out.

### The chip

- ~220×72 pt rounded rect, `.regularMaterial` background, subtle shadow.
- `captions.bubble` SF Symbol + two-line label: **"Drop SRT or VTT"** / "to import transcript".
- Owns its *own* `.onDrop(of: [.fileURL])`. The handler:
  - Loads the dropped item as a file URL.
  - Filters by `pathExtension.lowercased() ∈ {"srt", "vtt"}`.
  - Calls `appState.importSRTFile(from:)` on a match.
  - Silently rejects non-matching files (no error toast — the chip's label already states what it accepts).
- When a drag hovers the chip itself, it scales to 1.05 and applies an accent-color tint to confirm it's a valid target.
- Positioned via `.overlay(alignment: .bottomTrailing)` with `.padding(20)` so it floats over the chapter list without clipping.
- Transition: `.move(edge: .trailing).combined(with: .opacity)`, animated with `.easeInOut(duration: 0.2)`.

### Platform behavior

- **macOS:** As described above.
- **iPadOS:** Same as macOS — external file drags from the Files app trigger the chip identically.
- **iPhone (compact width):** Position adjusts to bottom-center with a slightly smaller width to avoid overlapping playback controls. Drag-in from other apps is rare but supported.

### Why this fixes the lag

The root `.onDrop` returning `false` means SwiftUI does not route the drop through the editor-level target. Child drop targets (`ChapterRowView`, `EpisodeHeaderView`) become uncontested for image drops — no dueling `isTargeted` updates, and no full-screen overlay re-rendering on every hover event.

## Implementation Notes

### Files changed

- `ChapterPod/Views/EpisodeEditorView.swift`
  - Remove `srtDropOverlay` view and its `.overlay { if isSRTDropTargeted ... }` modifier.
  - Rename `@State private var isSRTDropTargeted = false` to `@State private var isFileDragActive = false` (the binding now reflects "any file is being dragged" rather than the SRT-specific overlay state).
  - Change the root `.onDrop(of: [.fileURL], isTargeted: $isFileDragActive) { _ in false }` — non-consuming.
  - Add new `@ViewBuilder private var srtDropChip: some View` containing the chip layout, its own `.onDrop` with extension filtering, and the hover-scale effect.
  - Add `.overlay(alignment: .bottomTrailing) { if isFileDragActive { srtDropChip.transition(...) } }`.
  - Move the extension-filtering logic that was in `handleSRTDrop(providers:)` into the chip's drop handler. Keep `handleSRTFileImport(result:)` unchanged for the `fileImporter` path.

### Out of scope

- No changes to `AppState`, `ID3Service`, or any service.
- No changes to image-drop handling in `ChapterRowView.swift` or `EpisodeHeaderView.swift`.
- No new entitlements or Info.plist changes.

## Testing

- **Manual:** On macOS, drag a `.srt` file from Finder → chip appears in bottom-right, drop on chip imports transcript. Drag an image to a chapter row → chip appears, but dropping on the row attaches the image (chip rejects if dropped on it). Drag a random `.txt` → chip appears, drop on chip is rejected silently.
- **Verify:** No visible lag during image drags onto chapter rows. The chapter list remains visible and interactive throughout any drag.
- **iPad:** Repeat the macOS scenarios from Files app.
- **iPhone:** Drag an SRT from Files via the multitasking dock; confirm chip position avoids playback controls.

No new unit tests — the change is purely view-layer drop wiring; existing `SRTParsingTests` and `AppState` SRT import logic are unaffected.
