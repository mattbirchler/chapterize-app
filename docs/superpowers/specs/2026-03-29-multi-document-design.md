# Multi-Document Architecture Design

ChapterPod currently supports one episode at a time. This design adds tabbed multi-document editing so users can work on multiple episodes simultaneously.

## Decisions

- **Navigation**: Tabbed interface (not sidebar or multi-window)
- **New file behavior**: Smart — replaces empty/drop-zone tabs, opens new tab if current tab has an episode
- **Persistence**: All open tabs restored on app launch
- **Operations**: Per-tab independent export, transcription, and playback state
- **Tab limit**: None — users manage their own open documents
- **Architecture**: Document-per-State (new `DocumentState` class, thin `AppState` coordinator)

## Data Model

### New: `DocumentState`

`@MainActor ObservableObject` that owns everything for one open episode. Extracted from `AppState`.

**Properties:**
- `id: UUID` — stable identifier, also used as working directory name
- `episode: Episode?` — the loaded episode with chapters
- `originalFileName: String?` — display name for the tab
- `hasUnsavedChanges: Bool`
- `isLoading: Bool`
- `isConverting: Bool`, `conversionProgress: Double`
- `isExporting: Bool`, `exportProgress: Double`
- `isTranscribing: Bool`, `generatedSubtitles: [Subtitle]?`
- `isMagicChaptersLoading: Bool`
- `playbackPosition: TimeInterval`
- `workingDirectory: URL` — `WorkingCopy/<uuid>/`

**Methods** (moved from AppState):
- `loadAudioFile(from: URL)` — copy/convert to working directory, read ID3 tags
- `addChapter()`, `updateChapter()`, `deleteChapter()`, `reorderChapters()`, `setChapterImage()`, `removeChapterImage()`
- `setEpisodeTitle()`, `setEpisodeArtwork()`
- `importChaptersFromText()`, `importSRT()`
- `startVideoExport()`, `startClipExport()`
- `saveSession()`, `restoreSession()` — scoped to own working directory
- `generateMagicChapters()`

### Slimmed-down `AppState`

Coordinator for the document collection and global state.

**Properties:**
- `documents: [DocumentState]` — ordered array (defines tab order)
- `selectedDocumentID: UUID?`
- `selectedDocument: DocumentState?` — computed from `documents` + `selectedDocumentID`
- `showProfiles: [ShowProfile]` — shared across all documents
- Purchase/settings state (stays global)

**Methods:**
- `addDocument(from: URL)` — creates `DocumentState`, appends to `documents`, selects it. If current tab is empty drop-zone, replaces it instead.
- `addEmptyDocument()` — creates a `DocumentState` with no episode (shows drop zone), appends and selects it
- `closeDocument(id: UUID)` — removes from `documents`, cleans up working directory. If closing selected tab, selects the nearest neighbor. If last tab closed, creates a new empty document.
- `selectDocument(id: UUID)` — sets `selectedDocumentID`, pauses audio on previous tab
- `restoreAllSessions()` — reads `tabs.json`, creates `DocumentState` per entry, each restores from its own directory
- `saveTabState()` — writes `tabs.json` with tab order and selected ID
- `moveDocument(from:to:)` — reorder tabs (future: drag support)

### Working Directory Structure

```
Application Support/ChapterPod/WorkingCopy/
├── tabs.json                    ← tab order + selected tab ID
├── <uuid1>/
│   ├── current.mp3
│   ├── session.json
│   └── subtitles.json
├── <uuid2>/
│   ├── current.mp3
│   ├── session.json
│   └── subtitles.json
└── ...
```

**`tabs.json` format:**
```json
{
  "tabOrder": ["uuid1", "uuid2", "uuid3"],
  "selectedTabID": "uuid2"
}
```

**`session.json` format** — unchanged from today, scoped per document:
```json
{
  "originalFileName": "Episode 42.mp3",
  "chapters": [...],
  "hasUnsavedChanges": false,
  "playbackPosition": 123.4,
  "showName": "My Podcast",
  "artworkBase64": "..."
}
```

### Migration

On first launch after update, if `WorkingCopy/current.mp3` exists but `tabs.json` does not:
1. Generate a new UUID
2. Create `WorkingCopy/<uuid>/`
3. Move `current.mp3`, `session.json`, and `subtitles.json` into it
4. Write `tabs.json` with that single UUID as the only tab and selected tab

## View Hierarchy

```
ChapterPodApp
└── ContentView
    ├── TabBarView (new)
    │   ├── ForEach appState.documents
    │   │   └── TabItemView
    │   │       ├── Episode filename (truncated)
    │   │       ├── Unsaved-changes dot indicator
    │   │       └── Close button (macOS) / swipe-to-close (iOS)
    │   └── + Button (add new tab)
    └── Tab content area
        ├── DropZoneView (if selectedDocument.episode == nil)
        └── EpisodeEditorView (if selectedDocument.episode != nil)
```

### TabBarView

- **macOS**: Traditional tab chrome — tabs with close (✕) buttons, + button at end.
- **iOS**: Horizontally scrollable pill-shaped tabs. Close via swipe or long-press context menu. + button at end.
- Both platforms: selected tab is visually highlighted, unsaved changes shown with a blue dot.

### View Wiring Changes

Views that currently use `appState.currentEpisode` switch to receiving a `DocumentState`:

- `EpisodeEditorView` takes `documentState: DocumentState` (or gets it from environment)
- `EpisodeHeaderView`, `ChapterListView`, `ChapterRowView`, `AddChapterView`, `PlayerControlsView` — all receive `DocumentState`
- `TranscriptChapterView`, `VideoExportView`, `TranscriptClipExportView` — receive `DocumentState`
- `TextChapterImportView`, `ExportSummaryView` — receive `DocumentState`
- `DropZoneView` — receives `AppState` (to call `addDocument` or replace current tab)

**Approach**: Inject `DocumentState` as an `@EnvironmentObject` alongside `AppState`. Views that need per-document state use `DocumentState`; views that need global state use `AppState`.

## Audio Playback

Only one document plays audio at a time. When the user switches tabs:
1. `AppState.selectDocument()` pauses the previous document's audio
2. The newly selected document's `PlayerControlsView` reflects its own playback position
3. Playback does not auto-resume on tab switch — user manually resumes

`AudioPlayerService` remains a shared singleton but `DocumentState` tracks its own `playbackPosition`. When a tab becomes active, the player loads that document's audio file and seeks to the stored position.

## Keyboard Shortcuts

- **Cmd+W**: Close current tab
- **Cmd+T**: New empty tab (shows drop zone)
- **Cmd+O**: Open file (into new tab or replace empty tab, using smart behavior)
- **Ctrl+Tab / Ctrl+Shift+Tab**: Next/previous tab
- Existing shortcuts (Cmd+I, Cmd+E, Cmd+Return) operate on the selected tab's document

## Service Layer

No changes to service APIs. Services are already stateless — they accept `Episode` or URL parameters and return results. The only change is the call site: `DocumentState` calls them instead of `AppState`.

Affected services (caller change only):
- `ID3Service` — read/write episode
- `TextChapterService` — parse chapters
- `JSONChapterService` — parse chapters
- `AudioConversionService` — convert audio formats
- `VideoExportService` — export video
- `TranscriptClipExportService` — export clips
- `SRTGenerationService` — transcribe audio
- `GeminiChapterService` — generate chapters via AI

`ShowProfileService` stays called from `AppState` (profiles are global).

## Error Handling

- Per-document errors stay scoped to their `DocumentState` (existing `errorMessage` property)
- A failed operation on one tab does not affect other tabs
- If a working directory is corrupted on restore, that tab shows an error state; other tabs restore normally

## Scope Boundaries

**In scope:**
- `DocumentState` extraction from `AppState`
- Tab bar UI (macOS + iOS)
- Per-document working directories
- Tab persistence and restoration
- Session migration from single-document format
- Keyboard shortcuts for tab management

**Out of scope:**
- Recent documents list
- Drag-and-drop tab reordering (can add later)
- Tab pinning or grouping
- Cross-document operations (e.g., copy chapters between episodes)
