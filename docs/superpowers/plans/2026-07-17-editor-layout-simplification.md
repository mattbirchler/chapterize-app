# Editor Layout Simplification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the wide transcript layout (transcript main column + 340pt side panel) with a 50-50 split whose left half is identical to the no-transcript layout, and remove episode number / season / description end to end.

**Architecture:** SwiftUI multiplatform app (iOS/macOS 26). `EpisodeEditorView` owns the layout switch; the shared left-column stack is extracted into a parameterized `editorStack` builder used by both the wide and compact paths. Metadata removal touches the `Episode` model, `AppState`/`DocumentState` forwarding + session persistence, `ID3Service` read/write, and two views.

**Tech Stack:** SwiftUI, OutcastID3, swift-testing. Xcode project uses filesystem-synchronized groups, so deleting a `.swift` file from disk removes it from the build with no pbxproj edit.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-17-editor-layout-simplification-design.md`
- No em dashes in any user-facing text.
- Task ordering is chosen so every commit compiles: layout/UI consumers of the metadata fields are removed before the fields themselves.
- Build verification: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build` (and an iOS Simulator build at the end).
- ID3 export must PASS THROUGH existing TRCK/TPOS/TDES frames untouched (they come out of the skip-on-rewrite list; the app no longer writes its own).

---

### Task 1: 50-50 wide layout, delete ChapterSidePanel, ChapterListView empty state

**Files:**
- Modify: `ChapterPod/Views/EpisodeEditorView.swift:60-107` (body layout), `:463-478` (contentArea)
- Modify: `ChapterPod/Views/ChapterListView.swift`
- Delete: `ChapterPod/Views/ChapterSidePanel.swift`

**Interfaces:**
- Consumes: existing `EpisodeHeaderView(episode:)`, `PlayerControlsView()`, `ChapterListView()`, `AddChapterView()`, `TranscriptChapterView()`, `iPhonePlaybackButtonsView()`.
- Produces: private `editorStack(episode:content:)` in `EpisodeEditorView`; `ChapterListView` gains a built-in empty state. `EpisodeDetailsPanel` and `ChapterSidePanel` cease to exist (Task 2/3 must not reference them).

- [ ] **Step 1: Replace the wide layout and extract the shared stack in `EpisodeEditorView`**

Replace the `if let episode = appState.currentEpisode { ... }` block in `body` (lines 60-107) with:

```swift
                if let episode = appState.currentEpisode {
                    if useSideBySideLayout && shouldShowViewModePicker {
                        // Wide layout with a transcript: the normal editor
                        // stack keeps the left half and the transcript gets
                        // the right half, so nothing moves when a transcript
                        // arrives
                        HStack(spacing: 0) {
                            editorStack(episode: episode) {
                                ChapterListView()
                            }
                            .frame(maxWidth: .infinity)

                            Divider()

                            TranscriptChapterView()
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        editorStack(episode: episode) {
                            contentArea
                        }
                    }
                }
```

Then add the shared builder next to `contentArea` (after the `shouldHideHeaderForTranscript` property):

```swift
    /// The standard editor stack: header and player on top, scrolling chapter
    /// content in the middle, add-chapter row pinned at the bottom. Used as
    /// the whole editor in compact layouts and as the left column in the
    /// side-by-side layout, so both render identically.
    @ViewBuilder
    private func editorStack(episode: Episode, @ViewBuilder content: () -> some View) -> some View {
        // Hide header on iPhone when viewing transcript to save vertical space
        if !shouldHideHeaderForTranscript {
            EpisodeHeaderView(episode: episode)
                .padding()

            PlayerControlsView()

            Divider()
        }

        content()

        Divider()

        #if os(iOS)
        // Large playback controls pinned near the keyboard for easy thumb access
        iPhonePlaybackButtonsView()
        #endif

        AddChapterView()
            #if os(iOS)
            .padding(.horizontal)
            .padding(.vertical, horizontalSizeClass == .compact ? 8 : 16)
            #else
            .padding()
            #endif
    }
```

`contentArea`, `viewModePicker`, `useSideBySideLayout`, `shouldShowViewModePicker`, `isTranscriptVisible`, and `shouldHideHeaderForTranscript` are unchanged.

- [ ] **Step 2: Move the empty state into `ChapterListView`**

Replace the whole `body` of `ChapterPod/Views/ChapterListView.swift` with:

```swift
    var body: some View {
        if let episode = appState.currentEpisode {
            if episode.chapters.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(episode.chapters) { chapter in
                        ChapterRowView(
                            chapter: chapter,
                            onUpdate: { updated in
                                appState.updateChapter(updated)
                            },
                            onDelete: {
                                appState.deleteChapter(chapter)
                            },
                            onImageDrop: { imageData in
                                appState.setChapterImage(chapter, imageData: imageData)
                            },
                            onSeek: { time in
                                audioPlayer.seekAndPlay(to: time)
                            }
                        )
                    }
                    .onDelete { offsets in
                        appState.deleteChapters(at: offsets)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()

            Image(systemName: "list.bullet.indent")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text("No Chapters")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            Text("Add a chapter manually below, paste chapters from text, or add one from a transcript.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
```

- [ ] **Step 3: Delete the side panel**

```bash
rm ChapterPod/Views/ChapterSidePanel.swift
```

- [ ] **Step 4: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED (no remaining references to `ChapterSidePanel` or `EpisodeDetailsPanel`).

- [ ] **Step 5: Commit**

```bash
git add -A ChapterPod/Views
git commit -m "Split wide transcript layout 50-50 with the standard editor stack on the left"
```

### Task 2: Remove the metadata UI (info button + sheet)

**Files:**
- Modify: `ChapterPod/Views/EpisodeHeaderView.swift`
- Delete: `ChapterPod/Views/EpisodeMetadataView.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces: `EpisodeHeaderView(episode:)` no longer has a `showsMetadataButton` parameter (its only non-default caller died with `ChapterSidePanel` in Task 1). `EpisodeMetadataView` ceases to exist. `AppState.updateEpisodeMetadata` becomes unused (removed in Task 3).

- [ ] **Step 1: Strip the metadata button from `EpisodeHeaderView`**

Remove these, leaving the duration and chapter-count labels as the whole stats row:
- the `var showsMetadataButton: Bool = true` property
- the `@State private var showMetadataSheet = false` property
- the `if showsMetadataButton { Button { ... } }` block inside the stats `HStack`
- the `.sheet(isPresented: $showMetadataSheet) { EpisodeMetadataView(...) }` modifier
- the `metadataSummary` computed property

- [ ] **Step 2: Delete the sheet**

```bash
rm ChapterPod/Views/EpisodeMetadataView.swift
```

- [ ] **Step 3: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add -A ChapterPod/Views
git commit -m "Remove episode details button and sheet"
```

### Task 3: Remove the fields from model, state, session, and ID3

**Files:**
- Modify: `ChapterPod/Models/Episode.swift`
- Modify: `ChapterPod/AppState.swift:465-471`
- Modify: `ChapterPod/DocumentState.swift:192-200,204-229,254-261`
- Modify: `ChapterPod/Services/ID3Service.swift`
- Delete: `ChapterPodTests/ID3ServiceTests.swift`

**Interfaces:**
- Consumes: Task 1 and 2 having removed every view-layer reference.
- Produces: `Episode` without the three fields; no `updateEpisodeMetadata` anywhere; `ID3Service` without `parseTrackNumber`.

- [ ] **Step 1: `Episode.swift`**

Remove `episodeNumber`, `seasonNumber`, `episodeDescription` properties, their initializer parameters, and the three `self.x = x` assignments.

- [ ] **Step 2: `AppState.swift`**

Delete the whole `updateEpisodeMetadata(episodeNumber:seasonNumber:episodeDescription:)` method (lines 465-471).

- [ ] **Step 3: `DocumentState.swift`**

- Delete `updateEpisodeMetadata` (lines 192-200).
- `SessionData`: remove `episodeNumber`, `seasonNumber`, `episodeDescription` vars. Old `session.json` files with those keys still decode; `JSONDecoder` ignores unknown keys.
- `saveSession`: remove the three `session.x = ep.x` lines.
- `restoreSession`: remove the three `ep.x = session.x` lines.

- [ ] **Step 4: `ID3Service.swift`**

- `readEpisode`: remove the three local vars, the `.track` / `.partOfASet` / `.podcastDescription` cases from the string-frame switch (they fall to `default: break`), and the three arguments from the returned `Episode(...)`.
- Delete `parseTrackNumber` (unused after this).
- `writeEpisode`: in the preserve loop, shrink the skip condition to only `.title` and `.albumTitle`:

```swift
                // Skip frames we rewrite from the Episode model below
                if let stringFrame = frame as? OutcastID3.Frame.StringFrame,
                   (stringFrame.type == .title || stringFrame.type == .albumTitle) {
                    continue
                }
```

- `writeEpisode`: delete the three blocks that append TRCK (`.track`), TPOS (`.partOfASet`), and TDES (`.podcastDescription`) frames. Net effect: existing frames of those types pass through untouched.

- [ ] **Step 5: Delete `ID3ServiceTests.swift`**

Every test in the file exercises removed code (`parseTrackNumber` and the three `Episode` fields), so the file goes away rather than being repurposed; there is no MP3 fixture infrastructure to write a meaningful pass-through test against, and building one is out of scope.

```bash
rm ChapterPodTests/ID3ServiceTests.swift
```

- [ ] **Step 6: Verify no stragglers, then build**

Run: `grep -rn "episodeNumber\|seasonNumber\|episodeDescription\|updateEpisodeMetadata\|parseTrackNumber" ChapterPod ChapterPodTests`
Expected: no matches.

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 7: Commit**

```bash
git add -A ChapterPod ChapterPodTests
git commit -m "Remove episode number, season, and description fields"
```

### Task 4: Full verification

**Files:** none new.

- [ ] **Step 1: Run the test suite (macOS)**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test`
Expected: TEST SUCCEEDED. If any `AppState`/`DocumentState` test still references removed symbols, fix by deleting that assertion or test (they can only be testing removed behavior).

- [ ] **Step 2: iOS build**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Commit any test fixes**

Only if Step 1 required changes:

```bash
git add -A ChapterPodTests
git commit -m "Update tests for removed episode metadata fields"
```
