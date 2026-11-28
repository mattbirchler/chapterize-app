# Multi-Document Architecture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add tabbed multi-document editing so users can work on multiple episodes simultaneously.

**Architecture:** Extract per-episode state from the monolithic `AppState` (831 lines) into a new `DocumentState` class. `AppState` becomes a thin coordinator holding `[DocumentState]` and `selectedDocumentID`. A new `TabBarView` provides navigation between open documents. Each document gets its own working directory under `WorkingCopy/<uuid>/`.

**Tech Stack:** SwiftUI, Combine, OutcastID3, Swift concurrency

**Spec:** `docs/superpowers/specs/2026-03-29-multi-document-design.md`

---

## File Structure

**New files:**
- `ChapterPod/DocumentState.swift` — per-document observable state (extracted from AppState)
- `ChapterPod/Views/TabBarView.swift` — tab strip UI (macOS + iOS)

**Modified files:**
- `ChapterPod/AppState.swift` — slim down to coordinator over `[DocumentState]`
- `ChapterPod/ContentView.swift` — add TabBarView, route to selected document
- `ChapterPod/ChapterPodApp.swift` — update commands, environment wiring
- `ChapterPod/Views/EpisodeEditorView.swift` — use DocumentState instead of AppState for per-doc state
- `ChapterPod/Views/DropZoneView.swift` — load files via DocumentState, new-tab via AppState
- `ChapterPod/Views/EpisodeHeaderView.swift` — use DocumentState
- `ChapterPod/Views/AddChapterView.swift` — use DocumentState
- `ChapterPod/Views/PlayerControlsView.swift` — use DocumentState
- `ChapterPod/Views/TextChapterImportView.swift` — use DocumentState
- `ChapterPod/Views/ExportSummaryView.swift` — no change needed (already uses parameters, no appState)
- `ChapterPod/Views/ChapterRowView.swift` — no change needed (already uses parameters, no appState)
- `ChapterPod/Views/TranscriptChapterView.swift` — use DocumentState
- `ChapterPod/Views/VideoExportView.swift` — use DocumentState
- `ChapterPod/Views/TranscriptClipExportView.swift` — use DocumentState
- `ChapterPod/Services/AudioPlayerService.swift` — no API changes needed

**Test files:**
- `ChapterPodTests/DocumentStateTests.swift` — unit tests for DocumentState
- `ChapterPodTests/AppStateMultiDocTests.swift` — unit tests for multi-doc coordination

---

### Task 1: Create DocumentState with Per-Document Properties

Extract all per-episode `@Published` properties from `AppState` into a new `DocumentState` class. This task creates the new file but does NOT yet modify AppState — both will coexist temporarily.

**Files:**
- Create: `ChapterPod/DocumentState.swift`
- Create: `ChapterPodTests/DocumentStateTests.swift`

- [ ] **Step 1: Write failing test for DocumentState initialization**

In `ChapterPodTests/DocumentStateTests.swift`:

```swift
import XCTest
@testable import ChapterPod

@MainActor
final class DocumentStateTests: XCTestCase {

    func testInitCreatesUniqueIDAndWorkingDirectory() {
        let doc = DocumentState()
        XCTAssertNotNil(doc.id)
        XCTAssertNil(doc.episode)
        XCTAssertNil(doc.originalFileName)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertFalse(doc.isLoading)
        XCTAssertFalse(doc.isConverting)
        XCTAssertEqual(doc.conversionProgress, 0)
        XCTAssertFalse(doc.isExporting)
        XCTAssertEqual(doc.savedPlaybackPosition, 0)
        // Working directory should be scoped to its UUID
        XCTAssertTrue(doc.workingDirectory.lastPathComponent == doc.id.uuidString)
    }

    func testInitWithExistingID() {
        let existingID = UUID()
        let doc = DocumentState(id: existingID)
        XCTAssertEqual(doc.id, existingID)
        XCTAssertTrue(doc.workingDirectory.lastPathComponent == existingID.uuidString)
    }

    func testHasEpisode() {
        let doc = DocumentState()
        XCTAssertFalse(doc.hasEpisode)

        doc.episode = Episode(title: "Test", duration: 120, chapters: [])
        XCTAssertTrue(doc.hasEpisode)
    }

    func testDisplayName() {
        let doc = DocumentState()
        XCTAssertEqual(doc.displayName, "Untitled")

        doc.originalFileName = "Episode 42.mp3"
        XCTAssertEqual(doc.displayName, "Episode 42.mp3")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Build and run tests in Xcode. Expected: compilation failure — `DocumentState` does not exist.

- [ ] **Step 3: Create DocumentState with all per-document properties**

Create `ChapterPod/DocumentState.swift`:

```swift
import Foundation
import SwiftUI
import Combine

@MainActor
class DocumentState: ObservableObject, Identifiable {

    let id: UUID

    // MARK: - Episode State
    @Published var episode: Episode?
    @Published var originalFileName: String?
    @Published var hasUnsavedChanges: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?

    // MARK: - Conversion State
    @Published var isConverting: Bool = false
    @Published var conversionProgress: Double = 0

    // MARK: - Export State
    @Published var isExporting: Bool = false

    // MARK: - Video Export State
    @Published var videoExportState: VideoExportState = .idle
    @Published var videoExportProgress: Double = 0

    // MARK: - Clip Export State
    @Published var clipExportState: ClipExportState = .idle
    @Published var clipExportProgress: Double = 0

    // MARK: - Transcription State
    @Published var transcriptionState: TranscriptionState = .idle
    @Published var transcriptionProgress: Double = 0
    @Published private(set) var generatedSubtitles: [Subtitle] = []

    // MARK: - Magic Chapters State
    @Published var magicChaptersState: MagicChaptersState = .idle

    // MARK: - Playback
    @Published private(set) var savedPlaybackPosition: TimeInterval = 0
    @Published var pendingChapterTime: TimeInterval?

    // MARK: - Working Directory
    let workingDirectory: URL

    var workingMP3URL: URL {
        workingDirectory.appendingPathComponent("current.mp3")
    }

    // MARK: - Computed
    var hasEpisode: Bool {
        episode != nil
    }

    var displayName: String {
        originalFileName ?? "Untitled"
    }

    // MARK: - Private
    private var videoExportTask: Task<Void, Never>?
    private var clipExportTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var conversionTask: Task<Void, Never>?

    // MARK: - Init
    init(id: UUID = UUID()) {
        self.id = id

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.workingDirectory = appSupport
            .appendingPathComponent("ChapterPod")
            .appendingPathComponent("WorkingCopy")
            .appendingPathComponent(id.uuidString)
    }
}
```

Note: The enums `VideoExportState`, `ClipExportState`, `TranscriptionState`, and `MagicChaptersState` are already defined in `AppState.swift`. They will be moved in Task 3 when we slim down AppState.

- [ ] **Step 4: Run tests to verify they pass**

Build and run tests in Xcode. Expected: all 4 tests pass.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/DocumentState.swift ChapterPodTests/DocumentStateTests.swift
git commit -m "Add DocumentState class with per-document properties"
```

---

### Task 2: Add Per-Document Methods to DocumentState

Move the chapter editing, import, export, transcription, and session persistence methods from AppState into DocumentState. These methods currently live in `AppState.swift` lines 124-829.

**Files:**
- Modify: `ChapterPod/DocumentState.swift`
- Modify: `ChapterPodTests/DocumentStateTests.swift`

- [ ] **Step 1: Write failing tests for chapter operations**

Add to `DocumentStateTests.swift`:

```swift
func testAddChapter() {
    let doc = DocumentState()
    doc.episode = Episode(title: "Test", duration: 600, chapters: [])

    doc.addChapter(startTime: 0, title: "Intro")
    XCTAssertEqual(doc.episode?.chapters.count, 1)
    XCTAssertEqual(doc.episode?.chapters.first?.title, "Intro")
    XCTAssertEqual(doc.episode?.chapters.first?.startTime, 0)
    XCTAssertTrue(doc.hasUnsavedChanges)
}

func testDeleteChapter() {
    let chapter = Chapter(startTime: 0, title: "Intro")
    let doc = DocumentState()
    doc.episode = Episode(title: "Test", duration: 600, chapters: [chapter])

    doc.deleteChapter(chapter)
    XCTAssertEqual(doc.episode?.chapters.count, 0)
    XCTAssertTrue(doc.hasUnsavedChanges)
}

func testUpdateChapter() {
    let chapter = Chapter(startTime: 0, title: "Intro")
    let doc = DocumentState()
    doc.episode = Episode(title: "Test", duration: 600, chapters: [chapter])

    var updated = chapter
    updated.title = "New Intro"
    doc.updateChapter(updated)
    XCTAssertEqual(doc.episode?.chapters.first?.title, "New Intro")
    XCTAssertTrue(doc.hasUnsavedChanges)
}

func testUpdateEpisodeTitle() {
    let doc = DocumentState()
    doc.episode = Episode(title: "Old Title", duration: 600, chapters: [])

    doc.updateEpisodeTitle("New Title")
    XCTAssertEqual(doc.episode?.title, "New Title")
    XCTAssertTrue(doc.hasUnsavedChanges)
}

func testChaptersStaySorted() {
    let doc = DocumentState()
    doc.episode = Episode(title: "Test", duration: 600, chapters: [])

    doc.addChapter(startTime: 120, title: "Second")
    doc.addChapter(startTime: 0, title: "First")
    doc.addChapter(startTime: 60, title: "Middle")

    let titles = doc.episode?.chapters.map(\.title)
    XCTAssertEqual(titles, ["First", "Middle", "Second"])
}
```

- [ ] **Step 2: Run tests to verify they fail**

Build and run in Xcode. Expected: compilation failure — methods not defined on DocumentState.

- [ ] **Step 3: Add chapter editing methods to DocumentState**

Add to `ChapterPod/DocumentState.swift`, after the `init`:

```swift
// MARK: - Episode Metadata

func updateEpisodeTitle(_ newTitle: String) {
    guard episode != nil else { return }
    episode?.title = newTitle
    hasUnsavedChanges = true
    saveSession()
}

func updateShowName(_ newShowName: String?) {
    guard episode != nil else { return }
    episode?.showName = newShowName
    hasUnsavedChanges = true
    saveSession()
}

func setEpisodeArtwork(_ imageData: Data?) {
    guard episode != nil else { return }
    episode?.artwork = imageData
    hasUnsavedChanges = true
    saveSession()
}

// MARK: - Chapter Operations

func addChapter(startTime: TimeInterval, title: String) {
    guard episode != nil else { return }
    let chapter = Chapter(startTime: startTime, title: title)
    episode?.chapters.append(chapter)
    episode?.chapters.sort { $0.startTime < $1.startTime }
    hasUnsavedChanges = true
    saveSession()
}

func updateChapter(_ chapter: Chapter) {
    guard episode != nil,
          let index = episode?.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
    episode?.chapters[index] = chapter
    episode?.chapters.sort { $0.startTime < $1.startTime }
    hasUnsavedChanges = true
    saveSession()
}

func deleteChapter(_ chapter: Chapter) {
    guard episode != nil else { return }
    episode?.chapters.removeAll { $0.id == chapter.id }
    hasUnsavedChanges = true
    saveSession()
}

func deleteChapters(at offsets: IndexSet) {
    guard episode != nil else { return }
    episode?.chapters.remove(atOffsets: offsets)
    hasUnsavedChanges = true
    saveSession()
}

func setChapterImage(_ chapter: Chapter, imageData: Data?) {
    guard episode != nil,
          let index = episode?.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
    episode?.chapters[index].imageData = imageData
    hasUnsavedChanges = true
    saveSession()
}
```

- [ ] **Step 4: Add session persistence methods**

Add to `ChapterPod/DocumentState.swift`:

```swift
// MARK: - Session Persistence

private struct SessionData: Codable {
    let originalFileName: String
    let chapters: [Chapter]
    let hasUnsavedChanges: Bool
    var playbackPosition: TimeInterval = 0
    var showName: String?
    var artworkBase64: String?
}

func saveSession(originalFileName: String? = nil) {
    guard let episode = episode else { return }
    let fileName = originalFileName ?? self.originalFileName ?? "Untitled"

    let sessionData = SessionData(
        originalFileName: fileName,
        chapters: episode.chapters,
        hasUnsavedChanges: hasUnsavedChanges,
        playbackPosition: savedPlaybackPosition,
        showName: episode.showName,
        artworkBase64: episode.artwork?.base64EncodedString()
    )

    let fm = FileManager.default
    try? fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

    let sessionURL = workingDirectory.appendingPathComponent("session.json")
    if let data = try? JSONEncoder().encode(sessionData) {
        try? data.write(to: sessionURL)
    }
}

func savePlaybackPosition(_ position: TimeInterval) {
    savedPlaybackPosition = position
    saveSession()
}

func restoreSession() {
    let fm = FileManager.default
    let sessionURL = workingDirectory.appendingPathComponent("session.json")

    guard fm.fileExists(atPath: workingMP3URL.path),
          fm.fileExists(atPath: sessionURL.path),
          let data = try? Data(contentsOf: sessionURL),
          let session = try? JSONDecoder().decode(SessionData.self, from: data) else {
        return
    }

    // Read episode from MP3
    if let episode = try? ID3Service.readEpisode(from: workingMP3URL) {
        var restoredEpisode = episode
        restoredEpisode.chapters = session.chapters
        restoredEpisode.sourceURL = workingMP3URL

        if let showName = session.showName {
            restoredEpisode.showName = showName
        }
        if let artworkBase64 = session.artworkBase64,
           let artworkData = Data(base64Encoded: artworkBase64) {
            restoredEpisode.artwork = artworkData
        }

        self.episode = restoredEpisode
        self.originalFileName = session.originalFileName
        self.hasUnsavedChanges = session.hasUnsavedChanges
        self.savedPlaybackPosition = session.playbackPosition
    }

    // Restore subtitles
    restoreSubtitles()
}

func clearWorkingDirectory() {
    let fm = FileManager.default
    try? fm.removeItem(at: workingDirectory)
}

// MARK: - Subtitle Persistence

func setSubtitles(_ subtitles: [Subtitle]) {
    generatedSubtitles = subtitles
    saveSubtitles()
}

private func saveSubtitles() {
    guard !generatedSubtitles.isEmpty else { return }
    let url = workingDirectory.appendingPathComponent("subtitles.json")
    if let data = try? JSONEncoder().encode(generatedSubtitles) {
        try? data.write(to: url)
    }
}

private func restoreSubtitles() {
    let url = workingDirectory.appendingPathComponent("subtitles.json")
    guard let data = try? Data(contentsOf: url),
          let subtitles = try? JSONDecoder().decode([Subtitle].self, from: data) else { return }
    generatedSubtitles = subtitles
}
```

- [ ] **Step 5: Add file loading methods**

Add to `ChapterPod/DocumentState.swift`:

```swift
// MARK: - File Loading

func loadAudioFile(from url: URL, applyProfile: ((_ filename: String, _ episode: inout Episode) -> Void)? = nil) async {
    isLoading = true
    errorMessage = nil

    let fm = FileManager.default
    try? fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

    let ext = url.pathExtension.lowercased()

    if ext == "mp3" {
        // Fast path: copy MP3 directly
        do {
            try? fm.removeItem(at: workingMP3URL)
            try fm.copyItem(at: url, to: workingMP3URL)

            guard var episode = try? ID3Service.readEpisode(from: workingMP3URL) else {
                errorMessage = "Failed to read MP3 metadata"
                isLoading = false
                return
            }
            episode.sourceURL = workingMP3URL
            let fileName = url.lastPathComponent

            applyProfile?(fileName, &episode)

            self.episode = episode
            self.originalFileName = fileName
            self.hasUnsavedChanges = false
            self.isLoading = false
            saveSession(originalFileName: fileName)
        } catch {
            errorMessage = "Failed to load MP3: \(error.localizedDescription)"
            isLoading = false
        }
    } else {
        // Async path: convert to MP3
        let fileName = url.lastPathComponent

        // Quick metadata read for immediate UI
        if let metadata = try? await AudioConversionService.readMetadata(from: url) {
            var quickEpisode = Episode(
                title: metadata.title ?? url.deletingPathExtension().lastPathComponent,
                duration: metadata.duration ?? 0,
                chapters: []
            )
            quickEpisode.artwork = metadata.artwork
            self.episode = quickEpisode
            self.originalFileName = fileName
        }

        self.isLoading = false
        await performBackgroundConversion(from: url, fileName: fileName, applyProfile: applyProfile)
    }
}

private func performBackgroundConversion(from url: URL, fileName: String, applyProfile: ((_ filename: String, _ episode: inout Episode) -> Void)?) async {
    isConverting = true
    conversionProgress = 0

    conversionTask = Task {
        do {
            let quality = UserDefaults.standard.string(forKey: "audioQuality")
                .flatMap { MP3Quality(rawValue: $0) } ?? .medium

            try await AudioConversionService.convertToMP3(
                from: url,
                to: workingMP3URL,
                quality: quality
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.conversionProgress = progress
                }
            }

            guard !Task.isCancelled else { return }

            if var episode = try? ID3Service.readEpisode(from: workingMP3URL) {
                episode.sourceURL = workingMP3URL
                // Preserve artwork from quick metadata if ID3 read didn't find any
                if episode.artwork == nil {
                    episode.artwork = self.episode?.artwork
                }
                applyProfile?(fileName, &episode)
                self.episode = episode
            }

            self.originalFileName = fileName
            self.hasUnsavedChanges = false
            self.isConverting = false
            self.conversionProgress = 1.0
            saveSession(originalFileName: fileName)
        } catch {
            if !Task.isCancelled {
                self.errorMessage = "Conversion failed: \(error.localizedDescription)"
                self.isConverting = false
            }
        }
    }
}

// MARK: - Export

func exportMP3(to url: URL) async {
    guard let episode = episode else { return }
    isExporting = true
    do {
        try await ID3Service.writeEpisode(episode, to: url)
        hasUnsavedChanges = false
        saveSession()
    } catch {
        errorMessage = "Export failed: \(error.localizedDescription)"
    }
    isExporting = false
}

// MARK: - Chapter Import

func importChaptersFromText(_ text: String) {
    guard episode != nil else { return }
    let chapters = TextChapterService.parseChapters(from: text, strict: true)
    if chapters.isEmpty {
        errorMessage = "No valid chapters found in text"
        return
    }
    episode?.chapters = chapters
    hasUnsavedChanges = true
    saveSession()
}

func importChaptersFromJSON(url: URL) async {
    guard episode != nil else { return }
    do {
        let chapters = try JSONChapterService.parseChapters(from: url)
        episode?.chapters = chapters
        episode?.chapters.sort { $0.startTime < $1.startTime }
        hasUnsavedChanges = true
        saveSession()
    } catch {
        errorMessage = "Failed to import chapters: \(error.localizedDescription)"
    }
}

// MARK: - SRT Import

func importSRTFile(from url: URL) {
    let ext = url.pathExtension.lowercased()
    guard ext == "srt" || ext == "vtt" else {
        errorMessage = "Unsupported subtitle format"
        return
    }
    do {
        let content = try String(contentsOf: url, encoding: .utf8)
        let subtitles: [Subtitle]
        if ext == "srt" {
            subtitles = Subtitle.fromSRT(content)
        } else {
            subtitles = Subtitle.fromVTT(content)
        }
        guard !subtitles.isEmpty else {
            errorMessage = "No subtitles found in file"
            return
        }
        generatedSubtitles = subtitles
        saveSubtitles()
    } catch {
        errorMessage = "Failed to read subtitle file: \(error.localizedDescription)"
    }
}
```

- [ ] **Step 6: Add video export, clip export, transcription, and magic chapters methods**

Add to `ChapterPod/DocumentState.swift`:

```swift
// MARK: - Video Export

func startVideoExport(config: VideoConfiguration) {
    guard let episode = episode else { return }
    videoExportState = .exporting
    videoExportProgress = 0

    videoExportTask = Task {
        do {
            let outputURL = workingDirectory.appendingPathComponent("export.mp4")
            try await VideoExportService.export(
                episode: episode,
                audioURL: workingMP3URL,
                to: outputURL,
                config: config
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.videoExportProgress = progress
                }
            }
            guard !Task.isCancelled else { return }
            self.videoExportState = .completed(outputURL)
        } catch {
            if !Task.isCancelled {
                self.videoExportState = .failed(error.localizedDescription)
            }
        }
    }
}

func cancelVideoExport() {
    videoExportTask?.cancel()
    videoExportTask = nil
    videoExportState = .idle
    videoExportProgress = 0
    let exportURL = workingDirectory.appendingPathComponent("export.mp4")
    try? FileManager.default.removeItem(at: exportURL)
}

func resetVideoExport() {
    videoExportState = .idle
    videoExportProgress = 0
}

// MARK: - Clip Export

func startClipExport(subtitles: [Subtitle], config: VideoConfiguration) {
    guard let episode = episode else { return }
    clipExportState = .exporting
    clipExportProgress = 0

    clipExportTask = Task {
        do {
            let outputURL = workingDirectory.appendingPathComponent("clip_export.mp4")
            try await TranscriptClipExportService.export(
                episode: episode,
                subtitles: subtitles,
                audioURL: workingMP3URL,
                to: outputURL,
                config: config
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.clipExportProgress = progress
                }
            }
            guard !Task.isCancelled else { return }
            self.clipExportState = .completed(outputURL)
        } catch {
            if !Task.isCancelled {
                self.clipExportState = .failed(error.localizedDescription)
            }
        }
    }
}

func cancelClipExport() {
    clipExportTask?.cancel()
    clipExportTask = nil
    clipExportState = .idle
    clipExportProgress = 0
    let exportURL = workingDirectory.appendingPathComponent("clip_export.mp4")
    try? FileManager.default.removeItem(at: exportURL)
}

func resetClipExport() {
    clipExportState = .idle
    clipExportProgress = 0
}

// MARK: - Transcription

func startBackgroundTranscription() {
    guard episode != nil else { return }
    guard FileManager.default.fileExists(atPath: workingMP3URL.path) else { return }

    transcriptionState = .transcribing
    transcriptionProgress = 0

    transcriptionTask = Task {
        await performBackgroundTranscription(from: workingMP3URL)
    }
}

@available(iOS 26.0, macOS 26.0, *)
private func performBackgroundTranscription(from url: URL) async {
    do {
        let subtitles = try await SRTGenerationService.transcribe(
            audioURL: url
        ) { [weak self] progress in
            Task { @MainActor in
                self?.transcriptionProgress = progress
            }
        }
        guard !Task.isCancelled else { return }
        self.generatedSubtitles = subtitles
        self.transcriptionState = .completed
        saveSubtitles()
    } catch {
        if !Task.isCancelled {
            self.transcriptionState = .failed(error.localizedDescription)
        }
    }
}

func cancelTranscription() {
    transcriptionTask?.cancel()
    transcriptionTask = nil
    transcriptionState = .idle
    transcriptionProgress = 0
}

func resetTranscription() {
    transcriptionState = .idle
    transcriptionProgress = 0
    generatedSubtitles = []
}

// MARK: - Magic Chapters

func generateMagicChapters() {
    guard episode != nil, !generatedSubtitles.isEmpty else { return }
    magicChaptersState = .loading

    Task {
        await performMagicChapterGeneration()
    }
}

private func performMagicChapterGeneration() async {
    do {
        let transcript = generatedSubtitles.map(\.text).joined(separator: " ")
        let duration = episode?.duration ?? 0
        let chapters = try await GeminiChapterService.generateChapters(
            from: transcript,
            duration: duration
        )
        guard !Task.isCancelled else { return }
        self.episode?.chapters = chapters
        self.episode?.chapters.sort { $0.startTime < $1.startTime }
        self.hasUnsavedChanges = true
        self.magicChaptersState = .completed
        saveSession()
    } catch {
        self.magicChaptersState = .failed(error.localizedDescription)
    }
}

func resetMagicChaptersState() {
    magicChaptersState = .idle
}
```

- [ ] **Step 7: Run tests to verify chapter operations pass**

Build and run tests in Xcode. Expected: all tests in `DocumentStateTests` pass.

- [ ] **Step 8: Commit**

```bash
git add ChapterPod/DocumentState.swift ChapterPodTests/DocumentStateTests.swift
git commit -m "Add per-document methods to DocumentState

Chapter editing, file loading, export, transcription, and session
persistence methods extracted from AppState's interface."
```

---

### Task 3: Refactor AppState to Multi-Document Coordinator

Slim down `AppState` to hold `[DocumentState]`, `selectedDocumentID`, and global state (show profiles, purchase). Move the state enums out of AppState into their own scope (or keep alongside DocumentState). Remove per-episode properties and methods that now live in DocumentState.

**Files:**
- Modify: `ChapterPod/AppState.swift`
- Create: `ChapterPodTests/AppStateMultiDocTests.swift`

- [ ] **Step 1: Write failing tests for multi-document coordination**

Create `ChapterPodTests/AppStateMultiDocTests.swift`:

```swift
import XCTest
@testable import ChapterPod

@MainActor
final class AppStateMultiDocTests: XCTestCase {

    func testInitStartsWithOneEmptyDocument() {
        let appState = AppState()
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertNotNil(appState.selectedDocumentID)
        XCTAssertNotNil(appState.selectedDocument)
        XCTAssertFalse(appState.selectedDocument!.hasEpisode)
    }

    func testAddEmptyDocument() {
        let appState = AppState()
        let initialCount = appState.documents.count
        appState.addEmptyDocument()
        XCTAssertEqual(appState.documents.count, initialCount + 1)
        // New document should be selected
        XCTAssertEqual(appState.selectedDocumentID, appState.documents.last?.id)
    }

    func testCloseDocumentSelectsNeighbor() {
        let appState = AppState()
        appState.addEmptyDocument()
        appState.addEmptyDocument()
        XCTAssertEqual(appState.documents.count, 3)

        let middleDoc = appState.documents[1]
        appState.selectDocument(id: middleDoc.id)
        appState.closeDocument(id: middleDoc.id)

        XCTAssertEqual(appState.documents.count, 2)
        XCTAssertNotNil(appState.selectedDocumentID)
        // Should select a neighbor, not nil
        XCTAssertTrue(appState.documents.contains(where: { $0.id == appState.selectedDocumentID }))
    }

    func testCloseLastDocumentCreatesNewEmpty() {
        let appState = AppState()
        XCTAssertEqual(appState.documents.count, 1)
        let onlyDoc = appState.documents[0]

        appState.closeDocument(id: onlyDoc.id)
        // Should still have one document (new empty one)
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertNotEqual(appState.documents[0].id, onlyDoc.id)
        XCTAssertNotNil(appState.selectedDocumentID)
    }

    func testSelectDocument() {
        let appState = AppState()
        appState.addEmptyDocument()
        let firstDoc = appState.documents[0]

        appState.selectDocument(id: firstDoc.id)
        XCTAssertEqual(appState.selectedDocumentID, firstDoc.id)
    }

    func testSmartOpenReplacesEmptyTab() {
        let appState = AppState()
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertFalse(appState.selectedDocument!.hasEpisode)

        let oldID = appState.selectedDocumentID
        // Simulate adding a document when current tab is empty
        let newDoc = appState.addDocumentSmartly()
        // Should have replaced, not added
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertNotEqual(appState.documents[0].id, oldID)
        XCTAssertEqual(appState.selectedDocumentID, newDoc.id)
    }

    func testSmartOpenAddsTabWhenCurrentHasEpisode() {
        let appState = AppState()
        // Give the current document an episode
        appState.selectedDocument?.episode = Episode(title: "Existing", duration: 120, chapters: [])

        let newDoc = appState.addDocumentSmartly()
        XCTAssertEqual(appState.documents.count, 2)
        XCTAssertEqual(appState.selectedDocumentID, newDoc.id)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Build and run in Xcode. Expected: compilation failure — new methods don't exist on AppState.

- [ ] **Step 3: Rewrite AppState as multi-document coordinator**

Replace the contents of `ChapterPod/AppState.swift` with the new coordinator version. This is a full rewrite of the file. The key changes:

1. Remove all 18 per-episode `@Published` properties (now in DocumentState)
2. Remove all per-episode methods (now in DocumentState)
3. Add `documents: [DocumentState]`, `selectedDocumentID: UUID?`
4. Add coordinator methods: `addEmptyDocument()`, `addDocumentSmartly()`, `closeDocument()`, `selectDocument()`
5. Keep the state enums (`VideoExportState`, etc.) — they're used by DocumentState
6. Keep show profiles and `applyMatchingProfile` — these are global
7. Add tab persistence (`tabs.json`)
8. Add migration from old single-document format

The new AppState should be structured as:

```swift
import Foundation
import SwiftUI
import Combine

// MARK: - State Enums (used by DocumentState)

enum VideoExportState: Equatable {
    case idle
    case exporting
    case completed(URL)
    case failed(String)
}

enum ClipExportState: Equatable {
    case idle
    case exporting
    case completed(URL)
    case failed(String)
}

enum TranscriptionState: Equatable {
    case idle
    case transcribing
    case completed
    case failed(String)
}

enum MagicChaptersState: Equatable {
    case idle
    case loading
    case completed
    case failed(String)
}

// MARK: - Tab Persistence

struct TabState: Codable {
    var tabOrder: [String]  // UUID strings
    var selectedTabID: String?
}

@MainActor
class AppState: ObservableObject {

    // MARK: - Multi-Document State
    @Published var documents: [DocumentState] = []
    @Published var selectedDocumentID: UUID?

    var selectedDocument: DocumentState? {
        guard let id = selectedDocumentID else { return nil }
        return documents.first(where: { $0.id == id })
    }

    // MARK: - Global State
    @Published var showProfiles: [ShowProfile] = []

    // MARK: - Compatibility (temporary bridge during migration)
    // These computed properties allow views to be migrated incrementally.
    // Remove once all views use DocumentState directly.
    var currentEpisode: Episode? {
        get { selectedDocument?.episode }
        set { selectedDocument?.episode = newValue }
    }

    var hasEpisode: Bool {
        selectedDocument?.hasEpisode ?? false
    }

    var hasUnsavedChanges: Bool {
        selectedDocument?.hasUnsavedChanges ?? false
    }

    var originalFileName: String? {
        selectedDocument?.originalFileName
    }

    var errorMessage: String? {
        get { selectedDocument?.errorMessage }
        set { selectedDocument?.errorMessage = newValue }
    }

    // MARK: - Working Directories

    private var workingCopyRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("ChapterPod")
            .appendingPathComponent("WorkingCopy")
    }

    private var tabStateURL: URL {
        workingCopyRoot.appendingPathComponent("tabs.json")
    }

    // MARK: - Init

    init() {
        let profileService = ShowProfileService()
        showProfiles = profileService.loadProfiles()

        migrateIfNeeded()
        restoreAllSessions()

        // Ensure at least one document exists
        if documents.isEmpty {
            let doc = DocumentState()
            documents.append(doc)
            selectedDocumentID = doc.id
        }
    }

    // MARK: - Document Management

    func addEmptyDocument() {
        let doc = DocumentState()
        documents.append(doc)
        selectedDocumentID = doc.id
        saveTabState()
    }

    @discardableResult
    func addDocumentSmartly() -> DocumentState {
        // If selected tab is empty (no episode), replace it
        if let current = selectedDocument, !current.hasEpisode {
            let index = documents.firstIndex(where: { $0.id == current.id })!
            current.clearWorkingDirectory()
            let newDoc = DocumentState()
            documents[index] = newDoc
            selectedDocumentID = newDoc.id
            saveTabState()
            return newDoc
        }

        // Otherwise add a new tab
        let doc = DocumentState()
        documents.append(doc)
        selectedDocumentID = doc.id
        saveTabState()
        return doc
    }

    func closeDocument(id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }

        let doc = documents[index]
        doc.clearWorkingDirectory()
        documents.remove(at: index)

        // Select a neighbor if we closed the selected tab
        if selectedDocumentID == id {
            if documents.isEmpty {
                // Create new empty doc
                let newDoc = DocumentState()
                documents.append(newDoc)
                selectedDocumentID = newDoc.id
            } else {
                let newIndex = min(index, documents.count - 1)
                selectedDocumentID = documents[newIndex].id
            }
        }

        saveTabState()
    }

    func selectDocument(id: UUID) {
        guard documents.contains(where: { $0.id == id }) else { return }
        selectedDocumentID = id
        saveTabState()
    }

    func addDocument(from url: URL) async {
        let doc = addDocumentSmartly()
        await doc.loadAudioFile(from: url) { [weak self] filename, episode in
            self?.applyMatchingProfile(for: filename, episode: &episode)
        }
        saveTabState()
    }

    // MARK: - Tab Persistence

    func saveTabState() {
        let fm = FileManager.default
        try? fm.createDirectory(at: workingCopyRoot, withIntermediateDirectories: true)

        let state = TabState(
            tabOrder: documents.map { $0.id.uuidString },
            selectedTabID: selectedDocumentID?.uuidString
        )

        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: tabStateURL)
        }
    }

    private func restoreAllSessions() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: tabStateURL.path),
              let data = try? Data(contentsOf: tabStateURL),
              let state = try? JSONDecoder().decode(TabState.self, from: data) else {
            return
        }

        for uuidString in state.tabOrder {
            guard let uuid = UUID(uuidString: uuidString) else { continue }
            let doc = DocumentState(id: uuid)
            doc.restoreSession()
            documents.append(doc)
        }

        if let selectedID = state.selectedTabID, let uuid = UUID(uuidString: selectedID) {
            selectedDocumentID = uuid
        } else {
            selectedDocumentID = documents.first?.id
        }
    }

    // MARK: - Migration from Single-Document Format

    private func migrateIfNeeded() {
        let fm = FileManager.default
        let oldMP3 = workingCopyRoot.appendingPathComponent("current.mp3")
        let oldSession = workingCopyRoot.appendingPathComponent("session.json")

        // Only migrate if old format exists and new format doesn't
        guard fm.fileExists(atPath: oldMP3.path),
              !fm.fileExists(atPath: tabStateURL.path) else {
            return
        }

        let newID = UUID()
        let newDir = workingCopyRoot.appendingPathComponent(newID.uuidString)
        try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)

        // Move files to new UUID directory
        try? fm.moveItem(at: oldMP3, to: newDir.appendingPathComponent("current.mp3"))
        if fm.fileExists(atPath: oldSession.path) {
            try? fm.moveItem(at: oldSession, to: newDir.appendingPathComponent("session.json"))
        }
        let oldSubtitles = workingCopyRoot.appendingPathComponent("subtitles.json")
        if fm.fileExists(atPath: oldSubtitles.path) {
            try? fm.moveItem(at: oldSubtitles, to: newDir.appendingPathComponent("subtitles.json"))
        }

        // Write tabs.json pointing to the migrated document
        let state = TabState(tabOrder: [newID.uuidString], selectedTabID: newID.uuidString)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: tabStateURL)
        }
    }

    // MARK: - Show Profiles (Global)

    func saveShowProfile(name: String, artwork: Data?, matchPattern: String) {
        let profile = ShowProfile(name: name, artwork: artwork, matchPattern: matchPattern)
        showProfiles.append(profile)
        let service = ShowProfileService()
        service.saveProfiles(showProfiles)
    }

    func updateShowProfile(_ profile: ShowProfile) {
        if let index = showProfiles.firstIndex(where: { $0.id == profile.id }) {
            showProfiles[index] = profile
            let service = ShowProfileService()
            service.saveProfiles(showProfiles)
        }
    }

    func deleteShowProfile(_ profile: ShowProfile) {
        showProfiles.removeAll { $0.id == profile.id }
        let service = ShowProfileService()
        service.saveProfiles(showProfiles)
    }

    private func applyMatchingProfile(for filename: String, episode: inout Episode) {
        for profile in showProfiles {
            if filename.localizedCaseInsensitiveContains(profile.matchPattern) {
                if episode.showName == nil || episode.showName?.isEmpty == true {
                    episode.showName = profile.name
                }
                if episode.artwork == nil, let artwork = profile.artwork {
                    episode.artwork = artwork
                }
                break
            }
        }
    }

    // MARK: - Compatibility Methods (temporary bridge)
    // These forward to selectedDocument. Remove as views are migrated.

    func closeEpisode() {
        guard let id = selectedDocumentID else { return }
        closeDocument(id: id)
    }

    func loadAudioFile(from url: URL) async {
        await addDocument(from: url)
    }

    func exportMP3(to url: URL) async {
        await selectedDocument?.exportMP3(to: url)
    }

    func updateEpisodeTitle(_ title: String) {
        selectedDocument?.updateEpisodeTitle(title)
    }

    func updateShowName(_ name: String?) {
        selectedDocument?.updateShowName(name)
    }

    func addChapter(startTime: TimeInterval, title: String) {
        selectedDocument?.addChapter(startTime: startTime, title: title)
    }

    func updateChapter(_ chapter: Chapter) {
        selectedDocument?.updateChapter(chapter)
    }

    func deleteChapter(_ chapter: Chapter) {
        selectedDocument?.deleteChapter(chapter)
    }

    func deleteChapters(at offsets: IndexSet) {
        selectedDocument?.deleteChapters(at: offsets)
    }

    func setChapterImage(_ chapter: Chapter, imageData: Data?) {
        selectedDocument?.setChapterImage(chapter, imageData: imageData)
    }

    func setEpisodeArtwork(_ imageData: Data?) {
        selectedDocument?.setEpisodeArtwork(imageData)
    }

    func importChaptersFromText(_ text: String) {
        selectedDocument?.importChaptersFromText(text)
    }

    func importChaptersFromJSON(url: URL) async {
        await selectedDocument?.importChaptersFromJSON(url: url)
    }

    func importSRTFile(from url: URL) {
        selectedDocument?.importSRTFile(from: url)
    }

    var pendingChapterTime: TimeInterval? {
        get { selectedDocument?.pendingChapterTime }
        set { selectedDocument?.pendingChapterTime = newValue }
    }

    var savedPlaybackPosition: TimeInterval {
        selectedDocument?.savedPlaybackPosition ?? 0
    }

    func savePlaybackPosition(_ position: TimeInterval) {
        selectedDocument?.savePlaybackPosition(position)
    }

    var isConverting: Bool {
        selectedDocument?.isConverting ?? false
    }

    var conversionProgress: Double {
        selectedDocument?.conversionProgress ?? 0
    }

    var isExporting: Bool {
        selectedDocument?.isExporting ?? false
    }

    var transcriptionState: TranscriptionState {
        selectedDocument?.transcriptionState ?? .idle
    }

    var transcriptionProgress: Double {
        selectedDocument?.transcriptionProgress ?? 0
    }

    var generatedSubtitles: [Subtitle] {
        selectedDocument?.generatedSubtitles ?? []
    }

    func startBackgroundTranscription() {
        selectedDocument?.startBackgroundTranscription()
    }

    func cancelTranscription() {
        selectedDocument?.cancelTranscription()
    }

    func resetTranscription() {
        selectedDocument?.resetTranscription()
    }

    var videoExportState: VideoExportState {
        get { selectedDocument?.videoExportState ?? .idle }
        set { selectedDocument?.videoExportState = newValue ?? .idle }
    }

    var videoExportProgress: Double {
        selectedDocument?.videoExportProgress ?? 0
    }

    func startVideoExport(config: VideoConfiguration) {
        selectedDocument?.startVideoExport(config: config)
    }

    func cancelVideoExport() {
        selectedDocument?.cancelVideoExport()
    }

    func resetVideoExport() {
        selectedDocument?.resetVideoExport()
    }

    var clipExportState: ClipExportState {
        get { selectedDocument?.clipExportState ?? .idle }
        set { selectedDocument?.clipExportState = newValue ?? .idle }
    }

    var clipExportProgress: Double {
        selectedDocument?.clipExportProgress ?? 0
    }

    func startClipExport(subtitles: [Subtitle], config: VideoConfiguration) {
        selectedDocument?.startClipExport(subtitles: subtitles, config: config)
    }

    func cancelClipExport() {
        selectedDocument?.cancelClipExport()
    }

    func resetClipExport() {
        selectedDocument?.resetClipExport()
    }

    var magicChaptersState: MagicChaptersState {
        get { selectedDocument?.magicChaptersState ?? .idle }
        set { selectedDocument?.magicChaptersState = newValue ?? .idle }
    }

    func generateMagicChapters() {
        selectedDocument?.generateMagicChapters()
    }

    func resetMagicChaptersState() {
        selectedDocument?.resetMagicChaptersState()
    }
}
```

**Important:** The compatibility bridge (computed properties + forwarding methods) means ALL existing views continue to work without modification. This is the critical design choice — we can migrate views incrementally in later tasks rather than doing a big-bang rewrite.

- [ ] **Step 4: Run all tests**

Build and run all tests in Xcode. Expected: `AppStateMultiDocTests` and `DocumentStateTests` all pass. Existing tests should also pass since the compatibility bridge preserves the old API.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/AppState.swift ChapterPodTests/AppStateMultiDocTests.swift
git commit -m "Refactor AppState to multi-document coordinator

AppState now holds [DocumentState] with selectedDocumentID.
Compatibility bridge forwards all existing API calls to
selectedDocument, so views work without modification."
```

---

### Task 4: Create TabBarView

Build the tab strip UI for both macOS and iOS.

**Files:**
- Create: `ChapterPod/Views/TabBarView.swift`
- Modify: `ChapterPod/ContentView.swift`

- [ ] **Step 1: Create TabBarView**

Create `ChapterPod/Views/TabBarView.swift`:

```swift
import SwiftUI

struct TabBarView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        #if os(macOS)
        macOSTabBar
        #else
        iOSTabBar
        #endif
    }

    // MARK: - macOS

    #if os(macOS)
    private var macOSTabBar: some View {
        HStack(spacing: 2) {
            ForEach(appState.documents) { doc in
                TabItemView(document: doc, isSelected: doc.id == appState.selectedDocumentID)
                    .onTapGesture {
                        appState.selectDocument(id: doc.id)
                    }
            }

            Button(action: { appState.addEmptyDocument() }) {
                Image(systemName: "plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Tab")

            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
    }
    #endif

    // MARK: - iOS

    #if os(iOS)
    private var iOSTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(appState.documents) { doc in
                    iOSTabItem(document: doc, isSelected: doc.id == appState.selectedDocumentID)
                        .onTapGesture {
                            appState.selectDocument(id: doc.id)
                        }
                }

                Button(action: { appState.addEmptyDocument() }) {
                    Image(systemName: "plus")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .background(.bar)
    }

    private func iOSTabItem(document: DocumentState, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Text(document.displayName)
                .font(.subheadline)
                .lineLimit(1)

            if document.hasUnsavedChanges {
                Circle()
                    .fill(.blue)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(isSelected ? .primary : .secondary)
        .contextMenu {
            Button("Close Tab", role: .destructive) {
                appState.closeDocument(id: document.id)
            }
        }
    }
    #endif
}

// MARK: - Tab Item (macOS)

struct TabItemView: View {
    @ObservedObject var document: DocumentState
    let isSelected: Bool
    @EnvironmentObject private var appState: AppState

    var body: some View {
        HStack(spacing: 6) {
            Text(document.displayName)
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(maxWidth: 150)

            if document.hasUnsavedChanges {
                Circle()
                    .fill(.blue)
                    .frame(width: 6, height: 6)
            }

            Button(action: { appState.closeDocument(id: document.id) }) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(isSelected ? 1 : 0.5)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(isSelected ? .primary : .secondary)
    }
}
```

- [ ] **Step 2: Update ContentView to include TabBarView**

Replace the contents of `ChapterPod/ContentView.swift`:

```swift
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if appState.documents.count > 1 || appState.selectedDocument?.hasEpisode == true {
                TabBarView()
            }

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
        .alert("Error", isPresented: Binding(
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
```

Note: The tab bar is hidden when there's only one tab and it's empty (the initial drop-zone state). It appears once the user loads a file or opens a second tab. This keeps the clean single-document appearance for new users.

- [ ] **Step 3: Build and verify the app runs**

Build in Xcode. The app should compile and run. The compatibility bridge in AppState means all existing views work unchanged. The tab bar should appear once you load a file.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/TabBarView.swift ChapterPod/ContentView.swift
git commit -m "Add TabBarView and update ContentView for multi-document tabs

Tab bar shows for macOS (traditional tabs) and iOS (scrollable pills).
Hidden when only one empty tab exists. Includes close buttons and
unsaved-changes indicator."
```

---

### Task 5: Add Tab Keyboard Shortcuts

Add Cmd+W (close tab), Cmd+T (new tab), and Ctrl+Tab / Ctrl+Shift+Tab (switch tabs) to the macOS menu commands.

**Files:**
- Modify: `ChapterPod/ChapterPodApp.swift`

- [ ] **Step 1: Read current ChapterPodApp.swift for exact context**

Read `ChapterPod/ChapterPodApp.swift` to see the current menu command structure before editing.

- [ ] **Step 2: Add tab keyboard shortcuts to macOS commands**

In `ChapterPodApp.swift`, within the `#if os(macOS)` block that contains the `.commands` modifier (around line 72), add tab management commands. Find the existing `CommandGroup(replacing: .newItem)` block and update it to include tab commands:

After the existing `CommandGroup(replacing: .newItem)` that contains the "Open File..." button, add:

```swift
CommandGroup(after: .newItem) {
    Button("New Tab") {
        appState.addEmptyDocument()
    }
    .keyboardShortcut("t", modifiers: .command)

    Button("Close Tab") {
        appState.closeEpisode()
    }
    .keyboardShortcut("w", modifiers: .command)

    Divider()

    Button("Show Next Tab") {
        selectNextTab()
    }
    .keyboardShortcut(KeyEquivalent.tab, modifiers: .control)

    Button("Show Previous Tab") {
        selectPreviousTab()
    }
    .keyboardShortcut(KeyEquivalent.tab, modifiers: [.control, .shift])
}
```

Add the helper methods to the app struct or as a private extension:

```swift
private func selectNextTab() {
    guard let currentID = appState.selectedDocumentID,
          let currentIndex = appState.documents.firstIndex(where: { $0.id == currentID }) else { return }
    let nextIndex = (currentIndex + 1) % appState.documents.count
    appState.selectDocument(id: appState.documents[nextIndex].id)
}

private func selectPreviousTab() {
    guard let currentID = appState.selectedDocumentID,
          let currentIndex = appState.documents.firstIndex(where: { $0.id == currentID }) else { return }
    let prevIndex = currentIndex == 0 ? appState.documents.count - 1 : currentIndex - 1
    appState.selectDocument(id: appState.documents[prevIndex].id)
}
```

Also update the existing "Close" command (if one exists that calls `appState.closeEpisode()`) to now call `appState.closeDocument(id:)` — the compatibility bridge handles this, but verify.

- [ ] **Step 3: Build and test keyboard shortcuts**

Build in Xcode. Test:
- Cmd+T creates a new tab
- Cmd+W closes the current tab
- Ctrl+Tab cycles forward through tabs
- Ctrl+Shift+Tab cycles backward

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/ChapterPodApp.swift
git commit -m "Add tab keyboard shortcuts: Cmd+T, Cmd+W, Ctrl+Tab"
```

---

### Task 6: Update DropZoneView for Multi-Document

Update DropZoneView so that dropping a file on an empty tab loads into that tab, and provide a way to open files into new tabs.

**Files:**
- Modify: `ChapterPod/Views/DropZoneView.swift`

- [ ] **Step 1: Read current DropZoneView.swift**

Read the file to see exact current implementation before editing.

- [ ] **Step 2: Update file loading to use DocumentState**

The key change: instead of calling `appState.loadAudioFile(from:)`, call `appState.addDocument(from:)` which uses the smart behavior (replace empty tab or add new tab). Since DropZoneView is only shown for the empty/drop-zone state of the selected tab, this will always replace the current empty tab.

Find the line `await appState.loadAudioFile(from: url)` (line ~121 and ~133) and replace with `await appState.addDocument(from: url)`.

Find `appState.isLoading` (line ~96) and replace with `appState.selectedDocument?.isLoading ?? false`.

Find `appState.errorMessage = "Unsupported format..."` (line ~115) and replace with `appState.selectedDocument?.errorMessage = "Unsupported format..."`.

- [ ] **Step 3: Build and test**

Build in Xcode. Drop an MP3 onto the drop zone — it should load. Drop another file — it should open in a new tab (since the current tab now has an episode).

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/DropZoneView.swift
git commit -m "Update DropZoneView to use multi-document file loading"
```

---

### Task 7: Pause Audio on Tab Switch

Ensure that switching tabs pauses the audio player and reloads the correct audio file.

**Files:**
- Modify: `ChapterPod/AppState.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift`

- [ ] **Step 1: Update selectDocument to pause audio**

In `AppState.swift`, modify `selectDocument(id:)`:

```swift
func selectDocument(id: UUID) {
    guard documents.contains(where: { $0.id == id }) else { return }
    // Save playback position of current document before switching
    // (Handled by EpisodeEditorView's onChange, but belt-and-suspenders)
    selectedDocumentID = id
    saveTabState()
}
```

The actual audio pausing will be handled by `EpisodeEditorView` which already observes the audio player. When the view swaps (because `selectedDocument` changes), the old EpisodeEditorView's `onDisappear` or the new one's `onAppear` will handle loading the correct audio file.

- [ ] **Step 2: Add onAppear/onDisappear to EpisodeEditorView for audio management**

In `EpisodeEditorView.swift`, add to the view body modifiers:

```swift
.onAppear {
    // Load audio for this document when tab becomes active
    if let sourceURL = appState.currentEpisode?.sourceURL {
        audioPlayer.loadAudio(from: sourceURL)
        if appState.savedPlaybackPosition > 0 {
            audioPlayer.seek(to: appState.savedPlaybackPosition)
        }
    }
}
.onDisappear {
    // Save position and pause when leaving this tab
    if audioPlayer.isPlaying {
        appState.savePlaybackPosition(audioPlayer.currentTime)
        audioPlayer.pause()
    }
}
```

- [ ] **Step 3: Build and test**

Build in Xcode. Open two files in separate tabs. Play audio in one tab, switch to the other — audio should pause. Switch back — audio should be at the same position (not auto-playing).

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/AppState.swift ChapterPod/Views/EpisodeEditorView.swift
git commit -m "Pause audio and save position on tab switch"
```

---

### Task 8: Handle Drag-and-Drop on Tab Bar

Allow users to drop files onto the tab bar to open them in new tabs.

**Files:**
- Modify: `ChapterPod/Views/TabBarView.swift`

- [ ] **Step 1: Add drop support to TabBarView**

In `TabBarView.swift`, add a `.onDrop` modifier to the tab bar container (both macOS and iOS versions). This reuses the same file-type checking logic as DropZoneView.

For the macOS `macOSTabBar`, wrap the existing `HStack` content and add:

```swift
.onDrop(of: [.fileURL], isTargeted: nil) { providers in
    guard let provider = providers.first else { return false }
    _ = provider.loadObject(ofClass: URL.self) { url, _ in
        guard let url = url else { return }
        let ext = url.pathExtension.lowercased()
        let supported = ["mp3", "m4a", "mp4", "m4b", "m4p", "wav", "wave", "aiff", "aif"]
        guard supported.contains(ext) else { return }
        Task { @MainActor in
            await appState.addDocument(from: url)
        }
    }
    return true
}
```

Add the same `.onDrop` modifier to the iOS `iOSTabBar`.

- [ ] **Step 2: Build and test**

Build in Xcode. Drag an audio file onto the tab bar — it should open in a new tab.

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/TabBarView.swift
git commit -m "Add drag-and-drop file support to tab bar"
```

---

### Task 9: Verify and Clean Up

Run the full test suite. Verify the complete multi-document workflow works end-to-end. Clean up any issues.

**Files:**
- All modified files from previous tasks

- [ ] **Step 1: Run all tests**

Build and run all tests in Xcode. Both `DocumentStateTests` and `AppStateMultiDocTests` should pass, along with any existing tests.

- [ ] **Step 2: Manual verification checklist**

Test these scenarios in the app:

1. Launch app → single empty drop zone, no tab bar visible
2. Drop an MP3 → episode loads, tab bar appears with one tab
3. Cmd+T → new empty tab appears, tab bar shows two tabs
4. Drop another MP3 on the empty tab → loads into that tab
5. Click between tabs → correct episode shows, audio pauses/resumes correctly
6. Cmd+W → closes current tab, selects neighbor
7. Close all tabs → new empty tab created automatically
8. Quit and relaunch → all tabs restored with their episodes
9. Unsaved changes dot appears when chapters are edited
10. Export works from any tab independently
11. First launch after update migrates old single-document session correctly

- [ ] **Step 3: Remove any dead code**

Check if there's any code in AppState that's no longer reachable now that DocumentState handles per-document state. The compatibility bridge methods should remain for now — they'll be removed in a future task when views are migrated to use DocumentState directly.

- [ ] **Step 4: Commit any cleanup**

```bash
git add -A
git commit -m "Clean up and verify multi-document implementation"
```

---

## Future Work (not in this plan)

These items were explicitly scoped out but are natural follow-ups:

1. **Migrate views to use DocumentState directly** — remove the compatibility bridge in AppState by updating all views to receive `DocumentState` as `@EnvironmentObject`. This is a large but mechanical change.
2. **Drag-and-drop tab reordering** — allow users to reorder tabs by dragging.
3. **Recent documents list** — track previously opened files for quick re-opening.
4. **Unsaved changes warning on close** — prompt before closing a tab with unsaved changes.
