# SRT Drop Chip Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the full-window SRT drop overlay in `EpisodeEditorView` with a compact, drag-activated chip pinned to the bottom-right corner.

**Architecture:** The editor's root `.onDrop(of: [.fileURL])` becomes non-consuming — it only tracks `isFileDragActive` for chip visibility. The chip owns its own `.onDrop(of: [.fileURL])` that filters by `.srt`/`.vtt` extension and calls `appState.importSRTFile(from:)`. Removing the full-window overlay and not consuming at the root lets the existing per-row image drops in `ChapterRowView` and `EpisodeHeaderView` work uncontested.

**Tech Stack:** SwiftUI, UniformTypeIdentifiers.

**Spec:** `docs/superpowers/specs/2026-05-17-srt-drop-chip-design.md`

---

## File Structure

- **Modify:** `ChapterPod/Views/EpisodeEditorView.swift`
  - Rename state `isSRTDropTargeted` → `isFileDragActive`.
  - Replace `.overlay { if isSRTDropTargeted { srtDropOverlay } }` with `.overlay(alignment: .bottomTrailing) { if isFileDragActive { srtDropChip } }`.
  - Make the root `.onDrop` non-consuming (return `false`).
  - Delete `srtDropOverlay` view; add `srtDropChip` view with its own drop handler.
  - Delete `handleSRTDrop(providers:)`; its extension-filter + import logic moves into the chip's drop closure.

No other files change. No model/service changes. No new tests (view-layer drop wiring; existing model/service tests cover importing).

---

## Task 1: Replace the overlay with the chip

**Files:**
- Modify: `ChapterPod/Views/EpisodeEditorView.swift`

- [ ] **Step 1: Rename the state property**

In `ChapterPod/Views/EpisodeEditorView.swift` around line 32:

Replace:
```swift
@State private var isSRTDropTargeted = false
```

With:
```swift
@State private var isFileDragActive = false
```

- [ ] **Step 2: Make the root drop non-consuming and update its `isTargeted` binding**

Around lines 376–383, replace:
```swift
        .onDrop(of: [.fileURL], isTargeted: $isSRTDropTargeted) { providers in
            handleSRTDrop(providers: providers)
        }
        .overlay {
            if isSRTDropTargeted {
                srtDropOverlay
            }
        }
```

With:
```swift
        .onDrop(of: [.fileURL], isTargeted: $isFileDragActive) { _ in
            // Non-consuming: the chip itself handles SRT drops. Returning false
            // ensures child drop targets (chapter row images, artwork) are not
            // contested by this editor-level target.
            return false
        }
        .overlay(alignment: .bottomTrailing) {
            if isFileDragActive {
                srtDropChip
                    .padding(20)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isFileDragActive)
```

- [ ] **Step 3: Delete `srtDropOverlay` and replace with `srtDropChip`**

Replace the entire `srtDropOverlay` definition (around lines 446–461):
```swift
    @ViewBuilder
    private var srtDropOverlay: some View {
        ZStack {
            Color.black.opacity(0.3)
            VStack(spacing: 12) {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 40))
                Text("Drop SRT to import transcript")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .padding(32)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .allowsHitTesting(false)
    }
```

With:
```swift
    @ViewBuilder
    private var srtDropChip: some View {
        SRTDropChip { url in
            appState.importSRTFile(from: url)
        }
    }
```

- [ ] **Step 4: Delete `handleSRTDrop(providers:)`**

Remove the function at lines 463–478:
```swift
    private func handleSRTDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first,
              provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
            guard let data = data as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  ["srt", "vtt"].contains(url.pathExtension.lowercased())
            else { return }
            Task { @MainActor in
                appState.importSRTFile(from: url)
            }
        }
        return true
    }
```

(The extension-filter + import logic now lives inside `SRTDropChip`, created in Task 2.)

---

## Task 2: Create the `SRTDropChip` view

**Files:**
- Create: `ChapterPod/Views/SRTDropChip.swift`

- [ ] **Step 1: Add the new file with the chip implementation**

Create `ChapterPod/Views/SRTDropChip.swift`:

```swift
//
//  SRTDropChip.swift
//  ChapterPod
//
//  A compact drop target for importing SRT/VTT transcripts.
//  Appears when a file drag enters the editor; accepts .srt and .vtt
//  files and forwards the URL to the supplied handler.
//

import SwiftUI
import UniformTypeIdentifiers

struct SRTDropChip: View {
    let onImport: (URL) -> Void

    @State private var isHovering = false

    private var chipWidth: CGFloat {
        #if os(iOS)
        return 240
        #else
        return 220
        #endif
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "captions.bubble")
                .font(.system(size: 24))
                .foregroundStyle(isHovering ? Color.accentColor : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text("Drop SRT or VTT")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("to import transcript")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: chipWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isHovering ? Color.accentColor : Color.secondary.opacity(0.2),
                              lineWidth: isHovering ? 2 : 1)
        )
        .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
        .scaleEffect(isHovering ? 1.05 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        .onDrop(of: [.fileURL], isTargeted: $isHovering) { providers in
            handleDrop(providers: providers)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first,
              provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
            guard let data = data as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  ["srt", "vtt"].contains(url.pathExtension.lowercased())
            else { return }
            Task { @MainActor in
                onImport(url)
            }
        }
        return true
    }
}

#Preview {
    SRTDropChip(onImport: { _ in })
        .padding()
}
```

- [ ] **Step 2: Add the file to the Xcode project**

The user adds new Swift files to the Xcode project target themselves. After creation, the file must be added to the `ChapterPod` target in Xcode (File → Add Files to "ChapterPod", or drag into the Views group). Note this in the handoff.

---

## Task 3: Final check and commit

**Files:**
- Modify: `ChapterPod/Views/EpisodeEditorView.swift`
- Create: `ChapterPod/Views/SRTDropChip.swift`

- [ ] **Step 1: Verify the edits compile cleanly by reading the diff**

Run:
```bash
git diff ChapterPod/Views/EpisodeEditorView.swift
```

Confirm:
- No remaining references to `isSRTDropTargeted`.
- No remaining definition of `srtDropOverlay` or `handleSRTDrop`.
- The root `.onDrop` closure returns `false`.
- The `.overlay(alignment: .bottomTrailing)` references `srtDropChip`.

Run:
```bash
grep -n "isSRTDropTargeted\|srtDropOverlay\|handleSRTDrop" ChapterPod/Views/EpisodeEditorView.swift
```
Expected: no results.

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/Views/EpisodeEditorView.swift ChapterPod/Views/SRTDropChip.swift
git commit -m "Replace full-window SRT drop overlay with bottom-right chip"
```

- [ ] **Step 3: Hand off to user for build**

The user builds in Xcode. Remind them to add `SRTDropChip.swift` to the `ChapterPod` target if Xcode doesn't pick it up automatically.

Manual verification checklist for the user:
- macOS: Drag an `.srt` from Finder onto the editor → chip slides in from bottom-right; drop on chip imports transcript.
- macOS: Drag a chapter image onto a chapter row → chip appears but the row's image drop still works; no lag in the chapter list.
- macOS: Drag a `.txt` onto the chip → silently rejected (no import, no error).
- iPad: Same scenarios from Files app.
- iPhone: SRT drag from Files multitasking dock → chip appears bottom-right without overlapping playback controls.
