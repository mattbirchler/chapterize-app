# Editor Layout Simplification: 50-50 Split and Metadata Removal

**Date:** 2026-07-17
**Status:** Approved

## Goal

Make the wide (macOS / regular-width iPad) editor layout stop rearranging itself
when a transcript arrives. Today, importing or generating a transcript switches
the editor into a layout where the transcript becomes the main column and
chapters/details are pushed into a 340pt side panel with a segmented switcher.
The new layout keeps the normal editor stack intact on the left half and shows
the transcript on the right half.

As part of this, the episode number, season number, and episode description
fields are removed from the app entirely (they may return in the future).

## Part 1: Remove episode number, season, and description

Remove the three fields end to end:

- **`Episode` model** (`Models/Episode.swift`): drop `episodeNumber`,
  `seasonNumber`, and `episodeDescription` properties and their initializer
  parameters.
- **Views**:
  - Delete `Views/EpisodeMetadataView.swift` (the "Episode Details" sheet).
  - `Views/EpisodeHeaderView.swift`: remove the info button, the
    `metadataSummary` computed property, the `showsMetadataButton` flag, the
    `showMetadataSheet` state, and the metadata sheet presentation. The stats
    row keeps duration and chapter count.
  - Delete `EpisodeDetailsPanel` (lives in `Views/ChapterSidePanel.swift`,
    which Part 2 deletes wholesale).
- **State**:
  - `AppState.updateEpisodeMetadata(...)` and
    `DocumentState.updateEpisodeMetadata(...)`: delete.
  - `DocumentState` session persistence (`SessionData`): remove the three
    fields from the struct, from save, and from restore. Existing
    `session.json` files that still contain those keys decode fine because
    `JSONDecoder` ignores unknown keys; the values are simply dropped.
- **`Services/ID3Service.swift`**:
  - `readEpisode`: stop parsing TRCK (track), TPOS (part of set), and TDES
    (podcast description) into the model.
  - `writeEpisode`: stop writing those three frames, and remove `.track`,
    `.partOfASet`, and `.podcastDescription` from the skip-on-rewrite list.
    Net effect: files that already carry those tags keep them untouched on
    export (pass-through), instead of the app rewriting or stripping them.
    No data loss for files tagged elsewhere.
- **Tests**: update `ChapterPodTests/ID3ServiceTests.swift`. Any test that
  asserted round-tripping of the three fields through the model is removed or
  repurposed to assert pass-through preservation of existing TRCK/TPOS/TDES
  frames.

## Part 2: 50-50 wide layout

### Current behavior (removed)

`EpisodeEditorView` wide-with-transcript layout: transcript is the main column
with `PlayerControlsView` docked at its bottom; `ChapterSidePanel` (340pt,
Chapters/Details segmented switcher) sits on the right.

### New behavior

When `useSideBySideLayout && shouldShowViewModePicker` (unchanged conditions,
same 700pt threshold):

```
┌─────────────────────────┬─────────────────────────┐
│ EpisodeHeaderView       │                         │
│ PlayerControlsView      │                         │
│ ─────────────────────── │   TranscriptChapterView │
│ ChapterListView         │                         │
│   (scrolls)             │                         │
│ ─────────────────────── │                         │
│ AddChapterView          │                         │
└─────────────────────────┴─────────────────────────┘
          50%                        50%
```

- The left column is the exact same stack as the no-transcript layout. Extract
  that stack into a private subview of `EpisodeEditorView` (header + player +
  divider + chapter list + divider + add-chapter row) used by both code paths,
  so the left half renders identically whether or not a transcript exists.
- The two columns are a fixed 50-50 split (`frame(maxWidth: .infinity)` on
  each side of an `HStack` with a `Divider` between). Not user-resizable.
- The Chapters/Transcript segmented picker does not appear in the side-by-side
  layout (both are always visible). Compact layouts keep the picker and are
  otherwise unchanged.
- Delete `Views/ChapterSidePanel.swift` entirely (including
  `EpisodeDetailsPanel`, per Part 1).
- Move the side panel's "No Chapters" empty state into `ChapterListView`, so
  an empty chapter list shows guidance in every layout instead of a blank
  list. Wording is generalized so it reads correctly with or without a
  transcript on screen.

### Not changing

- Compact/iPhone layouts, including the transcript header-hiding behavior.
- The 700pt `sideBySideMinWidth` threshold and the width-measurement logic.
- `TranscriptChapterView`, `PlayerControlsView`, `AddChapterView` internals.
- Auto-switching `viewMode` behaviors (magic chapters completion, first
  transcript arrival); they only matter in compact layouts and stay as-is.

## Testing

- Update `ID3ServiceTests` as described in Part 1.
- Existing `AppState`/`DocumentState` tests that touch
  `updateEpisodeMetadata` or session metadata fields are updated or removed.
- Layout changes are verified by building both platforms from the command line
  and by manual runs in Xcode (per project convention).
