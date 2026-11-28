# List/Detail Navigation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the browser-style tab bar with a NavigationSplitView list/detail pattern that shows a sidebar on wide layouts and push navigation on compact layouts.

**Architecture:** Delete TabBarView, create DocumentListView (sidebar) and DocumentRowView (row), rewrite ContentView to use NavigationSplitView. AppState is unchanged — this is a pure view-layer swap.

**Tech Stack:** SwiftUI (NavigationSplitView, List with selection), existing AppState/DocumentState

---

### Task 1: Create DocumentRowView

**Files:**
- Create: `ChapterPod/Views/DocumentRowView.swift`

- [ ] **Step 1: Create DocumentRowView**

```swift
//
//  DocumentRowView.swift
//  ChapterPod
//

import SwiftUI

struct DocumentRowView: View {
    @ObservedObject var document: DocumentState

    var body: some View {
        HStack(spacing: 12) {
            // Artwork thumbnail
            if let artworkData = document.episode?.artwork,
               let image = platformImage(from: artworkData) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 40, height: 40)
                    .overlay {
                        Image(systemName: "waveform")
                            .foregroundStyle(.secondary)
                    }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if document.hasUnsavedChanges {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(documentTitle)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }

                if let episode = document.episode {
                    Text(subtitleText(for: episode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var documentTitle: String {
        if let title = document.episode?.title, !title.isEmpty {
            return title
        }
        if let filename = document.originalFileName {
            return filename
        }
        return "New Document"
    }

    private func subtitleText(for episode: Episode) -> String {
        let chapterCount = episode.chapters.count
        let chapterLabel = chapterCount == 1 ? "1 chapter" : "\(chapterCount) chapters"
        let duration = TimeFormatter.durationString(from: episode.duration)
        return "\(chapterLabel) · \(duration)"
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        PlatformImage(data: data)
    }
}
```

- [ ] **Step 2: Verify it compiles by checking for any type issues**

Ensure `PlatformImage` typealias and `Image(platformImage:)` initializer exist in the codebase. These are used elsewhere in the app (e.g., EpisodeHeaderView).

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/DocumentRowView.swift
git commit -m "Add DocumentRowView for sidebar list items"
```

---

### Task 2: Create DocumentListView

**Files:**
- Create: `ChapterPod/Views/DocumentListView.swift`

- [ ] **Step 1: Create DocumentListView**

```swift
//
//  DocumentListView.swift
//  ChapterPod
//

import SwiftUI
import UniformTypeIdentifiers

struct DocumentListView: View {
    @EnvironmentObject private var appState: AppState
    @Binding var selectedDocumentID: UUID?

    var body: some View {
        List(appState.documents, selection: $selectedDocumentID) { document in
            DocumentRowView(document: document)
                .tag(document.id)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        appState.closeDocument(id: document.id)
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        appState.closeDocument(id: document.id)
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                }
        }
        .navigationTitle("Documents")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openFile()
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil, perform: handleDrop)
    }

    // MARK: - Open File

    private func openFile() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .aiff, .wav]

        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                await appState.loadAudioFile(from: url)
            }
        }
        #else
        // iOS file picking is handled via .fileImporter on ContentView
        appState.addEmptyDocument()
        #endif
    }

    // MARK: - Drop Support

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "mp4", "m4b", "m4p", "wav", "wave", "aiff", "aif"
    ]

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  Self.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                return
            }
            Task { @MainActor in
                await appState.addDocument(from: url)
            }
        }
        return true
    }
}
```

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/Views/DocumentListView.swift
git commit -m "Add DocumentListView sidebar with toolbar and drop support"
```

---

### Task 3: Rewrite ContentView to use NavigationSplitView

**Files:**
- Modify: `ChapterPod/ContentView.swift`

- [ ] **Step 1: Replace ContentView with NavigationSplitView**

Replace the entire body of `ContentView.swift` with:

```swift
//
//  ContentView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        NavigationSplitView {
            DocumentListView(selectedDocumentID: $appState.selectedDocumentID)
        } detail: {
            if let document = appState.selectedDocument {
                if document.hasEpisode {
                    EpisodeEditorView()
                } else {
                    DropZoneView()
                }
            } else {
                DropZoneView()
            }
        }
        .alert("Error", isPresented: .init(
            get: { appState.errorMessage != nil },
            set: { if !$0 { appState.errorMessage = nil } }
        )) {
            Button("OK") {
                appState.errorMessage = nil
            }
        } message: {
            Text(appState.errorMessage ?? "")
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AppState())
}
```

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/ContentView.swift
git commit -m "Rewrite ContentView to use NavigationSplitView"
```

---

### Task 4: Update menu command labels

**Files:**
- Modify: `ChapterPod/ChapterPodApp.swift`

- [ ] **Step 1: Rename tab labels to document labels in TabMenuCommands**

In `ChapterPodApp.swift`, update the `TabMenuCommands` struct. Change these four button labels:

- `"New Tab"` → `"New Document"`
- `"Close Tab"` → `"Close Document"`
- `"Show Next Tab"` → `"Show Next Document"`
- `"Show Previous Tab"` → `"Show Previous Document"`

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/ChapterPodApp.swift
git commit -m "Rename tab menu labels to document terminology"
```

---

### Task 5: Delete TabBarView

**Files:**
- Delete: `ChapterPod/Views/TabBarView.swift`

- [ ] **Step 1: Delete TabBarView.swift**

```bash
git rm ChapterPod/Views/TabBarView.swift
```

- [ ] **Step 2: Remove TabBarView.swift from the Xcode project file**

The file reference needs to be removed from `ChapterPod.xcodeproj/project.pbxproj`. Since the project uses automatic file discovery (modern Xcode), deleting the file from disk and the git rm should be sufficient — but verify it doesn't cause a build error. If it does, the reference needs manual removal from the pbxproj.

- [ ] **Step 3: Commit**

```bash
git commit -m "Delete TabBarView — replaced by DocumentListView sidebar"
```

---

### Task 6: Add new files to Xcode project

**Files:**
- Modify: `ChapterPod.xcodeproj/project.pbxproj` (if needed)

- [ ] **Step 1: Verify new files are picked up**

Modern Xcode projects with folder references pick up new files automatically. If the project uses explicit file references, the new `DocumentRowView.swift` and `DocumentListView.swift` need to be added to the project's `Views` group in the pbxproj.

Check: does the existing `Views/` directory use a folder reference or explicit file list? Look at how other views (e.g., `EpisodeEditorView.swift`) are referenced.

- [ ] **Step 2: Add to pbxproj if needed**

If explicit references are used, add `DocumentRowView.swift` and `DocumentListView.swift` to the same group and build phase as existing view files.

- [ ] **Step 3: Commit if changes were needed**

```bash
git add ChapterPod.xcodeproj/project.pbxproj
git commit -m "Add new view files to Xcode project"
```

---

### Task 7: Sync selectedDocumentID on close

**Files:**
- Modify: `ChapterPod/AppState.swift:168-195` (closeDocument method)

- [ ] **Step 1: Update closeDocument to not auto-create empty document**

Currently `closeDocument` creates a new empty document when the last one is closed. With the list/detail pattern, we should allow the list to be empty and show DropZoneView in the detail. Update the empty-documents branch:

In `AppState.swift`, find the `closeDocument(id:)` method. Change the `if documents.isEmpty` branch from creating a new empty document to just setting `selectedDocumentID = nil`:

```swift
func closeDocument(id: UUID) {
    guard let index = documents.firstIndex(where: { $0.id == id }) else { return }

    let doc = documents[index]
    stopObservingDocument(id: id)
    doc.clearWorkingDirectory()
    documents.remove(at: index)

    if documents.isEmpty {
        selectedDocumentID = nil
    } else if selectedDocumentID == id {
        // Select nearest neighbor
        let newIndex = min(index, documents.count - 1)
        selectedDocumentID = documents[newIndex].id
    }

    saveTabState()
}
```

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/AppState.swift
git commit -m "Allow empty document list instead of auto-creating placeholder"
```
