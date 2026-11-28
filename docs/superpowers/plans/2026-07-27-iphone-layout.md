# iPhone Layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Chapterize usable on iPhone: no auto-opened screens, Settings on the Studio list, and a compact episode editor (dense rows + edit sheet + mini player + tamed keyboard).

**Architecture:** All changes are SwiftUI view-layer, gated on `horizontalSizeClass == .compact` so iPad and Mac render exactly what they do today. No model, service, or sync changes; chapter edits flow through the existing `AppState` mutation methods.

**Tech Stack:** SwiftUI, iOS 26 / macOS 26 targets, existing `AppState`/`AudioPlayerService` environment objects.

## Global Constraints

- Every behavior change is gated to `horizontalSizeClass == .compact` (spec: "iPad and Mac render exactly what they do today"). macOS builds must compile without the iOS-only code.
- Never use em dashes in any user-facing text.
- New Swift files under `ChapterPod/` are auto-added by Xcode synchronized folders; never edit `project.pbxproj`.
- Verify each task with: iOS simulator build, and at the end macOS build + unit tests. Commands:
  - `xcodebuild build -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -quiet`
  - `xcodebuild build -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -quiet`
  - `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:ChapterPodTests -quiet`
- Never run ChapterPodUITests (known-broken `testExample`).
- Commit after each task with a descriptive message.

---

### Task 1: No auto-select when the split view is collapsed

**Files:**
- Modify: `ChapterPod/ContentView.swift`
- Modify: `ChapterPod/Views/Dashboard/DashboardView.swift` (DashboardSidebar)

**Interfaces:**
- Consumes: `appState.selectedDocumentID: UUID?`, `DashboardModel.selectedShowID: Show.ID?`, `@AppStorage("appMode") mode`.
- Produces: nothing new; behavior only.

- [ ] **Step 1: ContentView clears selection at launch and on mode switch (compact only)**

Add to `ContentView`'s properties:

```swift
#if os(iOS)
@Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

/// Collapsed split view: any non-nil selection pushes the detail screen,
/// so on compact width nothing is ever selected automatically.
private var isCollapsed: Bool {
    #if os(iOS)
    return horizontalSizeClass == .compact
    #else
    return false
    #endif
}
```

Attach to the `NavigationSplitView` (after the existing `.alert` modifiers):

```swift
.onAppear {
    if isCollapsed {
        appState.selectedDocumentID = nil
    }
}
.onChange(of: mode) { _, newMode in
    guard isCollapsed else { return }
    switch newMode {
    case .studio:
        appState.selectedDocumentID = nil
    case .dashboard:
        dashboard.selectedShowID = nil
    }
}
```

- [ ] **Step 2: DashboardSidebar skips first-show auto-select on compact**

Add to `DashboardSidebar` properties:

```swift
#if os(iOS)
@Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
```

Replace the existing `.onAppear` auto-select:

```swift
.onAppear {
    #if os(iOS)
    if horizontalSizeClass == .compact { return }
    #endif
    if model.selectedShowID == nil {
        model.selectedShowID = showStore.shows.first?.id
    }
}
```

- [ ] **Step 3: Build for iOS simulator**

Run the iOS build command from Global Constraints. Expected: succeeds.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/ContentView.swift ChapterPod/Views/Dashboard/DashboardView.swift
git commit -m "Land on the list instead of auto-opening a document or show on iPhone"
```

---

### Task 2: Settings moves to the Studio list toolbar

**Files:**
- Modify: `ChapterPod/Views/DocumentListView.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift:219-231` (remove the gear ToolbarItem)

**Interfaces:**
- Consumes: `SettingsView` (needs `purchaseManager`, `appState`, `appState.syncService` environment objects), macOS `openWindow(id: "settings")`.
- Produces: Settings entry point on the Studio list on all platforms.

- [ ] **Step 1: Add the Settings button to DocumentListView**

Add properties:

```swift
@EnvironmentObject private var purchaseManager: PurchaseManager
@State private var showSettingsSheet = false
#if os(macOS)
@Environment(\.openWindow) private var openWindow
#endif
```

In the existing `.toolbar`, add a Settings item BEFORE the plus item so the gear sits next to it:

```swift
ToolbarItem(placement: .primaryAction) {
    Button {
        #if os(macOS)
        openWindow(id: "settings")
        #else
        showSettingsSheet = true
        #endif
    } label: {
        Label("Settings", systemImage: "gear")
    }
    .keyboardShortcut(",", modifiers: .command)
}
```

After `.onDrop(...)` add the sheet (iOS only):

```swift
#if os(iOS)
.sheet(isPresented: $showSettingsSheet) {
    SettingsView()
        .environmentObject(purchaseManager)
        .environmentObject(appState)
        .environmentObject(appState.syncService)
}
#endif
```

- [ ] **Step 2: Remove the gear from the editor toolbar**

In `EpisodeEditorView`, delete the first `ToolbarItem` (the one whose button opens settings and carries `.keyboardShortcut(",", modifiers: .command)`). Keep the `showSettingsSheet` state and its `.sheet` because the export button still opens Settings when the free-tier limit is hit.

- [ ] **Step 3: Build for iOS simulator**

Run the iOS build command. Expected: succeeds.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/DocumentListView.swift ChapterPod/Views/EpisodeEditorView.swift
git commit -m "Move Settings from the editor toolbar to the Studio list"
```

---

### Task 3: Compact episode header

**Files:**
- Modify: `ChapterPod/Views/EpisodeHeaderView.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (header padding in `editorStack`)

**Interfaces:**
- Consumes: `horizontalSizeClass`; existing artwork tap/drop/context-menu and title/show-name commit logic (unchanged).
- Produces: a shorter header on compact; Task 4 and 5 assume the vertical budget it frees.

- [ ] **Step 1: Size-class-aware sizing in EpisodeHeaderView**

Add:

```swift
#if os(iOS)
@Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

private var isCompact: Bool {
    #if os(iOS)
    return horizontalSizeClass == .compact
    #else
    return false
    #endif
}
```

Replace the fixed `artworkSize`/`artworkCornerRadius` constants with computed properties:

```swift
private var artworkSize: CGFloat {
    #if os(iOS)
    return isCompact ? 36 : 40
    #else
    return 80
    #endif
}
private var artworkCornerRadius: CGFloat {
    #if os(iOS)
    return 6
    #else
    return 8
    #endif
}
```

In the info `VStack`, reduce spacing on compact (`VStack(alignment: .leading, spacing: isCompact ? 1 : 4)`) and wrap the duration/chapter-count caption `HStack` in `if !isCompact { ... }` so it disappears on compact.

- [ ] **Step 2: Tighter header padding on compact in editorStack**

In `EpisodeEditorView.editorStack`, change `EpisodeHeaderView(episode:)`'s `.padding()` to:

```swift
#if os(iOS)
.padding(.horizontal)
.padding(.vertical, horizontalSizeClass == .compact ? 8 : 16)
#else
.padding()
#endif
```

- [ ] **Step 3: Build for iOS simulator**

Run the iOS build command. Expected: succeeds.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/EpisodeHeaderView.swift ChapterPod/Views/EpisodeEditorView.swift
git commit -m "Shrink the episode header on iPhone"
```

---

### Task 4: Mini player, keyboard hiding, and quick-add focus

**Files:**
- Modify: `ChapterPod/Views/NowPlayingCard.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (keyboard state around the `safeAreaInset`)
- Modify: `ChapterPod/Views/AddChapterView.swift` (auto-focus gate)

**Interfaces:**
- Consumes: `audioPlayer.currentTime/duration/isPlaying`, existing `addChapterButton` (pendingChapterTime flow).
- Produces: collapsed-by-default mini player on compact; `NowPlayingCard` hidden while the keyboard is up on compact.

- [ ] **Step 1: Collapsed mini layout in NowPlayingCard**

Add `@State private var isExpanded = false` to `NowPlayingCard`. Replace the `useCompactLayout` branch of `body`'s `VStack` content:

```swift
if useCompactLayout {
    if isExpanded {
        scrubberRow
        HStack(spacing: 16) {
            artworkThumb
            transportCluster
            Spacer()
            speedMenu
            addChapterButton
            collapseButton
        }
        chapterMenu
    } else {
        miniRow
    }
} else {
    HStack(spacing: 16) {
        artworkThumb
        transportCluster
        scrubberRow
        speedMenu
        addChapterButton
    }
    chapterMenu
}
```

Note the `chapterMenu` moves inside the branches (it stays for regular and expanded-compact, and is absent in the mini row).

Add the new pieces:

```swift
/// Fraction of the episode played, safe against zero duration.
private var playbackFraction: Double {
    guard audioPlayer.duration > 0 else { return 0 }
    return min(1, max(0, audioPlayer.currentTime / audioPlayer.duration))
}

private var miniRow: some View {
    HStack(spacing: 12) {
        artworkThumb

        Button {
            audioPlayer.togglePlayPause()
        } label: {
            Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)

        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(documentTint)
                    .frame(width: proxy.size.width * playbackFraction)
            }
        }
        .frame(height: 4)

        Text(TimeFormatter.string(from: audioPlayer.currentTime))
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)

        addChapterButton
    }
    .contentShape(Rectangle())
    .onTapGesture {
        withAnimation(.snappy) { isExpanded = true }
    }
}

private var collapseButton: some View {
    Button {
        withAnimation(.snappy) { isExpanded = false }
    } label: {
        Image(systemName: "chevron.down")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
    .buttonStyle(.plain)
    .help("Collapse player")
}
```

Also reduce the card's vertical padding when collapsed: change `.padding(.vertical, 12)` to `.padding(.vertical, useCompactLayout && !isExpanded ? 8 : 12)`.

- [ ] **Step 2: Hide the player while the keyboard is up (compact only)**

In `EpisodeEditorView` add `@State private var keyboardVisible = false`. Change the `safeAreaInset`:

```swift
.safeAreaInset(edge: .bottom) {
    if appState.currentEpisode != nil && !keyboardVisible {
        NowPlayingCard()
    }
}
```

After the existing `.onReceive(playbackSaveTimer)` add (inside the existing `#if os(macOS)` guard's counterpart; place this OUTSIDE the macOS-only block, wrapped in its own `#if os(iOS)`):

```swift
#if os(iOS)
.onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
    if horizontalSizeClass == .compact {
        keyboardVisible = true
    }
}
.onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
    keyboardVisible = false
}
#endif
```

- [ ] **Step 3: Stop auto-focusing the quick-add title on compact**

In `AddChapterView` add:

```swift
#if os(iOS)
@Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

/// The keyboard should never open itself on iPhone; wide layouts keep the
/// convenience focus.
private var shouldAutoFocus: Bool {
    #if os(iOS)
    return horizontalSizeClass != .compact
    #else
    return true
    #endif
}
```

Change `.onAppear`:

```swift
.onAppear {
    // Keep the keyboard out of App Store screenshots
    if !ScreenshotDemo.isActive && shouldAutoFocus {
        focusedField = .title
    }
}
```

The `pendingChapterTime` handler keeps focusing the title field: add-at-playhead should still raise the keyboard.

- [ ] **Step 4: Build for iOS simulator**

Run the iOS build command. Expected: succeeds.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Views/NowPlayingCard.swift ChapterPod/Views/EpisodeEditorView.swift ChapterPod/Views/AddChapterView.swift
git commit -m "Collapse the player to a mini bar on iPhone and tame the keyboard"
```

---

### Task 5: Dense chapter rows and the edit sheet

**Files:**
- Create: `ChapterPod/Views/CompactChapterRow.swift` (row + `ChapterEditSheet`)
- Modify: `ChapterPod/Views/ChapterListView.swift` (size-class switch, sheet presentation)

**Interfaces:**
- Consumes: `Chapter` (Identifiable), `appState.updateChapter(_:)`, `appState.deleteChapter(_:)`, `appState.setChapterImage(_:imageData:)`, `audioPlayer.seekAndPlay(to:)`, `TimeFormatter`.
- Produces: `CompactChapterRow(chapter:onSeek:onEdit:)` and `ChapterEditSheet(chapter:)`.

- [ ] **Step 1: Create CompactChapterRow.swift**

```swift
//
//  CompactChapterRow.swift
//  ChapterPod
//
//  iPhone-only chapter presentation: a dense read-only row that opens a
//  sheet for editing, so the list never fights the keyboard.
//

import SwiftUI
import UniformTypeIdentifiers

struct CompactChapterRow: View {
    let chapter: Chapter
    let onSeek: (TimeInterval) -> Void
    let onEdit: () -> Void

    @Environment(\.documentTint) private var documentTint

    var body: some View {
        HStack(spacing: 10) {
            Button {
                onSeek(chapter.startTime)
            } label: {
                Text(TimeFormatter.string(from: chapter.startTime))
                    .font(.system(.subheadline, design: .monospaced))
                    .fontWeight(.medium)
                    .foregroundStyle(documentTint)
            }
            .buttonStyle(.plain)

            Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                .font(.body)
                .lineLimit(1)
                .foregroundStyle(chapter.title.isEmpty ? .secondary : .primary)

            Spacer(minLength: 4)

            if let data = chapter.imageData, let image = PlatformImage(data: data) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onEdit()
        }
    }
}

// MARK: - Edit Sheet

struct ChapterEditSheet: View {
    let chapter: Chapter

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var editedTime: String
    @State private var editedTitle: String
    @State private var editedLink: String
    @State private var showImagePicker = false

    init(chapter: Chapter) {
        self.chapter = chapter
        self._editedTime = State(initialValue: TimeFormatter.string(from: chapter.startTime))
        self._editedTitle = State(initialValue: chapter.title)
        self._editedLink = State(initialValue: chapter.linkURL?.absoluteString ?? "")
    }

    /// The chapter as currently stored, so edits stack on the latest state.
    private var storedChapter: Chapter? {
        appState.currentEpisode?.chapters.first { $0.id == chapter.id }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("0:00", text: $editedTime)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { commitTime() }

                        Spacer()

                        Button {
                            nudgeTime(by: -1)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)

                        Button {
                            nudgeTime(by: 1)
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Start Time")
                } footer: {
                    Text("Nudge buttons adjust by one second.")
                }

                Section("Title") {
                    TextField("Chapter title", text: $editedTitle)
                        .onSubmit { commitTitle() }
                }

                Section("Link") {
                    TextField("https://example.com", text: $editedLink)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit { commitLink() }
                }

                Section("Artwork") {
                    HStack {
                        if let data = storedChapter?.imageData,
                           let image = PlatformImage(data: data) {
                            Image(platformImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 44, height: 44)
                                .overlay {
                                    Image(systemName: "photo")
                                        .foregroundStyle(.secondary)
                                }
                        }

                        Button(storedChapter?.imageData == nil ? "Choose Image" : "Change Image") {
                            showImagePicker = true
                        }
                        .buttonStyle(.borderless)

                        if storedChapter?.imageData != nil {
                            Button("Remove", role: .destructive) {
                                appState.setChapterImage(chapter, imageData: nil)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Section {
                    Button("Delete Chapter", role: .destructive) {
                        if let stored = storedChapter {
                            appState.deleteChapter(stored)
                        }
                        dismiss()
                    }
                }
            }
            .navigationTitle("Edit Chapter")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        commitAll()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .fileImporter(
            isPresented: $showImagePicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    appState.setChapterImage(chapter, imageData: data)
                }
            }
        }
    }

    private func commitTime() {
        guard var updated = storedChapter,
              let time = TimeFormatter.timeInterval(from: editedTime) else {
            editedTime = TimeFormatter.string(from: storedChapter?.startTime ?? chapter.startTime)
            return
        }
        updated.startTime = time
        appState.updateChapter(updated)
        editedTime = TimeFormatter.string(from: time)
    }

    private func nudgeTime(by delta: TimeInterval) {
        guard var updated = storedChapter else { return }
        updated.startTime = max(0, updated.startTime + delta)
        appState.updateChapter(updated)
        editedTime = TimeFormatter.string(from: updated.startTime)
    }

    private func commitTitle() {
        guard var updated = storedChapter else { return }
        updated.title = editedTitle.trimmingCharacters(in: .whitespaces)
        appState.updateChapter(updated)
    }

    private func commitLink() {
        guard var updated = storedChapter else { return }
        let trimmed = editedLink.trimmingCharacters(in: .whitespaces)
        updated.linkURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        appState.updateChapter(updated)
    }

    private func commitAll() {
        commitTime()
        commitTitle()
        commitLink()
    }
}
```

- [ ] **Step 2: Switch ChapterListView on size class**

Add properties to `ChapterListView`:

```swift
#if os(iOS)
@Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
@State private var editingChapter: Chapter?

private var useCompactRows: Bool {
    #if os(iOS)
    return horizontalSizeClass == .compact
    #else
    return false
    #endif
}
```

Change the `ForEach` row content:

```swift
ForEach(episode.chapters) { chapter in
    if useCompactRows {
        CompactChapterRow(
            chapter: chapter,
            onSeek: { time in
                audioPlayer.seekAndPlay(to: time)
            },
            onEdit: {
                editingChapter = chapter
            }
        )
    } else {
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
}
```

After `.listStyle(.plain)` add:

```swift
.sheet(item: $editingChapter) { chapter in
    ChapterEditSheet(chapter: chapter)
        .environmentObject(appState)
}
```

- [ ] **Step 3: Build for iOS simulator**

Run the iOS build command. Expected: succeeds.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/CompactChapterRow.swift ChapterPod/Views/ChapterListView.swift
git commit -m "Dense chapter rows with an edit sheet on iPhone"
```

---

### Task 6: Cross-platform verification and docs

**Files:**
- Modify: `CLAUDE.md` (View Hierarchy + Chapter editing sections: note the compact iPhone editor, Settings location, and no-auto-select behavior)

- [ ] **Step 1: Build macOS**

Run the macOS build command. Expected: succeeds (all iOS-only code correctly guarded).

- [ ] **Step 2: Run unit tests**

Run the test command (`-only-testing:ChapterPodTests`). Expected: all pass.

- [ ] **Step 3: Update CLAUDE.md**

In the View Hierarchy section note: Settings button lives on the Studio list toolbar (not the editor); on compact width the editor uses dense read-only chapter rows with `ChapterEditSheet`, a collapsed `NowPlayingCard` mini bar (expand on tap, hidden while the keyboard is up), no auto-focused add bar, and collapsed split views never auto-select a document or show.

- [ ] **Step 4: Commit**

```bash
git add CLAUDE.md
git commit -m "Document the iPhone layout pass"
```
