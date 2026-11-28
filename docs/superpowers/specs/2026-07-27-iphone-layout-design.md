# iPhone Layout Design

**Date:** 2026-07-27
**Status:** Approved by Matt (mockups: Option C plus fixes 1 and 2)

## Goal

Make Chapterize feel first-class on iPhone. Three changes, all gated to the
compact horizontal size class so iPad and Mac render exactly what they do
today:

1. Stop auto-opening a document or show when the split view is collapsed.
2. Move Settings from the episode editor toolbar to the Studio list toolbar.
3. Rebuild the episode editor for phone-sized screens (mockup "Option C"):
   dense read-only chapter rows with an edit sheet, a collapsed mini player,
   a compact header, and a quick-add bar that never opens the keyboard by
   itself.

## 1. Lists first: no auto-select when collapsed

Today Studio restores the last selected document at launch
(`AppState.restoreTabState`) and the Shows sidebar auto-selects the first
show in `onAppear` (`DashboardSidebar`). In a collapsed `NavigationSplitView`
any non-nil selection pushes the detail screen, so on iPhone the app opens
things nobody asked for.

Behavior (compact width only):

- At launch, after session restore, `ContentView` clears
  `appState.selectedDocumentID` so Studio lands on the document list. Tab
  state still saves and restores the selection for regular-width layouts.
- `DashboardSidebar.onAppear` skips the first-show auto-select.
- Switching modes with the `ModeSwitcher` clears the destination mode's
  selection (`selectedDocumentID` for Studio, `dashboard.selectedShowID` for
  Shows), so each switch lands on the list.
- Regular width (iPad, Mac, iPhone Max landscape) keeps today's behavior,
  including the Dashboard drop-to-import flow that selects the new document
  and switches to Studio. The rule keys off `horizontalSizeClass ==
  .compact`, not the device.

## 2. Settings moves to the Studio list

- `DocumentListView` gains a Settings toolbar button (gear, before the add
  button). iOS presents `SettingsView` as a sheet from there; macOS opens the
  existing settings window. The Command+comma shortcut moves with it.
- The gear `ToolbarItem` is removed from `EpisodeEditorView` on all
  platforms, leaving three items: chapters menu, transcript, export.
- The editor keeps its private `showSettingsSheet` state: the export button
  still opens Settings when the free-tier export limit is hit.
- The Shows sidebar is unchanged.

## 3. Compact episode editor ("Option C")

All of this applies only when `horizontalSizeClass == .compact`. The regular
width editor (side-by-side layout, inline-editable rows, full player card,
current header) is untouched.

### Compact header

One tight block instead of the tall hero: 36pt artwork (tap, drop, and
context menu behavior unchanged, including Save as Show) beside the editable
show name and episode title fields with tight spacing. The
duration/chapter-count caption row is dropped. The artwork-tinted gradient
stays but shorter.

### Dense chapter rows + edit sheet

- `ChapterListView` switches on size class: compact gets a new dense row,
  regular keeps `ChapterRowView`.
- Dense row: monospaced timestamp (tappable: seek and play from there), title
  text, a small artwork thumbnail when the chapter has art, and a chevron.
  Standard list height, swipe-to-delete kept.
- Tapping the row opens a chapter edit sheet (medium detent, keyboard pushes
  it up): time field with minus/plus 1 second steppers, title field, link
  field, artwork row (tap to choose, option to remove), and a Delete Chapter
  button. All edits flow through the existing `appState.updateChapter` /
  `deleteChapter` / `setChapterImage` calls, so sync and session saves work
  unchanged.

### Player

- The full `NowPlayingCard` (scrubber, transport, speed, chapter menu) shows
  at all times on compact. (A collapsed mini bar was built first; Matt cut it
  after testing: with the rest of the layout optimized the full card earns
  its space.)
- While the keyboard is visible the player hides entirely (iOS keyboard
  frame notifications drive a `keyboardVisible` state in
  `EpisodeEditorView`), so typing keeps chapters on screen.

### Quick-add bar

- `AddChapterView` stays pinned above the player/keyboard, unchanged
  visually, with one behavior change: on compact it no longer auto-focuses
  the title field on appear, so the keyboard only appears when the user taps
  a field. macOS and regular-width iPad keep the auto-focus.
- Add-at-playhead keeps its current flow: prefills the time, clears the
  title, focuses the title field (which brings up the keyboard and hides the
  player).
- On compact, adding a chapter (Add button or return key) dismisses the
  keyboard so the list comes back; wide layouts keep focus for rapid
  sequential entry.
- On compact, focusing the quick-add time field selects its whole value so a
  new time can be typed straight over it.

### What this yields

Browsing: roughly 12 chapters visible on an iPhone Max (vs ~4 today, 1.5
with the self-opened keyboard). Typing: about 6 chapters remain visible.

## Out of scope

- Any iPad or macOS layout change.
- Transcript view changes (it already has compact handling).
- Persisting player expansion state.
- Reordering chapters by drag (list stays sorted by time).

## Testing

- Existing unit tests must stay green (`ChapterPodTests`, iPhone simulator
  destination).
- UI behavior is verified by building both platforms with `xcodebuild` and
  Matt's manual pass on device.
- No new unit-testable logic is introduced (all changes are view-layer);
  where a helper is extracted (e.g. time nudge formatting) it reuses
  `TimeFormatter`, which is already tested.
