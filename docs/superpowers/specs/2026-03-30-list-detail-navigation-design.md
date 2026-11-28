# List/Detail Navigation Design

**Date:** 2026-03-30
**Replaces:** Tab bar UI from multi-document feature

## Overview

Replace the browser-style tab bar with a standard `NavigationSplitView` list/detail pattern. Sidebar shows the document list on wide layouts (iPad, Mac), collapses to push navigation on compact layouts (iPhone).

## Navigation Structure

`ContentView` becomes a `NavigationSplitView`:
- **Sidebar:** `DocumentListView` — list of open documents
- **Detail:** `EpisodeEditorView` (if selected document has an episode) or `DropZoneView` (if no episode or nothing selected)

`NavigationSplitView` handles adaptive behavior natively: side-by-side on iPad/Mac, push navigation on iPhone.

## Sidebar: DocumentListView

### Layout

- Standard `List` with selection binding to `appState.selectedDocumentID`
- **Toolbar:** "Open File" button (plus icon) in the top-right of the sidebar toolbar
- **Drag-and-drop:** The list accepts file drops for importing audio files (moved from deleted TabBarView)

### Document Row (DocumentRowView)

Each row displays:
- **Artwork thumbnail:** ~40pt square, rounded corners. Falls back to a generic audio icon if no artwork is available.
- **Episode title:** Uses episode title if set, filename if no title, or "New Document" if empty.
- **Subtitle:** Chapter count and duration (e.g. "12 chapters · 1h 23m").
- **Unsaved indicator:** Small accent-colored dot when the document has unsaved changes.

### Closing Documents

- **iOS:** Swipe-to-delete gesture
- **Both platforms:** Context menu with "Close" option

## Detail Area

- Shows `EpisodeEditorView` when the selected document has a loaded episode
- Shows `DropZoneView` when the selected document is empty or when no document is selected (fresh launch / all closed)

## Menu Commands & Keyboard Shortcuts (macOS)

### TabMenuCommands (renamed labels)

| Action | Shortcut | Change |
|--------|----------|--------|
| New Document | Cmd+T | Label change from "New Tab" |
| Close Document | Cmd+W | Label change from "Close Tab" |
| Show Next Document | Ctrl+Tab | Label change from "Show Next Tab" |
| Show Previous Document | Ctrl+Shift+Tab | Label change from "Show Previous Tab" |

### Unchanged Commands

- File menu: Open File (Cmd+O), Export (Cmd+E), etc.
- Chapter menu: all shortcuts unchanged
- Playback menu: all shortcuts unchanged
- Edit menu: all shortcuts unchanged

## AppState Changes

None. The underlying data model is unchanged:
- `documents: [DocumentState]` — stays as-is
- `selectedDocumentID: UUID?` — stays as-is
- `addEmptyDocument()`, `closeDocument()`, `selectDocument()` — unchanged
- Session persistence (`tabs.json`) — unchanged

This is purely a view-layer change.

## Files Deleted

- `Views/TabBarView.swift` — tab bar UI and `TabItemView` struct removed entirely

## Files Created

- `Views/DocumentListView.swift` — sidebar view containing the document list, toolbar button, and drop support
- `Views/DocumentRowView.swift` — individual row view for each document in the sidebar list

## Files Modified

- `ContentView.swift` — replace `VStack` + `TabBarView` + conditional content with `NavigationSplitView`
- `ChapterPodApp.swift` — rename `TabMenuCommands` labels from "Tab" to "Document"
