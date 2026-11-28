# Video Export Modal Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Redesign `VideoExportView` from a plain NavigationStack-based modal to a compact, polished layout with a morphing export/progress button.

**Architecture:** Single-file rewrite of `VideoExportView.swift`. Remove `NavigationStack` and toolbar, replace with a flat `VStack` layout. Settings move into a 2-column grid. The export button transforms through idle/exporting/completed/failed states. All existing sub-views (`VideoPreviewMockup`, `MP4Document`, accent color persistence) are preserved unchanged.

**Tech Stack:** SwiftUI, existing `AppState.videoExportState` enum, existing `VideoConfiguration` model.

---

### Task 1: Replace outer NavigationStack with flat VStack layout

**Files:**
- Modify: `ChapterPod/Views/VideoExportView.swift:17-88` (body property)

- [ ] **Step 1: Rewrite the body property**

Remove `NavigationStack`, `ScrollView`, `.navigationTitle`, `.toolbar`, and all toolbar items. Replace with a flat `VStack` containing: preview, settings, action area, cancel link. Keep `.fileExporter`, `.onChange`, `.onAppear`, `.onDisappear` modifiers.

```swift
var body: some View {
    VStack(spacing: 12) {
        previewSection
        settingsSection
        Spacer()
        actionSection
    }
    .padding(20)
    .fileExporter(
        isPresented: $showFileExporter,
        document: videoDocument,
        contentType: .mpeg4Movie,
        defaultFilename: videoFilename
    ) { result in
        switch result {
        case .success:
            appState.resetVideoExport()
            dismiss()
        case .failure:
            break
        }
    }
    .onChange(of: accentColor) { _, newValue in
        config.accentColor = CodableColor(color: newValue)
        Self.saveAccentColor(CodableColor(color: newValue))
    }
    .onAppear {
        config.accentColor = CodableColor(color: accentColor)
    }
    .onDisappear {
        if appState.videoExportState != .exporting {
            appState.resetVideoExport()
        }
    }
    #if os(macOS)
    .frame(minWidth: 480, idealWidth: 520, minHeight: 400, idealHeight: 480)
    #endif
}
```

- [ ] **Step 2: Verify it compiles in Xcode**

User builds in Xcode. Expected: compiles with missing `settingsSection` and `actionSection` (we'll add those next). Temporarily stub them:

```swift
private var settingsSection: some View {
    configurationSection // reuse old one for now
}

private var actionSection: some View {
    exportStatusSection // reuse old one for now
}
```

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/VideoExportView.swift
git commit -m "Remove NavigationStack and toolbar from VideoExportView"
```

---

### Task 2: Build the settings grid

**Files:**
- Modify: `ChapterPod/Views/VideoExportView.swift` (replace `configurationSection` with `settingsSection`)

- [ ] **Step 1: Write the settings grid**

Replace the old `configurationSection` with a new `settingsSection`. Two-column grid for Appearance and Resolution, then a row for Accent Color and Subtitles. Each cell gets a subtle background. The whole section dims when exporting or completed.

```swift
private var isExporting: Bool {
    appState.videoExportState == .exporting
}

private var isComplete: Bool {
    if case .completed = appState.videoExportState { return true }
    return false
}

private var settingsSection: some View {
    VStack(spacing: 8) {
        // 2-column grid: Appearance + Resolution
        HStack(spacing: 8) {
            settingsCell {
                Text("Appearance")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("Appearance", selection: $config.colorScheme) {
                    Text("Light").tag(VideoConfiguration.VideoColorScheme.light)
                    Text("Dark").tag(VideoConfiguration.VideoColorScheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            settingsCell {
                Text("Resolution")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("Resolution", selection: $config.resolution) {
                    ForEach(VideoConfiguration.VideoResolution.allCases, id: \.self) { res in
                        Text(res.displayName).tag(res)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }

        // Bottom row: Accent Color + Subtitles
        HStack(spacing: 8) {
            settingsCell {
                HStack {
                    Text("Accent Color")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ColorPicker("", selection: $accentColor, supportsOpacity: false)
                        .labelsHidden()
                }
            }

            if !appState.generatedSubtitles.isEmpty {
                settingsCell {
                    HStack {
                        Text("Subtitles")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("", isOn: $config.includeSubtitles)
                            .labelsHidden()
                    }
                }
            }
        }
    }
    .opacity(isExporting || isComplete ? 0.4 : 1.0)
    .disabled(isExporting || isComplete)
    .animation(.easeInOut(duration: 0.2), value: isExporting)
}

private func settingsCell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        content()
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
}
```

- [ ] **Step 2: Delete the old `configurationSection` computed property**

Remove the entire old `configurationSection` property (lines ~105-131).

- [ ] **Step 3: Verify it compiles in Xcode**

User builds. Expected: compiles, settings grid renders with segmented controls.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/VideoExportView.swift
git commit -m "Replace config section with compact settings grid"
```

---

### Task 3: Build the morphing action button

**Files:**
- Modify: `ChapterPod/Views/VideoExportView.swift` (replace `exportStatusSection` with `actionSection`)

- [ ] **Step 1: Write the action section**

Replace `exportStatusSection` with `actionSection` that renders differently per state. The export button morphs into a progress bar during export, then a green save button on completion.

```swift
private var actionSection: some View {
    VStack(spacing: 8) {
        // Status messages above button
        switch appState.videoExportState {
        case .completed:
            Label("Video ready", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        default:
            EmptyView()
        }

        // Action button
        actionButton

        // Cancel link
        cancelLink
    }
}

@ViewBuilder
private var actionButton: some View {
    switch appState.videoExportState {
    case .idle, .failed:
        Button {
            appState.startVideoExport(config: config)
        } label: {
            Text("Export Video")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10))
        .disabled(appState.currentEpisode == nil)

    case .exporting:
        progressButton

    case .completed:
        Button {
            showFileExporter = true
        } label: {
            Text("Save Video")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
    }
}

private var progressButton: some View {
    let progress = appState.videoExportProgress
    return Text("Rendering... \(Int(progress * 100))%")
        .font(.body.weight(.semibold))
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(alignment: .leading) {
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.accentColor.opacity(0.25))
                    .frame(width: geo.size.width * progress)
                    .animation(.none, value: progress)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
}

private var cancelLink: some View {
    Button {
        if appState.videoExportState == .exporting {
            appState.cancelVideoExport()
        } else {
            if appState.videoExportState != .exporting {
                appState.resetVideoExport()
            }
            dismiss()
        }
    } label: {
        Group {
            if appState.videoExportState == .exporting {
                Text("Cancel Export")
                    .foregroundStyle(.red)
            } else if case .completed = appState.videoExportState {
                Text("Close")
                    .foregroundStyle(.secondary)
            } else {
                Text("Cancel")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }
    .buttonStyle(.plain)
}
```

- [ ] **Step 2: Delete the old `exportStatusSection` computed property**

Remove the entire old `exportStatusSection` property.

- [ ] **Step 3: Remove the old temporary stubs**

If any temporary stubs from Task 1 remain, remove them.

- [ ] **Step 4: Verify it compiles in Xcode**

User builds. Expected: compiles, all four states render correctly.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Views/VideoExportView.swift
git commit -m "Add morphing action button with progress and state transitions"
```

---

### Task 4: Polish preview section and final cleanup

**Files:**
- Modify: `ChapterPod/Views/VideoExportView.swift` (preview section + cleanup)

- [ ] **Step 1: Update the preview section styling**

Replace the shadow with a subtle border for the preview:

```swift
private var previewSection: some View {
    VideoPreviewMockup(
        episode: appState.currentEpisode,
        subtitles: config.includeSubtitles ? appState.generatedSubtitles : [],
        config: config
    )
    .aspectRatio(16.0 / 9.0, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
}
```

- [ ] **Step 2: Verify all states work end-to-end**

User builds and tests in Xcode:
1. Open the export modal — should show compact layout, no nav bar
2. Change appearance/resolution — segmented controls work
3. Tap Export — settings dim, button shows progress fill
4. Wait for completion — green "Save Video" button appears with checkmark
5. Tap Save — file exporter opens, modal dismisses after save
6. Test cancel during export — "Cancel Export" in red works
7. Test failed state — error message + retry button

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/VideoExportView.swift
git commit -m "Polish preview border and finalize modal redesign"
```
