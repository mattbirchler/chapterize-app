# iCloud Sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Shows and studio episodes sync between a user's devices via the CloudKit private database, on by default, so an episode started on the Mac can be edited on iPhone and exported back on the Mac.

**Architecture:** A `CloudSyncService` wraps `CKSyncEngine` against one custom zone in the private database. Three record types: `Show`, `Episode` (audio + subtitles as CKAssets), and `Chapter` (one record per chapter, cascade-delete reference to its episode, which makes chapter-list union merging automatic). Pure logic (record mapping, conflict resolution, show dedupe, counter merge) lives in small unit-tested files; the engine wrapper stays thin. Two supporting refactors land first: session persistence splits its hot path (position and images out of session.json), and episode identity is audited so a document UUID means one episode forever.

**Tech Stack:** Swift / SwiftUI, CloudKit (`CKSyncEngine`, iOS 26 / macOS 26 targets so no availability gates), `NSUbiquitousKeyValueStore` for free-tier counters, swift-testing for unit tests.

**Spec:** `docs/superpowers/specs/2026-07-27-icloud-sync-design.md` — read it first.

## Global Constraints

- Module name is `Chapterize` — test files use `@testable import Chapterize`.
- The Xcode project uses synchronized folder groups (`PBXFileSystemSynchronizedRootGroup`): creating a `.swift` file anywhere under `ChapterPod/` or `ChapterPodTests/` adds it to the build automatically. Do NOT edit `project.pbxproj` to register files (only Task 3 touches pbxproj, for build settings).
- The project uses Swift default-MainActor isolation. New classes/structs are implicitly `@MainActor`. CPU-heavy or blocking work off the main actor needs `nonisolated` + `@concurrent` (see `DocumentState.computeTint` for the house pattern).
- Never use em dashes in any user-facing string (labels, alerts, Settings copy). Rephrase instead.
- Existing print-logging style uses emoji prefixes (`📝`, `⚠️`, `🔄`). Follow it in new code.
- CloudKit container identifier: `iCloud.birchtree.ChapterPod`. Custom zone name: `ChapterPodZone`.
- Run unit tests with:
  `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
  (`ChapterPodUITests/testExample` fails on main for unrelated reasons; never run the UI test bundle to judge this work.)
- Verify compiles with:
  `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -5`
  If macOS signing fails after Task 3 (new entitlements need the App ID updated), fall back to a simulator build, which does not need provisioning:
  `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -5`
- Commit messages: plain imperative sentences matching repo history ("Split session persistence hot path"), no `feat:` prefixes.
- One commit per task step where the step says commit. Never batch multiple tasks into one commit.

---

### Task 1: DocumentSessionStore — split the session persistence hot path

Today `DocumentState.saveSession()` writes one `session.json` containing base64 episode artwork and every chapter's inline `imageData`, and the 5-second playback timer rewrites all of it. This task creates a focused store that writes small files: `session.json` (v2, no images), `artwork.img`, `chapter-images/<chapterID>.img`, and `position.json`. It reads the old v1 format transparently.

**Files:**
- Create: `ChapterPod/Services/DocumentSessionStore.swift`
- Test: `ChapterPodTests/DocumentSessionStoreTests.swift`

**Interfaces:**
- Consumes: `Chapter` (Models/Chapter.swift), `TimeInterval`.
- Produces (used by Task 2 and Task 11):
  - `struct DocumentSessionSnapshot { var originalFileName: String; var episodeTitle: String; var showName: String?; var showID: UUID?; var hasUnsavedChanges: Bool; var chapters: [Chapter]; var artwork: Data? }`
  - `struct DocumentSessionStore { let directory: URL; func save(_ snapshot: DocumentSessionSnapshot); func load() -> DocumentSessionSnapshot?; func savePlaybackPosition(_ position: TimeInterval); func loadPlaybackPosition() -> (position: TimeInterval, modifiedAt: Date)? }`

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/DocumentSessionStoreTests.swift`:

```swift
//
//  DocumentSessionStoreTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@MainActor
struct DocumentSessionStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocSessionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func roundTripsSnapshotWithImages() {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        let chapterWithImage = Chapter(startTime: 30, title: "Intro", imageData: Data([9, 9, 9]))
        let chapterPlain = Chapter(startTime: 90, title: "Topic", linkURL: URL(string: "https://example.com"))
        let snapshot = DocumentSessionSnapshot(
            originalFileName: "ep42",
            episodeTitle: "Episode 42",
            showName: "A Better Computer",
            showID: UUID(),
            hasUnsavedChanges: true,
            chapters: [chapterWithImage, chapterPlain],
            artwork: Data([1, 2, 3, 4])
        )
        store.save(snapshot)

        let loaded = store.load()
        #expect(loaded?.episodeTitle == "Episode 42")
        #expect(loaded?.showName == "A Better Computer")
        #expect(loaded?.showID == snapshot.showID)
        #expect(loaded?.hasUnsavedChanges == true)
        #expect(loaded?.artwork == Data([1, 2, 3, 4]))
        #expect(loaded?.chapters.count == 2)
        #expect(loaded?.chapters[0].imageData == Data([9, 9, 9]))
        #expect(loaded?.chapters[1].linkURL?.absoluteString == "https://example.com")
    }

    @Test func sessionJSONContainsNoImageBytes() throws {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        let bigImage = Data(repeating: 7, count: 50_000)
        let snapshot = DocumentSessionSnapshot(
            originalFileName: "f", episodeTitle: "t", showName: nil, showID: nil,
            hasUnsavedChanges: false,
            chapters: [Chapter(startTime: 0, title: "c", imageData: bigImage)],
            artwork: bigImage
        )
        store.save(snapshot)
        let sessionData = try Data(contentsOf: dir.appendingPathComponent("session.json"))
        // The whole point: session.json stays tiny because images live in files.
        #expect(sessionData.count < 2_000)
    }

    @Test func positionSavesWithoutTouchingSession() throws {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        store.save(DocumentSessionSnapshot(
            originalFileName: "f", episodeTitle: "t", showName: nil, showID: nil,
            hasUnsavedChanges: false, chapters: [], artwork: nil
        ))
        let sessionURL = dir.appendingPathComponent("session.json")
        let before = try FileManager.default.attributesOfItem(atPath: sessionURL.path)[.modificationDate] as? Date

        store.savePlaybackPosition(123.5)
        let loaded = store.loadPlaybackPosition()
        #expect(loaded?.position == 123.5)
        #expect(loaded?.modifiedAt != nil)

        let after = try FileManager.default.attributesOfItem(atPath: sessionURL.path)[.modificationDate] as? Date
        #expect(before == after)
    }

    @Test func migratesLegacyV1Session() throws {
        let dir = makeTempDir()
        let artwork = Data([5, 5, 5])
        let chapterImage = Data([8, 8])
        let chapterID = UUID()
        // Hand-built v1 session.json exactly as the old SessionData encoded it.
        let v1JSON = """
        {"originalFileName": "old-file",
         "chapters": [{"id": "\(chapterID.uuidString)", "startTime": 12, "title": "Old",
                       "imageData": "\(chapterImage.base64EncodedString())"}],
         "hasUnsavedChanges": true,
         "playbackPosition": 45.5,
         "showName": "Cozy Zone",
         "artworkBase64": "\(artwork.base64EncodedString())",
         "episodeTitle": "Old Episode"}
        """
        try Data(v1JSON.utf8).write(to: dir.appendingPathComponent("session.json"))

        let store = DocumentSessionStore(directory: dir)
        let loaded = store.load()
        #expect(loaded?.episodeTitle == "Old Episode")
        #expect(loaded?.originalFileName == "old-file")
        #expect(loaded?.showName == "Cozy Zone")
        #expect(loaded?.artwork == artwork)
        #expect(loaded?.chapters.first?.imageData == chapterImage)
        #expect(loaded?.hasUnsavedChanges == true)
        // v1 playbackPosition carries over even though position.json does not exist yet.
        #expect(store.loadPlaybackPosition()?.position == 45.5)
    }

    @Test func loadReturnsNilWhenNoSession() {
        let store = DocumentSessionStore(directory: makeTempDir())
        #expect(store.load() == nil)
        #expect(store.loadPlaybackPosition() == nil)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentSessionStoreTests 2>&1 | tail -20`
Expected: BUILD FAILS with "cannot find 'DocumentSessionStore' in scope".

- [ ] **Step 3: Implement DocumentSessionStore**

Create `ChapterPod/Services/DocumentSessionStore.swift`:

```swift
//
//  DocumentSessionStore.swift
//  ChapterPod
//

import Foundation

/// What a document needs to survive relaunch, minus the audio file itself.
struct DocumentSessionSnapshot {
    var originalFileName: String
    var episodeTitle: String
    var showName: String?
    var showID: UUID?
    var hasUnsavedChanges: Bool
    /// Chapters with imageData populated.
    var chapters: [Chapter]
    var artwork: Data?
}

/// Persists a document's session into its working directory as small files:
/// session.json (metadata + chapters, no image bytes), artwork.img,
/// chapter-images/<chapterID>.img, and position.json. Reads the legacy v1
/// session.json (inline base64 images, playbackPosition field) transparently.
///
/// Split this way so the 5-second playback position autosave writes a
/// ~100 byte file instead of re-encoding megabytes of artwork, and so the
/// sync layer can dirty exactly what changed.
struct DocumentSessionStore {
    let directory: URL

    private var sessionURL: URL { directory.appendingPathComponent("session.json") }
    private var artworkURL: URL { directory.appendingPathComponent("artwork.img") }
    private var positionURL: URL { directory.appendingPathComponent("position.json") }
    private var chapterImagesDir: URL { directory.appendingPathComponent("chapter-images") }

    // MARK: - Wire formats

    /// v2 session.json. `version` distinguishes it from v1, which had no such field.
    private struct SessionV2: Codable {
        var version: Int = 2
        var originalFileName: String
        var episodeTitle: String
        var showName: String?
        var showID: UUID?
        var hasUnsavedChanges: Bool
        var chapters: [ChapterV2]
    }

    /// Chapter minus image bytes; `hasImage` says whether chapter-images/<id>.img exists.
    private struct ChapterV2: Codable {
        var id: UUID
        var startTime: TimeInterval
        var title: String
        var linkURL: URL?
        var hasImage: Bool
    }

    /// The legacy format written by DocumentState.SessionData before this store existed.
    private struct SessionV1: Codable {
        let originalFileName: String
        let chapters: [Chapter]
        let hasUnsavedChanges: Bool
        var playbackPosition: TimeInterval = 0
        var showName: String?
        var artworkBase64: String?
        var showID: UUID?
        var episodeTitle: String?
    }

    private struct PositionFile: Codable {
        var position: TimeInterval
        var modifiedAt: Date
    }

    // MARK: - Save

    func save(_ snapshot: DocumentSessionSnapshot) {
        let fm = FileManager.default
        try? fm.createDirectory(at: chapterImagesDir, withIntermediateDirectories: true)

        var chapterRecords: [ChapterV2] = []
        var liveImageNames = Set<String>()
        for chapter in snapshot.chapters {
            let imageURL = chapterImagesDir.appendingPathComponent("\(chapter.id.uuidString).img")
            if let imageData = chapter.imageData {
                try? imageData.write(to: imageURL)
                liveImageNames.insert(imageURL.lastPathComponent)
            } else {
                try? fm.removeItem(at: imageURL)
            }
            chapterRecords.append(ChapterV2(
                id: chapter.id, startTime: chapter.startTime, title: chapter.title,
                linkURL: chapter.linkURL, hasImage: chapter.imageData != nil
            ))
        }
        // Drop images for chapters that no longer exist.
        if let existing = try? fm.contentsOfDirectory(atPath: chapterImagesDir.path) {
            for name in existing where !liveImageNames.contains(name) {
                try? fm.removeItem(at: chapterImagesDir.appendingPathComponent(name))
            }
        }

        if let artwork = snapshot.artwork {
            try? artwork.write(to: artworkURL)
        } else {
            try? fm.removeItem(at: artworkURL)
        }

        let session = SessionV2(
            originalFileName: snapshot.originalFileName,
            episodeTitle: snapshot.episodeTitle,
            showName: snapshot.showName,
            showID: snapshot.showID,
            hasUnsavedChanges: snapshot.hasUnsavedChanges,
            chapters: chapterRecords
        )
        do {
            let data = try JSONEncoder().encode(session)
            try data.write(to: sessionURL)
        } catch {
            print("⚠️ [DocumentSessionStore] Failed to save session: \(error)")
        }
    }

    func savePlaybackPosition(_ position: TimeInterval) {
        let file = PositionFile(position: position, modifiedAt: Date())
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: positionURL)
        }
    }

    // MARK: - Load

    func load() -> DocumentSessionSnapshot? {
        guard let data = try? Data(contentsOf: sessionURL) else { return nil }

        if let v2 = try? JSONDecoder().decode(SessionV2.self, from: data), v2.version >= 2 {
            let chapters = v2.chapters.map { record in
                Chapter(
                    id: record.id, startTime: record.startTime, title: record.title,
                    imageData: record.hasImage
                        ? try? Data(contentsOf: chapterImagesDir.appendingPathComponent("\(record.id.uuidString).img"))
                        : nil,
                    linkURL: record.linkURL
                )
            }
            return DocumentSessionSnapshot(
                originalFileName: v2.originalFileName,
                episodeTitle: v2.episodeTitle,
                showName: v2.showName,
                showID: v2.showID,
                hasUnsavedChanges: v2.hasUnsavedChanges,
                chapters: chapters,
                artwork: try? Data(contentsOf: artworkURL)
            )
        }

        // v1 fallback: everything inline. Migrate position to position.json so
        // later loadPlaybackPosition() calls find it.
        guard let v1 = try? JSONDecoder().decode(SessionV1.self, from: data) else { return nil }
        if loadPlaybackPosition() == nil, v1.playbackPosition > 0 {
            savePlaybackPosition(v1.playbackPosition)
        }
        return DocumentSessionSnapshot(
            originalFileName: v1.originalFileName,
            episodeTitle: v1.episodeTitle ?? v1.originalFileName,
            showName: v1.showName,
            showID: v1.showID,
            hasUnsavedChanges: v1.hasUnsavedChanges,
            chapters: v1.chapters,
            artwork: v1.artworkBase64.flatMap { Data(base64Encoded: $0) }
        )
    }

    func loadPlaybackPosition() -> (position: TimeInterval, modifiedAt: Date)? {
        guard let data = try? Data(contentsOf: positionURL),
              let file = try? JSONDecoder().decode(PositionFile.self, from: data) else { return nil }
        return (file.position, file.modifiedAt)
    }
}
```

Note on the v2-decode guard: Swift's synthesized `Decodable` does NOT apply property default values on missing keys, so decoding a v1 payload as `SessionV2` throws `keyNotFound` for `version` and falls through to the v1 path. The tests cover both directions.

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentSessionStoreTests 2>&1 | tail -20`
Expected: all 5 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Services/DocumentSessionStore.swift ChapterPodTests/DocumentSessionStoreTests.swift
git commit -m "Add DocumentSessionStore splitting session persistence into small files"
```

---

### Task 2: Adopt DocumentSessionStore in DocumentState

Swap `DocumentState`'s private `SessionData` plumbing for the new store, keeping the public API (`saveSession`, `restoreSession`, `savePlaybackPosition`) identical. Also audit that a document UUID always means one episode (the spec's "stable episode identity").

**Files:**
- Modify: `ChapterPod/DocumentState.swift` (the `// MARK: - Session Persistence` block, lines ~242-320)
- Test: `ChapterPodTests/DocumentStateTests.swift` (existing file; add one test)

**Interfaces:**
- Consumes: `DocumentSessionStore`, `DocumentSessionSnapshot` (Task 1).
- Produces: unchanged `DocumentState` public API. Later tasks rely on `DocumentState.sessionStore` being available as `private let sessionStore: DocumentSessionStore` and on `savedPlaybackPosition` behavior staying the same.

- [ ] **Step 1: Audit episode identity**

Run: `grep -rn "loadAudioFile(from" ChapterPod/ --include=*.swift | grep -v "func loadAudioFile"`
Expected: every call site is either `AppState.addDocument(from:)` (which always gets a fresh `DocumentState` via `addDocumentSmartly()`) or forwards to it (`AppState.loadAudioFile`). If you find a call site that invokes `someDocument.loadAudioFile(...)` on a document that may already have an episode, reroute it through `AppState.addDocument(from:)` and note it in the commit message. (As of planning, no such site exists: identity is already stable; this step just proves it.)

- [ ] **Step 2: Add the failing regression test**

Append to the existing struct in `ChapterPodTests/DocumentStateTests.swift` (match its existing style; it is XCTest, so use XCTest assertions there — check the top of the file; if it is XCTest, write this as an XCTest method):

```swift
func testSessionRoundTripSurvivesStoreRewrite() throws {
    // Write a legacy v1 session by hand into a fresh document directory,
    // then confirm restoreSession still surfaces title, chapters, and position.
    let doc = DocumentState()
    defer { doc.clearWorkingDirectory() }
    let v1JSON = """
    {"originalFileName": "legacy", "chapters": [{"id": "\(UUID().uuidString)",
     "startTime": 5, "title": "One"}], "hasUnsavedChanges": true,
     "playbackPosition": 60.0, "episodeTitle": "Legacy Title"}
    """
    try Data(v1JSON.utf8).write(to: doc.workingDirectory.appendingPathComponent("session.json"))
    // restoreSession requires current.mp3 to exist; give it a stub so the
    // guard passes. ID3 read of a stub fails, which is the restore-failure
    // path, so instead only assert the store-level read here:
    let store = DocumentSessionStore(directory: doc.workingDirectory)
    let snapshot = store.load()
    XCTAssertEqual(snapshot?.episodeTitle, "Legacy Title")
    XCTAssertEqual(snapshot?.chapters.count, 1)
    XCTAssertEqual(store.loadPlaybackPosition()?.position, 60.0)
}
```

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentStateTests 2>&1 | tail -20`
Expected: PASS already (it exercises Task 1 code). It exists as a guard for the next step's rewiring.

- [ ] **Step 3: Rewire DocumentState**

In `ChapterPod/DocumentState.swift`:

1. Add below `private var waveformURL` (~line 133):

```swift
    private var sessionStore: DocumentSessionStore {
        DocumentSessionStore(directory: workingDirectory)
    }
```

2. Delete the whole `private struct SessionData` (lines ~244-256).

3. Replace `saveSession(originalFileName:)` (~lines 258-278) with:

```swift
    func saveSession(originalFileName: String? = nil) {
        guard let ep = episode else { return }
        let snapshot = DocumentSessionSnapshot(
            originalFileName: originalFileName ?? self.originalFileName ?? ep.title,
            episodeTitle: ep.title,
            showName: ep.showName,
            showID: showID,
            hasUnsavedChanges: hasUnsavedChanges,
            chapters: ep.chapters,
            artwork: ep.artwork
        )
        sessionStore.save(snapshot)
    }
```

4. Replace `savePlaybackPosition` (~lines 280-283) with:

```swift
    func savePlaybackPosition(_ position: TimeInterval) {
        savedPlaybackPosition = position
        sessionStore.savePlaybackPosition(position)
    }
```

(This is the hot-path win: the 5-second timer no longer rewrites session.json at all.)

5. Replace the body of `restoreSession()` (~lines 285-320) with:

```swift
    func restoreSession() {
        guard FileManager.default.fileExists(atPath: workingMP3URL.path),
              let session = sessionStore.load() else {
            return
        }

        do {
            var ep = try id3Service.readEpisode(from: workingMP3URL)
            ep.title = session.episodeTitle
            ep.chapters = session.chapters
            ep.showName = session.showName
            if let artwork = session.artwork {
                ep.artwork = artwork
            }

            episode = ep
            originalFileName = session.originalFileName
            hasUnsavedChanges = session.hasUnsavedChanges
            savedPlaybackPosition = sessionStore.loadPlaybackPosition()?.position ?? 0
            showID = session.showID

            restoreSubtitles()
            prepareWaveform()

            print("📝 Restored session: '\(ep.title)' with \(ep.chapters.count) chapters")
        } catch {
            print("⚠️ Failed to restore session: \(error)")
            clearWorkingDirectory()
        }
    }
```

- [ ] **Step 4: Run the full unit test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
Expected: PASS. `DocumentStateTests` and `AppStateMultiDocTests` exercise session save/restore; if any fail, the rewiring above regressed a field mapping (compare against the deleted SessionData handling).

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/DocumentState.swift ChapterPodTests/DocumentStateTests.swift
git commit -m "Route DocumentState session persistence through DocumentSessionStore"
```

---

### Task 3: iCloud entitlements and capabilities

**Files:**
- Modify: `ChapterPod/ChapterPod.entitlements` (iOS: currently an empty dict)
- Modify: `ChapterPod/ChapterPod-macOS.entitlements` (currently app group only)
- Modify: `ChapterPod.xcodeproj/project.pbxproj` (add iOS background mode build setting)

**Interfaces:**
- Produces: the CloudKit container `iCloud.birchtree.ChapterPod` and KVS entitlements that Tasks 7 and 9 require at runtime.

- [ ] **Step 1: iOS entitlements**

Replace the `<dict/>` in `ChapterPod/ChapterPod.entitlements` with:

```xml
<dict>
	<key>com.apple.developer.icloud-container-identifiers</key>
	<array>
		<string>iCloud.birchtree.ChapterPod</string>
	</array>
	<key>com.apple.developer.icloud-services</key>
	<array>
		<string>CloudKit</string>
	</array>
	<key>com.apple.developer.ubiquity-kvstore-identifier</key>
	<string>$(TeamIdentifierPrefix)$(CFBundleIdentifier)</string>
	<key>aps-environment</key>
	<string>development</string>
</dict>
```

- [ ] **Step 2: macOS entitlements**

In `ChapterPod/ChapterPod-macOS.entitlements`, add inside the existing `<dict>` (keep the app-groups entry):

```xml
	<key>com.apple.developer.icloud-container-identifiers</key>
	<array>
		<string>iCloud.birchtree.ChapterPod</string>
	</array>
	<key>com.apple.developer.icloud-services</key>
	<array>
		<string>CloudKit</string>
	</array>
	<key>com.apple.developer.ubiquity-kvstore-identifier</key>
	<string>$(TeamIdentifierPrefix)$(CFBundleIdentifier)</string>
	<key>com.apple.developer.aps-environment</key>
	<string>development</string>
</dict>
```

- [ ] **Step 3: iOS silent-push background mode**

In `ChapterPod.xcodeproj/project.pbxproj`, find the two app-target build configuration blocks (Debug and Release; they contain `CODE_SIGN_ENTITLEMENTS = ChapterPod/ChapterPod.entitlements;` around lines 436-437 and 497-498). In BOTH blocks, add alongside the other `INFOPLIST_KEY_` settings:

```
				"INFOPLIST_KEY_UIBackgroundModes[sdk=iphoneos*]" = "remote-notification";
				"INFOPLIST_KEY_UIBackgroundModes[sdk=iphonesimulator*]" = "remote-notification";
```

(The `[sdk=...]` conditionals keep `UIBackgroundModes` out of the macOS Info.plist, same pattern as the existing macOS entitlements override.)

- [ ] **Step 4: Verify it builds**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -5`
Expected: BUILD SUCCEEDED. Also try the macOS build; if codesigning rejects the new entitlements ("provisioning profile doesn't include..."), that is expected until Matt opens Xcode once with automatic signing (or runs a build with `-allowProvisioningUpdates`) so the App ID gains the iCloud + push capabilities. Note this in the final report to Matt; do not fight it from the CLI.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/ChapterPod.entitlements ChapterPod/ChapterPod-macOS.entitlements ChapterPod.xcodeproj/project.pbxproj
git commit -m "Add iCloud, CloudKit, KVS, and push entitlements on both platforms"
```

---

### Task 4: SyncRecordMapper — models to CKRecords and back

Pure mapping between app models and `CKRecord`s. No networking; fully unit-testable (CKRecord/CKAsset construction needs no account).

**Files:**
- Create: `ChapterPod/Sync/SyncSchema.swift`
- Create: `ChapterPod/Sync/SyncRecordMapper.swift`
- Test: `ChapterPodTests/SyncRecordMapperTests.swift`

**Interfaces:**
- Consumes: `Show`, `Chapter` models.
- Produces (used by Tasks 5, 8, 9, 10, 11):

```swift
enum SyncSchema {
    static let zoneID: CKRecordZone.ID          // "ChapterPodZone", default owner
    static let containerIdentifier: String       // "iCloud.birchtree.ChapterPod"
    enum RecordType { static let show = "Show"; static let episode = "Episode"; static let chapter = "Chapter" }
}

struct EpisodeSyncSnapshot {
    var episodeID: UUID
    var episodeTitle: String
    var showName: String?
    var showID: UUID?
    var originalFileName: String
    var createdAt: Date
    var playbackPosition: TimeInterval
    var positionModifiedAt: Date
    var artwork: Data?
    var audioFileURL: URL?      // nil until conversion finished; record not enqueued until set
    var subtitlesFileURL: URL?  // nil when the episode has no subtitles
}

enum SyncRecordMapper {
    static func record(for show: Show, existing: CKRecord?) -> CKRecord
    static func show(from record: CKRecord) -> Show
    static func record(for episode: EpisodeSyncSnapshot, existing: CKRecord?) -> CKRecord
    static func episodeSnapshot(from record: CKRecord) -> EpisodeSyncSnapshot   // audio/subtitles URLs point at downloaded asset files
    static func record(for chapter: Chapter, episodeID: UUID, existing: CKRecord?) -> CKRecord
    static func chapter(from record: CKRecord) -> Chapter
    static func recordID(forShow id: UUID) -> CKRecord.ID       // recordName "show-<uuid>"
    static func recordID(forEpisode id: UUID) -> CKRecord.ID    // recordName "episode-<uuid>"
    static func recordID(forChapter id: UUID) -> CKRecord.ID    // recordName "chapter-<uuid>"
    static func entityID(fromRecordName name: String) -> (type: String, id: UUID)?
}
```

Design points the implementation must honor:

- Record names are prefixed (`show-`, `episode-`, `chapter-`) so a record name alone identifies its type during deletion events, where CloudKit gives you only the ID.
- `existing: CKRecord?` lets the caller pass the server-known record (from the Task 8 catalog) so system fields/change tags survive; when nil, build a fresh `CKRecord(recordType:recordID:)`.
- Show mapping: fields `title`, `artistName`, `podcastId`, `feedURL`, `applePodcastsURL`, `spotifyURL`, `youtubeChannelURL`, `castroURL`, `dateAdded`, `sortOrder`. Artwork becomes a `CKAsset` ONLY when `show.podcastId == nil` (feed-less shows have no other artwork source). To make an asset, write the Data to a temp file under `FileManager.default.temporaryDirectory` and wrap it. `show(from:)` must set `id` from the record name and leave every cache field (`episodes`, ratings, `unseenEpisodeCount`, `lastRefreshed`, `showDescription`, `genre`, `artworkURL`) at defaults.
- Episode mapping: fields `episodeTitle`, `showName`, `showID` (uuidString), `originalFileName`, `createdAt`, `playbackPosition`, `positionModifiedAt`, assets `artwork`, `audio`, `subtitles` (each only when the source value is non-nil).
- Chapter mapping: fields `startTime`, `title`, `linkURL` (absoluteString), asset `image`, plus `episode` as `CKRecord.Reference(recordID: recordID(forEpisode: episodeID), action: .deleteSelf)` so CloudKit cascades chapter deletion when the episode record dies.

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/SyncRecordMapperTests.swift`:

```swift
//
//  SyncRecordMapperTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncRecordMapperTests {
    @Test func showRoundTrip() {
        var show = Show(title: "Comfort Zone")
        show.podcastId = "123456"
        show.artistName = "Matt and friends"
        show.feedURL = "https://example.com/feed.xml"
        show.spotifyURL = "https://open.spotify.com/show/x"
        show.castroURL = "https://castro.fm/podcast/x"
        show.sortOrder = 3
        show.episodes = [FeedEpisode(title: "cached episode")]  // cache, must not sync

        let record = SyncRecordMapper.record(for: show, existing: nil)
        #expect(record.recordType == SyncSchema.RecordType.show)
        #expect(record.recordID.recordName == "show-\(show.id.uuidString)")
        #expect(record["podcastId"] == "123456")
        // Feed-backed show: artwork must NOT be uploaded.
        #expect(record["artwork"] == nil)

        let decoded = SyncRecordMapper.show(from: record)
        #expect(decoded.id == show.id)
        #expect(decoded.title == "Comfort Zone")
        #expect(decoded.podcastId == "123456")
        #expect(decoded.spotifyURL == show.spotifyURL)
        #expect(decoded.sortOrder == 3)
        #expect(decoded.episodes.isEmpty)   // caches never travel
        #expect(decoded.ratingAverage == nil)
    }

    @Test func feedlessShowCarriesArtwork() throws {
        var show = Show(title: "Migrated Show")
        show.artworkData = Data([1, 2, 3])
        let record = SyncRecordMapper.record(for: show, existing: nil)
        let asset = try #require(record["artwork"] as? CKAsset)
        let bytes = try Data(contentsOf: try #require(asset.fileURL))
        #expect(bytes == Data([1, 2, 3]))
        let decoded = SyncRecordMapper.show(from: record)
        #expect(decoded.artworkData == Data([1, 2, 3]))
    }

    @Test func episodeRoundTrip() throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mapper-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: audioURL)
        let snapshot = EpisodeSyncSnapshot(
            episodeID: UUID(), episodeTitle: "Ep 1", showName: "Cozy Zone",
            showID: UUID(), originalFileName: "ep1-master", createdAt: Date(timeIntervalSince1970: 1000),
            playbackPosition: 88.5, positionModifiedAt: Date(timeIntervalSince1970: 2000),
            artwork: Data([4, 4]), audioFileURL: audioURL, subtitlesFileURL: nil
        )
        let record = SyncRecordMapper.record(for: snapshot, existing: nil)
        #expect(record.recordID.recordName == "episode-\(snapshot.episodeID.uuidString)")
        #expect(record["subtitles"] == nil)

        let decoded = SyncRecordMapper.episodeSnapshot(from: record)
        #expect(decoded.episodeID == snapshot.episodeID)
        #expect(decoded.episodeTitle == "Ep 1")
        #expect(decoded.showID == snapshot.showID)
        #expect(decoded.playbackPosition == 88.5)
        #expect(decoded.positionModifiedAt == Date(timeIntervalSince1970: 2000))
        #expect(decoded.artwork == Data([4, 4]))
        #expect(decoded.audioFileURL != nil)
    }

    @Test func chapterRoundTripAndCascade() throws {
        let episodeID = UUID()
        let chapter = Chapter(startTime: 42, title: "The Bit",
                              imageData: Data([7]), linkURL: URL(string: "https://b.example"))
        let record = SyncRecordMapper.record(for: chapter, episodeID: episodeID, existing: nil)
        let ref = try #require(record["episode"] as? CKRecord.Reference)
        #expect(ref.recordID.recordName == "episode-\(episodeID.uuidString)")
        #expect(ref.action == .deleteSelf)

        let decoded = SyncRecordMapper.chapter(from: record)
        #expect(decoded.id == chapter.id)
        #expect(decoded.startTime == 42)
        #expect(decoded.imageData == Data([7]))
        #expect(decoded.linkURL == chapter.linkURL)
    }

    @Test func entityIDParsing() {
        let id = UUID()
        let parsed = SyncRecordMapper.entityID(fromRecordName: "chapter-\(id.uuidString)")
        #expect(parsed?.type == SyncSchema.RecordType.chapter)
        #expect(parsed?.id == id)
        #expect(SyncRecordMapper.entityID(fromRecordName: "garbage") == nil)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/SyncRecordMapperTests 2>&1 | tail -20`
Expected: BUILD FAILS ("cannot find 'SyncRecordMapper'").

- [ ] **Step 3: Implement SyncSchema and SyncRecordMapper**

Create `ChapterPod/Sync/SyncSchema.swift`:

```swift
//
//  SyncSchema.swift
//  ChapterPod
//

import CloudKit

/// Names shared by everything that touches CloudKit. One custom zone in the
/// private database holds all three record types.
enum SyncSchema {
    static let containerIdentifier = "iCloud.birchtree.ChapterPod"
    static let zoneID = CKRecordZone.ID(zoneName: "ChapterPodZone", ownerName: CKCurrentUserDefaultName)

    enum RecordType {
        static let show = "Show"
        static let episode = "Episode"
        static let chapter = "Chapter"
    }
}
```

Create `ChapterPod/Sync/SyncRecordMapper.swift` implementing the interface exactly as specified above. Implementation notes:

- Asset helper:

```swift
    private static func asset(for data: Data) -> CKAsset {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck-asset-\(UUID().uuidString)")
        try? data.write(to: url)
        return CKAsset(fileURL: url)
    }

    private static func data(from asset: CKAsset?) -> Data? {
        guard let url = asset?.fileURL else { return nil }
        return try? Data(contentsOf: url)
    }
```

- `record(for:existing:)` pattern (same for all three types):

```swift
    static func record(for show: Show, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: RecordType.show, recordID: recordID(forShow: show.id))
        record["title"] = show.title
        record["artistName"] = show.artistName
        record["podcastId"] = show.podcastId
        record["feedURL"] = show.feedURL
        record["applePodcastsURL"] = show.applePodcastsURL
        record["spotifyURL"] = show.spotifyURL
        record["youtubeChannelURL"] = show.youtubeChannelURL
        record["castroURL"] = show.castroURL
        record["dateAdded"] = show.dateAdded
        record["sortOrder"] = show.sortOrder
        record["artwork"] = (show.podcastId == nil) ? show.artworkData.map(asset(for:)) : nil
        return record
    }
```

- `entityID(fromRecordName:)`: split on the first `-`... careful, UUID strings contain `-`. Use `hasPrefix`:

```swift
    static func entityID(fromRecordName name: String) -> (type: String, id: UUID)? {
        for (prefix, type) in [("show-", RecordType.show),
                               ("episode-", RecordType.episode),
                               ("chapter-", RecordType.chapter)] {
            if name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))) {
                return (type, id)
            }
        }
        return nil
    }
```

- `show(from:)` reads each field back (`record["sortOrder"] as? Int ?? 0`, dates as `Date`), sets `id` via `entityID`, and leaves caches at their defaults. `chapter(from:)` and `episodeSnapshot(from:)` mirror their writers; for the episode's audio/subtitles, surface `(record["audio"] as? CKAsset)?.fileURL` directly as `audioFileURL`/`subtitlesFileURL`.

- [ ] **Step 4: Run tests to verify they pass**

Run: same as Step 2. Expected: all 5 PASS.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Sync/ ChapterPodTests/SyncRecordMapperTests.swift
git commit -m "Add CloudKit record mapping for shows, episodes, and chapters"
```

---

### Task 5: SyncConflictResolver

Pure conflict policy: given the server's record, our local record, and which keys this device changed, produce the record to retry with. Playback position resolves by `positionModifiedAt`, everything else by "re-apply exactly the keys we changed on top of the server record".

**Files:**
- Create: `ChapterPod/Sync/SyncConflictResolver.swift`
- Test: `ChapterPodTests/SyncConflictResolverTests.swift`

**Interfaces:**
- Consumes: `CKRecord`.
- Produces (used by Task 9):

```swift
enum SyncConflictResolver {
    /// Returns the record to retry saving: the server record with our locally
    /// changed keys re-applied. Position keys are special-cased: local
    /// position wins only if our positionModifiedAt is newer than the server's.
    static func resolve(serverRecord: CKRecord, localRecord: CKRecord, locallyChangedKeys: Set<String>) -> CKRecord
}
```

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/SyncConflictResolverTests.swift`:

```swift
//
//  SyncConflictResolverTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncConflictResolverTests {
    private func makeRecords() -> (server: CKRecord, local: CKRecord) {
        let id = CKRecord.ID(recordName: "episode-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)
        let server = CKRecord(recordType: SyncSchema.RecordType.episode, recordID: id)
        let local = CKRecord(recordType: SyncSchema.RecordType.episode, recordID: id)
        return (server, local)
    }

    @Test func reappliesOnlyLocallyChangedKeys() {
        let (server, local) = makeRecords()
        server["episodeTitle"] = "Server Title"
        server["showName"] = "Server Show"
        local["episodeTitle"] = "Local Title"
        local["showName"] = "Local Show"

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local, locallyChangedKeys: ["episodeTitle"]
        )
        #expect(merged["episodeTitle"] == "Local Title")   // we changed it: ours wins
        #expect(merged["showName"] == "Server Show")       // we did not: server wins
    }

    @Test func newerLocalPositionWins() {
        let (server, local) = makeRecords()
        server["playbackPosition"] = 100.0
        server["positionModifiedAt"] = Date(timeIntervalSince1970: 1000)
        local["playbackPosition"] = 200.0
        local["positionModifiedAt"] = Date(timeIntervalSince1970: 2000)

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local,
            locallyChangedKeys: ["playbackPosition", "positionModifiedAt"]
        )
        #expect(merged["playbackPosition"] == 200.0)
    }

    @Test func newerServerPositionWinsEvenWhenLocallyChanged() {
        let (server, local) = makeRecords()
        server["playbackPosition"] = 100.0
        server["positionModifiedAt"] = Date(timeIntervalSince1970: 5000)
        local["playbackPosition"] = 200.0
        local["positionModifiedAt"] = Date(timeIntervalSince1970: 2000)

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local,
            locallyChangedKeys: ["playbackPosition", "positionModifiedAt"]
        )
        #expect(merged["playbackPosition"] == 100.0)
        #expect(merged["positionModifiedAt"] as? Date == Date(timeIntervalSince1970: 5000))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/SyncConflictResolverTests 2>&1 | tail -20`
Expected: BUILD FAILS ("cannot find 'SyncConflictResolver'").

- [ ] **Step 3: Implement**

Create `ChapterPod/Sync/SyncConflictResolver.swift`:

```swift
//
//  SyncConflictResolver.swift
//  ChapterPod
//

import CloudKit

/// Merge policy for CloudKit save conflicts. The server record is the base
/// (its change tag lets the retry succeed); we lay our own edits back on top.
enum SyncConflictResolver {
    private static let positionKeys: Set<String> = ["playbackPosition", "positionModifiedAt"]

    static func resolve(serverRecord: CKRecord, localRecord: CKRecord, locallyChangedKeys: Set<String>) -> CKRecord {
        for key in locallyChangedKeys where !positionKeys.contains(key) {
            serverRecord[key] = localRecord[key]
        }

        if locallyChangedKeys.contains("playbackPosition") {
            let serverStamp = serverRecord["positionModifiedAt"] as? Date ?? .distantPast
            let localStamp = localRecord["positionModifiedAt"] as? Date ?? .distantPast
            if localStamp > serverStamp {
                serverRecord["playbackPosition"] = localRecord["playbackPosition"]
                serverRecord["positionModifiedAt"] = localRecord["positionModifiedAt"]
            }
        }
        return serverRecord
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: same as Step 2. Expected: 3 PASS.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Sync/SyncConflictResolver.swift ChapterPodTests/SyncConflictResolverTests.swift
git commit -m "Add CloudKit conflict resolution with newest-wins playback position"
```

---

### Task 6: ShowDeduplicator — first-sync merge of show lists

When sync first runs, both devices may already have the same show under different UUIDs. This pure function decides what to do with each local show given the remote set.

**Files:**
- Create: `ChapterPod/Sync/ShowDeduplicator.swift`
- Test: `ChapterPodTests/ShowDeduplicatorTests.swift`

**Interfaces:**
- Consumes: `Show`.
- Produces (used by Task 10):

```swift
enum ShowDeduplicator {
    struct Resolution {
        /// Local shows with no remote counterpart: upload as new records.
        var toUpload: [Show]
        /// Local show replaced by a remote twin: (localID that died, merged show
        /// carrying the remote id). Callers must remap DocumentState.showID
        /// from localID to merged.id and save the merged show back to CloudKit
        /// if mergedNeedsUpload is true for that pair.
        var merged: [(localID: UUID, merged: Show, mergedNeedsUpload: Bool)]
    }

    /// Match rule: same podcastId when both have one; feed-less shows match by
    /// exact title. Merged identity is always the REMOTE record's id (it is
    /// already in CloudKit; re-keying the local one is cheap since nothing
    /// references show UUIDs except DocumentState.showID).
    /// Field merge: earlier dateAdded wins; manual URLs (spotify, youtube,
    /// castro) take the non-nil side, remote side when both are non-nil.
    static func resolve(localShows: [Show], remoteShows: [Show]) -> Resolution
}
```

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/ShowDeduplicatorTests.swift`:

```swift
//
//  ShowDeduplicatorTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@MainActor
struct ShowDeduplicatorTests {
    @Test func matchesByPodcastIdAndKeepsRemoteIdentity() {
        var local = Show(title: "Comfort Zone")
        local.podcastId = "123"
        local.dateAdded = Date(timeIntervalSince1970: 100)   // older
        local.spotifyURL = "https://spotify.example/local"

        var remote = Show(title: "Comfort Zone!")
        remote.podcastId = "123"
        remote.dateAdded = Date(timeIntervalSince1970: 200)
        remote.youtubeChannelURL = "https://youtube.example/remote"

        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.toUpload.isEmpty)
        #expect(resolution.merged.count == 1)
        let pair = resolution.merged[0]
        #expect(pair.localID == local.id)
        #expect(pair.merged.id == remote.id)                       // remote identity survives
        #expect(pair.merged.dateAdded == local.dateAdded)          // earlier date wins
        #expect(pair.merged.spotifyURL == local.spotifyURL)        // union of manual URLs
        #expect(pair.merged.youtubeChannelURL == remote.youtubeChannelURL)
        #expect(pair.mergedNeedsUpload == true)                    // local contributed fields
    }

    @Test func remoteWinsWhenBothSetAManualURL() {
        var local = Show(title: "S"); local.podcastId = "1"
        local.castroURL = "https://castro.example/local"
        var remote = Show(title: "S"); remote.podcastId = "1"
        remote.castroURL = "https://castro.example/remote"
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged[0].merged.castroURL == "https://castro.example/remote")
    }

    @Test func feedlessShowsMatchByTitle() {
        let local = Show(title: "My Old Show")
        let remote = Show(title: "My Old Show")
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged.count == 1)
        #expect(resolution.merged[0].merged.id == remote.id)
    }

    @Test func unmatchedLocalShowsUpload() {
        var local = Show(title: "Only Here"); local.podcastId = "9"
        var remote = Show(title: "Only There"); remote.podcastId = "8"
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.toUpload.map(\.id) == [local.id])
        #expect(resolution.merged.isEmpty)
    }

    @Test func identicalPairNeedsNoReupload() {
        var remote = Show(title: "Same"); remote.podcastId = "5"
        remote.dateAdded = Date(timeIntervalSince1970: 50)
        var local = remote; local.id = UUID()   // same content, different local id
        local.dateAdded = Date(timeIntervalSince1970: 60)  // later; remote's earlier date already wins
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged[0].mergedNeedsUpload == false)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ShowDeduplicatorTests 2>&1 | tail -20`
Expected: BUILD FAILS.

- [ ] **Step 3: Implement**

Create `ChapterPod/Sync/ShowDeduplicator.swift`:

```swift
//
//  ShowDeduplicator.swift
//  ChapterPod
//

import Foundation

/// First-sync reconciliation between a device's pre-sync show list and the
/// shows already in CloudKit.
enum ShowDeduplicator {
    struct Resolution {
        var toUpload: [Show] = []
        var merged: [(localID: UUID, merged: Show, mergedNeedsUpload: Bool)] = []
    }

    static func resolve(localShows: [Show], remoteShows: [Show]) -> Resolution {
        var resolution = Resolution()

        for local in localShows {
            let twin = remoteShows.first { remote in
                if let localFeed = local.podcastId, let remoteFeed = remote.podcastId {
                    return localFeed == remoteFeed
                }
                if local.podcastId == nil && remote.podcastId == nil {
                    return local.title == remote.title
                }
                return false
            }
            guard let remote = twin else {
                resolution.toUpload.append(local)
                continue
            }

            var merged = remote
            var changedRemote = false
            if local.dateAdded < merged.dateAdded {
                merged.dateAdded = local.dateAdded
                changedRemote = true
            }
            for keyPath in [\Show.spotifyURL, \Show.youtubeChannelURL, \Show.castroURL] {
                if merged[keyPath: keyPath] == nil, let localValue = local[keyPath: keyPath] {
                    merged[keyPath: keyPath] = localValue
                    changedRemote = true
                }
            }
            resolution.merged.append((localID: local.id, merged: merged, mergedNeedsUpload: changedRemote))
        }
        return resolution
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: same as Step 2. Expected: 5 PASS.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Sync/ShowDeduplicator.swift ChapterPodTests/ShowDeduplicatorTests.swift
git commit -m "Add first-sync show deduplication by feed identity"
```

---

### Task 7: Shared free-tier counters via iCloud key-value store

**Files:**
- Create: `ChapterPod/Sync/SyncedCounters.swift`
- Modify: `ChapterPod/Services/PurchaseManager.swift` (init, `incrementExportCount`, `incrementTranscriptionCount`)
- Test: `ChapterPodTests/SyncedCountersTests.swift`

**Interfaces:**
- Produces (used by PurchaseManager):

```swift
protocol KeyValueSyncStore: AnyObject {
    func longLong(forKey key: String) -> Int64
    func set(_ value: Int64, forKey key: String)
    func synchronize() -> Bool
}
extension NSUbiquitousKeyValueStore: KeyValueSyncStore {}

final class SyncedCounters {   // implicitly @MainActor
    init(store: KeyValueSyncStore = NSUbiquitousKeyValueStore.default, defaults: UserDefaults = .standard)
    /// max(local UserDefaults, iCloud KVS); writes the max back to both sides.
    func mergedCount(defaultsKey: String, cloudKey: String) -> Int
    /// Bumps both sides to newCount if it is higher than what they hold.
    func recordCount(_ newCount: Int, defaultsKey: String, cloudKey: String)
    /// Fires when iCloud pushes external KVS changes; caller re-reads counts.
    var onExternalChange: (() -> Void)?
}
```

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/SyncedCountersTests.swift`:

```swift
//
//  SyncedCountersTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

// nonisolated to satisfy the nonisolated protocol under default-MainActor isolation.
nonisolated final class FakeKVS: KeyValueSyncStore {
    var storage: [String: Int64] = [:]
    func longLong(forKey key: String) -> Int64 { storage[key] ?? 0 }
    func set(_ value: Int64, forKey key: String) { storage[key] = value }
    func synchronize() -> Bool { true }
}

@MainActor
struct SyncedCountersTests {
    private func makeDefaults() -> UserDefaults {
        let name = "SyncedCountersTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func mergedCountTakesTheMax() {
        let kvs = FakeKVS()
        let defaults = makeDefaults()
        defaults.set(2, forKey: "count")
        kvs.storage["cloud.count"] = 4

        let counters = SyncedCounters(store: kvs, defaults: defaults)
        #expect(counters.mergedCount(defaultsKey: "count", cloudKey: "cloud.count") == 4)
        // Both sides now hold the max.
        #expect(defaults.integer(forKey: "count") == 4)
        #expect(kvs.storage["cloud.count"] == 4)
    }

    @Test func recordCountRaisesBothSides() {
        let kvs = FakeKVS()
        let defaults = makeDefaults()
        let counters = SyncedCounters(store: kvs, defaults: defaults)
        counters.recordCount(3, defaultsKey: "count", cloudKey: "cloud.count")
        #expect(defaults.integer(forKey: "count") == 3)
        #expect(kvs.storage["cloud.count"] == 3)
        // A stale lower write never lowers the stored value.
        counters.recordCount(1, defaultsKey: "count", cloudKey: "cloud.count")
        #expect(kvs.storage["cloud.count"] == 3)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/SyncedCountersTests 2>&1 | tail -20`
Expected: BUILD FAILS.

- [ ] **Step 3: Implement SyncedCounters**

Create `ChapterPod/Sync/SyncedCounters.swift`:

```swift
//
//  SyncedCounters.swift
//  ChapterPod
//

import Foundation

/// Seam over NSUbiquitousKeyValueStore so tests can fake iCloud KVS.
/// `nonisolated` because the project uses default-MainActor isolation and
/// NSUbiquitousKeyValueStore (a nonisolated ObjC class) must conform.
nonisolated protocol KeyValueSyncStore: AnyObject {
    func longLong(forKey key: String) -> Int64
    func set(_ value: Int64, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: KeyValueSyncStore {}

/// Free-tier counters shared across the user's devices. Merge rule is max():
/// counts only ever go up, so the largest value anywhere is the truth.
final class SyncedCounters {
    private let store: KeyValueSyncStore
    private let defaults: UserDefaults
    var onExternalChange: (() -> Void)?

    init(store: KeyValueSyncStore = NSUbiquitousKeyValueStore.default, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        if let ubiquitous = store as? NSUbiquitousKeyValueStore {
            NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: ubiquitous, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.onExternalChange?() }
            }
            ubiquitous.synchronize()
        }
    }

    func mergedCount(defaultsKey: String, cloudKey: String) -> Int {
        let local = defaults.integer(forKey: defaultsKey)
        let cloud = Int(store.longLong(forKey: cloudKey))
        let merged = max(local, cloud)
        if merged != local { defaults.set(merged, forKey: defaultsKey) }
        if merged != cloud {
            store.set(Int64(merged), forKey: cloudKey)
            store.synchronize()
        }
        return merged
    }

    func recordCount(_ newCount: Int, defaultsKey: String, cloudKey: String) {
        if newCount > defaults.integer(forKey: defaultsKey) {
            defaults.set(newCount, forKey: defaultsKey)
        }
        if Int64(newCount) > store.longLong(forKey: cloudKey) {
            store.set(Int64(newCount), forKey: cloudKey)
            store.synchronize()
        }
    }
}
```

- [ ] **Step 4: Wire into PurchaseManager**

In `ChapterPod/Services/PurchaseManager.swift`:

1. Add stored properties near the key constants (~line 35):

```swift
    private let counters: SyncedCounters
    private let cloudExportCountKey = "cloud.exportCount"
    private let cloudTranscriptionCountKey = "cloud.transcriptionCount"
```

2. Replace `init()` (~lines 58-62) with:

```swift
    init(counters: SyncedCounters = SyncedCounters()) {
        self.counters = counters
        exportCount = counters.mergedCount(defaultsKey: exportCountKey, cloudKey: cloudExportCountKey)
        transcriptionCount = counters.mergedCount(defaultsKey: transcriptionCountKey, cloudKey: cloudTranscriptionCountKey)
        transactionListener = listenForTransactions()
        counters.onExternalChange = { [weak self] in
            guard let self else { return }
            self.exportCount = self.counters.mergedCount(
                defaultsKey: self.exportCountKey, cloudKey: self.cloudExportCountKey)
            self.transcriptionCount = self.counters.mergedCount(
                defaultsKey: self.transcriptionCountKey, cloudKey: self.cloudTranscriptionCountKey)
        }
    }
```

3. Replace the two increment methods (~lines 173-185) with:

```swift
    func incrementExportCount() {
        guard !isUnlocked else { return }
        exportCount += 1
        counters.recordCount(exportCount, defaultsKey: exportCountKey, cloudKey: cloudExportCountKey)
    }

    func incrementTranscriptionCount() {
        guard !isUnlocked else { return }
        transcriptionCount += 1
        counters.recordCount(transcriptionCount, defaultsKey: transcriptionCountKey, cloudKey: cloudTranscriptionCountKey)
    }
```

- [ ] **Step 5: Run the full unit suite and commit**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
Expected: PASS.

```bash
git add ChapterPod/Sync/SyncedCounters.swift ChapterPod/Services/PurchaseManager.swift ChapterPodTests/SyncedCountersTests.swift
git commit -m "Share free-tier export and transcription counts across devices via iCloud KVS"
```

---

### Task 8: SyncCatalog — engine state and server record memory

CKSyncEngine hands us opaque state to persist, and conflict-free re-saves require remembering each record's server system fields. This store holds both, in `Application Support/ChapterPod/Sync/`.

**Files:**
- Create: `ChapterPod/Sync/SyncCatalog.swift`
- Test: `ChapterPodTests/SyncCatalogTests.swift`

**Interfaces:**
- Consumes: `CKRecord` (archives via `encodeSystemFields(with:)`).
- Produces (used by Task 9):

```swift
final class SyncCatalog {   // implicitly @MainActor
    init(directory: URL? = nil)   // default: Application Support/ChapterPod/Sync
    var engineState: Data? { get set }                     // persisted immediately on set
    func rememberServerRecord(_ record: CKRecord)          // stores system fields keyed by recordName
    func serverRecord(forRecordName name: String) -> CKRecord?   // rebuilt via CKRecord(coder:)
    func forgetRecord(recordName: String)
    /// recordNames this device has ever synced; used to detect "first sync" and
    /// to know which local entities already have cloud records.
    func knownRecordNames() -> Set<String>
    func removeAll()                                       // for account switch / toggle-off reset
}
```

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/SyncCatalogTests.swift`:

```swift
//
//  SyncCatalogTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncCatalogTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncCatalogTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func persistsEngineStateAcrossInstances() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        catalog.engineState = Data([1, 2, 3])
        let catalog2 = SyncCatalog(directory: dir)
        #expect(catalog2.engineState == Data([1, 2, 3]))
    }

    @Test func remembersServerRecords() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let recordID = CKRecord.ID(recordName: "show-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)
        let record = CKRecord(recordType: SyncSchema.RecordType.show, recordID: recordID)
        catalog.rememberServerRecord(record)

        let reloaded = SyncCatalog(directory: dir)
        let restored = reloaded.serverRecord(forRecordName: recordID.recordName)
        #expect(restored?.recordID == recordID)
        #expect(restored?.recordType == SyncSchema.RecordType.show)
        #expect(reloaded.knownRecordNames() == [recordID.recordName])

        reloaded.forgetRecord(recordName: recordID.recordName)
        #expect(reloaded.serverRecord(forRecordName: recordID.recordName) == nil)
        #expect(reloaded.knownRecordNames().isEmpty)
    }

    @Test func removeAllClearsEverything() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        catalog.engineState = Data([9])
        catalog.rememberServerRecord(CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: CKRecord.ID(recordName: "episode-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)))
        catalog.removeAll()
        #expect(catalog.engineState == nil)
        #expect(catalog.knownRecordNames().isEmpty)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/SyncCatalogTests 2>&1 | tail -20`
Expected: BUILD FAILS.

- [ ] **Step 3: Implement**

Create `ChapterPod/Sync/SyncCatalog.swift`:

```swift
//
//  SyncCatalog.swift
//  ChapterPod
//

import Foundation
import CloudKit

/// On-disk memory for the sync engine: CKSyncEngine's opaque state blob plus
/// each synced record's system fields (change tags), which we need to build
/// conflict-free saves. Lives beside, not inside, the working copies.
final class SyncCatalog {
    private let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("engine-state.bin") }
    private var recordsURL: URL { directory.appendingPathComponent("server-records.json") }

    /// recordName -> archived system fields
    private var systemFields: [String: Data] = [:]

    init(directory: URL? = nil) {
        let dir = directory ?? {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ChapterPod").appendingPathComponent("Sync")
        }()
        self.directory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: recordsURL),
           let decoded = try? JSONDecoder().decode([String: Data].self, from: data) {
            systemFields = decoded
        }
    }

    var engineState: Data? {
        get { try? Data(contentsOf: stateURL) }
        set {
            if let newValue {
                try? newValue.write(to: stateURL)
            } else {
                try? FileManager.default.removeItem(at: stateURL)
            }
        }
    }

    func rememberServerRecord(_ record: CKRecord) {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        systemFields[record.recordID.recordName] = archiver.encodedData
        persistRecords()
    }

    func serverRecord(forRecordName name: String) -> CKRecord? {
        guard let data = systemFields[name],
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        return CKRecord(coder: unarchiver)
    }

    func forgetRecord(recordName: String) {
        systemFields.removeValue(forKey: recordName)
        persistRecords()
    }

    func knownRecordNames() -> Set<String> {
        Set(systemFields.keys)
    }

    func removeAll() {
        systemFields = [:]
        engineState = nil
        try? FileManager.default.removeItem(at: recordsURL)
    }

    private func persistRecords() {
        if let data = try? JSONEncoder().encode(systemFields) {
            try? data.write(to: recordsURL)
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: same as Step 2. Expected: 3 PASS.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Sync/SyncCatalog.swift ChapterPodTests/SyncCatalogTests.swift
git commit -m "Add sync catalog persisting engine state and server record change tags"
```

---

### Task 9: CloudSyncService — the CKSyncEngine wrapper

The engine wrapper. Deliberately thin: mapping, conflict, dedupe, and catalog logic already exist and are tested; this class glues them to `CKSyncEngine` and to two protocols the app layer implements in Task 10/11. No unit tests for this file (it needs a live container); its logic surface is kept minimal instead, and Task 13's manual script covers it end to end.

**Files:**
- Create: `ChapterPod/Sync/CloudSyncService.swift`

**Interfaces:**
- Consumes: `SyncSchema`, `SyncRecordMapper`, `SyncConflictResolver`, `SyncCatalog`, `EpisodeSyncSnapshot`.
- Produces (Tasks 10 and 11 implement `SyncDataSource`/`SyncChangeApplier` and call the notify methods):

```swift
/// What the app gives the engine when it needs full records to upload.
@MainActor protocol SyncDataSource: AnyObject {
    func show(id: UUID) -> Show?
    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot?
    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)?
    /// Everything that should exist in CloudKit, for first-sync upload.
    func allShowIDs() -> [UUID]
    func allEpisodeIDs() -> [UUID]
    func allChapterIDs(episodeID: UUID) -> [UUID]
}

/// How fetched remote changes land in the app.
@MainActor protocol SyncChangeApplier: AnyObject {
    func applyRemoteShow(_ show: Show)
    func applyRemoteShowDeletion(id: UUID)
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot)
    func applyRemoteEpisodeDeletion(id: UUID)
    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID)
    func applyRemoteChapterDeletion(id: UUID)
    /// Called once after the first-ever fetch completes so the applier can run
    /// ShowDeduplicator and enqueue the initial library upload.
    func initialFetchDidComplete()
    func syncDidReportQuotaExceeded()
}

final class CloudSyncService: ObservableObject {   // implicitly @MainActor
    static let syncEnabledKey = "iCloudSyncEnabled"
    @Published private(set) var accountStatus: CKAccountStatus
    @Published private(set) var isQuotaExceeded: Bool
    weak var dataSource: SyncDataSource?
    weak var applier: SyncChangeApplier?

    var isEnabled: Bool { get }        // UserDefaults, default true, false in ScreenshotDemo
    func setEnabled(_ enabled: Bool)   // start/stop + persist
    func startIfEnabled()

    // Local-change notifications (no-ops when disabled/stopped):
    func showChanged(_ id: UUID)
    func showDeleted(_ id: UUID)
    func episodeChanged(_ id: UUID)
    func episodeDeleted(_ id: UUID)
    func chapterChanged(_ id: UUID)
    func chapterDeleted(_ id: UUID)
    /// Throttled internally: forwards to episodeChanged at most every 30s per
    /// episode, always on `force` (pause / background).
    func playbackPositionChanged(episodeID: UUID, force: Bool)
}
```

- [ ] **Step 1: Implement CloudSyncService**

Create `ChapterPod/Sync/CloudSyncService.swift`. Full implementation:

```swift
//
//  CloudSyncService.swift
//  ChapterPod
//

import Foundation
import CloudKit

// (Paste the SyncDataSource / SyncChangeApplier protocols from the plan here.)

/// Thin wrapper around CKSyncEngine. All policy lives in SyncRecordMapper,
/// SyncConflictResolver, ShowDeduplicator, and SyncCatalog; this class only
/// moves records between them and the engine.
final class CloudSyncService: ObservableObject {
    static let syncEnabledKey = "iCloudSyncEnabled"

    @Published private(set) var accountStatus: CKAccountStatus = .couldNotDetermine
    @Published private(set) var isQuotaExceeded = false

    weak var dataSource: SyncDataSource?
    weak var applier: SyncChangeApplier?

    private let catalog: SyncCatalog
    private var engine: CKSyncEngine?
    private var container: CKContainer { CKContainer(identifier: SyncSchema.containerIdentifier) }

    /// Keys this device changed per pending record, for conflict re-application.
    /// An explicit enum, NOT a nil-as-sentinel dictionary: assigning nil to a
    /// Swift dictionary subscript removes the entry, which would silently
    /// corrupt the bookkeeping.
    private enum ChangedKeys {
        case all
        case only(Set<String>)
    }
    private var locallyChangedKeys: [String: ChangedKeys] = [:]
    /// Last time each episode's position was pushed, for the 30s throttle.
    private var lastPositionPush: [UUID: Date] = [:]
    /// True once this engine instance has completed its first fetch.
    private var didCompleteInitialFetch = false

    init(catalog: SyncCatalog = SyncCatalog()) {
        self.catalog = catalog
    }

    // MARK: - Lifecycle

    var isEnabled: Bool {
        if ScreenshotDemo.isActive { return false }
        return UserDefaults.standard.object(forKey: Self.syncEnabledKey) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.syncEnabledKey)
        if enabled {
            startIfEnabled()
        } else {
            engine = nil
            print("📝 [Sync] Stopped by user toggle")
        }
    }

    func startIfEnabled() {
        guard isEnabled, engine == nil else { return }
        Task { await start() }
    }

    private func start() async {
        accountStatus = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard accountStatus == .available else {
            print("📝 [Sync] iCloud account unavailable (\(accountStatus.rawValue)); staying local only")
            return
        }

        // CKSyncEngine.State.Serialization conforms to Codable.
        var stateSerialization: CKSyncEngine.State.Serialization?
        if let data = catalog.engineState {
            stateSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: stateSerialization,
            delegate: self
        )
        let engine = CKSyncEngine(configuration)
        self.engine = engine

        didCompleteInitialFetch = !catalog.knownRecordNames().isEmpty

        // Make sure our zone exists before anything saves into it.
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncSchema.zoneID))])
        print("📝 [Sync] Engine started")
    }

    // MARK: - Local change intake

    func showChanged(_ id: UUID) { enqueueSave(SyncRecordMapper.recordID(forShow: id)) }
    func showDeleted(_ id: UUID) { enqueueDelete(SyncRecordMapper.recordID(forShow: id)) }
    func episodeChanged(_ id: UUID) { enqueueSave(SyncRecordMapper.recordID(forEpisode: id)) }
    func chapterChanged(_ id: UUID) { enqueueSave(SyncRecordMapper.recordID(forChapter: id)) }
    func chapterDeleted(_ id: UUID) { enqueueDelete(SyncRecordMapper.recordID(forChapter: id)) }

    func episodeDeleted(_ id: UUID) {
        // Chapters cascade server-side via their .deleteSelf reference, but we
        // still forget any catalog entries for them on this device.
        enqueueDelete(SyncRecordMapper.recordID(forEpisode: id))
    }

    func playbackPositionChanged(episodeID: UUID, force: Bool) {
        let now = Date()
        if !force, let last = lastPositionPush[episodeID], now.timeIntervalSince(last) < 30 { return }
        lastPositionPush[episodeID] = now
        markChangedKeys(SyncRecordMapper.recordID(forEpisode: episodeID),
                        keys: ["playbackPosition", "positionModifiedAt"])
        enqueueSave(SyncRecordMapper.recordID(forEpisode: episodeID), trackAllKeys: false)
    }

    private func enqueueSave(_ recordID: CKRecord.ID, trackAllKeys: Bool = true) {
        guard let engine else { return }
        if trackAllKeys {
            // "All keys" conflict policy: re-apply every field we serialize.
            // Simpler than per-field dirty tracking, correct because each
            // record type's fields all come from one local source of truth.
            // .all is sticky: once a full save is queued, a later
            // position-only change must not narrow it.
            locallyChangedKeys[recordID.recordName] = .all
        }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    private func markChangedKeys(_ recordID: CKRecord.ID, keys: Set<String>) {
        switch locallyChangedKeys[recordID.recordName] {
        case .all:
            break   // already covers everything
        case .only(let existing):
            locallyChangedKeys[recordID.recordName] = .only(existing.union(keys))
        case nil:
            locallyChangedKeys[recordID.recordName] = .only(keys)
        }
    }

    private func enqueueDelete(_ recordID: CKRecord.ID) {
        guard let engine else { return }
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
    }

    // MARK: - Record building

    private func record(for recordID: CKRecord.ID) -> CKRecord? {
        guard let parsed = SyncRecordMapper.entityID(fromRecordName: recordID.recordName),
              let dataSource else { return nil }
        let existing = catalog.serverRecord(forRecordName: recordID.recordName)
        switch parsed.type {
        case SyncSchema.RecordType.show:
            guard let show = dataSource.show(id: parsed.id) else { return nil }
            return SyncRecordMapper.record(for: show, existing: existing)
        case SyncSchema.RecordType.episode:
            guard let snapshot = dataSource.episodeSnapshot(id: parsed.id) else { return nil }
            return SyncRecordMapper.record(for: snapshot, existing: existing)
        case SyncSchema.RecordType.chapter:
            guard let pair = dataSource.chapter(id: parsed.id) else { return nil }
            return SyncRecordMapper.record(for: pair.chapter, episodeID: pair.episodeID, existing: existing)
        default:
            return nil
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudSyncService: CKSyncEngineDelegate {
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter {
            context.options.scope.contains($0)
        }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            if let record = self.record(for: recordID) {
                return record
            }
            // Entity vanished locally (e.g. deleted while queued): drop the save.
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
            return nil
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let stateUpdate):
            catalog.engineState = try? JSONEncoder().encode(stateUpdate.stateSerialization)

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signOut, .switchAccounts:
                catalog.removeAll()
                engine = nil
                accountStatus = .noAccount
                print("📝 [Sync] Account signed out or switched; sync stopped, local data kept")
            case .signIn:
                engine = nil
                startIfEnabled()
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges:
            break   // single zone; zone-level deletions handled implicitly

        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                apply(record: modification.record)
            }
            for deletion in changes.deletions {
                applyDeletion(recordID: deletion.recordID)
            }

        case .sentRecordZoneChanges(let sent):
            for saved in sent.savedRecords {
                catalog.rememberServerRecord(saved)
                locallyChangedKeys.removeValue(forKey: saved.recordID.recordName)
            }
            for deletedID in sent.deletedRecordIDs {
                catalog.forgetRecord(recordName: deletedID.recordName)
            }
            for failure in sent.failedRecordSaves {
                handleSaveFailure(failure, syncEngine: syncEngine)
            }
            if sent.failedRecordSaves.isEmpty {
                isQuotaExceeded = false
            }

        case .didFetchChanges:
            if !didCompleteInitialFetch {
                didCompleteInitialFetch = true
                applier?.initialFetchDidComplete()
            }

        default:
            break
        }
    }

    private func apply(record: CKRecord) {
        catalog.rememberServerRecord(record)
        guard let applier else { return }
        switch record.recordType {
        case SyncSchema.RecordType.show:
            applier.applyRemoteShow(SyncRecordMapper.show(from: record))
        case SyncSchema.RecordType.episode:
            applier.applyRemoteEpisode(SyncRecordMapper.episodeSnapshot(from: record))
        case SyncSchema.RecordType.chapter:
            guard let ref = record["episode"] as? CKRecord.Reference,
                  let parsed = SyncRecordMapper.entityID(fromRecordName: ref.recordID.recordName) else { return }
            applier.applyRemoteChapter(SyncRecordMapper.chapter(from: record), episodeID: parsed.id)
        default:
            break
        }
    }

    private func applyDeletion(recordID: CKRecord.ID) {
        catalog.forgetRecord(recordName: recordID.recordName)
        guard let applier,
              let parsed = SyncRecordMapper.entityID(fromRecordName: recordID.recordName) else { return }
        switch parsed.type {
        case SyncSchema.RecordType.show: applier.applyRemoteShowDeletion(id: parsed.id)
        case SyncSchema.RecordType.episode: applier.applyRemoteEpisodeDeletion(id: parsed.id)
        case SyncSchema.RecordType.chapter: applier.applyRemoteChapterDeletion(id: parsed.id)
        default: break
        }
    }

    private func handleSaveFailure(
        _ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave,
        syncEngine: CKSyncEngine
    ) {
        let recordID = failure.record.recordID
        guard let ckError = failure.error as? CKError else { return }

        switch ckError.code {
        case .serverRecordChanged:
            guard let serverRecord = ckError.serverRecord else { return }
            let changedKeys: Set<String>
            switch locallyChangedKeys[recordID.recordName] {
            case .only(let keys): changedKeys = keys
            case .all, nil: changedKeys = Set(failure.record.allKeys())
            }
            let resolved = SyncConflictResolver.resolve(
                serverRecord: serverRecord,
                localRecord: failure.record,
                locallyChangedKeys: changedKeys
            )
            catalog.rememberServerRecord(resolved)
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        case .unknownItem:
            // Deleted on another device while we edited: delete wins (spec).
            applyDeletion(recordID: recordID)

        case .quotaExceeded:
            isQuotaExceeded = true
            applier?.syncDidReportQuotaExceeded()
            // Leave the pending change queued; the engine retries later.
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        case .zoneNotFound:
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncSchema.zoneID))])
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        default:
            print("⚠️ [Sync] Save failed for \(recordID.recordName): \(ckError.code)")
        }
    }
}
```

Implementation caveats for the executor:
- The exact spellings of `changes.modifications` / `changes.deletions` member names and `context.options.scope.contains(_:)` should be verified against the SDK headers (Cmd-click in Xcode or check the CloudKit module interface). The structure above is correct as of the iOS 17-era API; adjust member names to whatever the SDK 26 headers say, keeping the logic identical. This is the ONE task where compile errors against the real SDK are expected on the first pass; fix them by reading the headers, not by redesigning.
- `locallyChangedKeys` uses an explicit `ChangedKeys` enum (`.all` / `.only`) rather than nil-as-sentinel; keep it that way (dictionary nil-assignment removes entries in Swift).

- [ ] **Step 2: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -5`
Expected: BUILD SUCCEEDED (fix any SDK-spelling compile errors per the caveat above).

- [ ] **Step 3: Run full unit suite (nothing should regress)**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Sync/CloudSyncService.swift
git commit -m "Add CKSyncEngine wrapper service"
```

---

### Task 10: Wire shows into sync (ShowStore hooks + AppState applier for shows)

**Files:**
- Modify: `ChapterPod/Services/ShowStore.swift`
- Create: `ChapterPod/Sync/AppState+Sync.swift` (show halves of `SyncDataSource`/`SyncChangeApplier`; episode halves arrive in Task 11 with `fatalError`-free stubs)
- Modify: `ChapterPod/AppState.swift` (own `CloudSyncService`, start it)
- Modify: `ChapterPod/ChapterPodApp.swift` (no change expected; verify env objects still line up)
- Test: `ChapterPodTests/ShowStoreTests.swift` (add sync-spy tests)

**Interfaces:**
- Consumes: `CloudSyncService` notify methods, `ShowDeduplicator`, protocols from Task 9.
- Produces:
  - `ShowStore.syncNotifier: ShowSyncNotifying?` (weak) with `protocol ShowSyncNotifying: AnyObject { func showChanged(_ id: UUID); func showDeleted(_ id: UUID) }` — `CloudSyncService` conforms via its existing methods (add `: ShowSyncNotifying` conformance in this task).
  - `ShowStore.applyRemote(_ show: Show)`, `ShowStore.applyRemoteDeletion(id: UUID)`, `ShowStore.replaceForDedupe(localID: UUID, with merged: Show)` — mutations that save to disk but do NOT notify sync.
  - `AppState.syncService: CloudSyncService`.

- [ ] **Step 1: Write the failing tests**

Add to `ChapterPodTests/ShowStoreTests.swift`:

```swift
    @MainActor
    final class SyncSpy: ShowSyncNotifying {
        var changed: [UUID] = []
        var deleted: [UUID] = []
        func showChanged(_ id: UUID) { changed.append(id) }
        func showDeleted(_ id: UUID) { deleted.append(id) }
    }

    @Test func mutationsNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        let spy = SyncSpy()
        store.syncNotifier = spy

        var show = Show(title: "One")
        store.add(show)
        #expect(spy.changed == [show.id])

        show.spotifyURL = "https://spotify.example"
        store.update(show)
        #expect(spy.changed.count == 2)

        store.delete(show)
        #expect(spy.deleted == [show.id])
    }

    @Test func cacheOnlyUpdatesDoNotNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        var show = Show(title: "Refresh Me")
        show.podcastId = "77"
        store.add(show)
        let spy = SyncSpy()
        store.syncNotifier = spy

        // What ShowRefreshService does on every feed refresh: caches only.
        var refreshed = store.show(id: show.id)!
        refreshed.episodes = [FeedEpisode(title: "new ep")]
        refreshed.lastRefreshed = Date()
        refreshed.ratingAverage = 4.2
        refreshed.unseenEpisodeCount = 1
        store.update(refreshed)
        #expect(spy.changed.isEmpty)
    }

    @Test func reorderNotifiesEveryShow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "A"))
        store.add(Show(title: "B"))
        let spy = SyncSpy()
        store.syncNotifier = spy
        store.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(Set(spy.changed) == Set(store.shows.map(\.id)))
    }

    @Test func applyRemoteDoesNotNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        let spy = SyncSpy()
        store.syncNotifier = spy

        var remote = Show(title: "From Cloud")
        remote.sortOrder = 0
        store.applyRemote(remote)
        #expect(store.shows.map(\.title) == ["From Cloud"])
        #expect(spy.changed.isEmpty)

        remote.title = "Renamed In Cloud"
        store.applyRemote(remote)
        #expect(store.shows.map(\.title) == ["Renamed In Cloud"])

        store.applyRemoteDeletion(id: remote.id)
        #expect(store.shows.isEmpty)
        #expect(spy.deleted.isEmpty)
    }

    @Test func applyRemotePreservesLocalCaches() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        var show = Show(title: "Cached")
        show.podcastId = "42"
        show.episodes = [FeedEpisode(title: "an episode")]
        show.ratingAverage = 4.8
        store.add(show)

        var remote = show
        remote.episodes = []          // remote records never carry caches
        remote.ratingAverage = nil
        remote.title = "Cached (renamed)"
        store.applyRemote(remote)

        let updated = store.show(id: show.id)
        #expect(updated?.title == "Cached (renamed)")
        #expect(updated?.episodes.count == 1)      // cache survived
        #expect(updated?.ratingAverage == 4.8)     // cache survived
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ShowStoreTests 2>&1 | tail -20`
Expected: BUILD FAILS ("ShowSyncNotifying" not found).

- [ ] **Step 3: Implement ShowStore hooks**

In `ChapterPod/Services/ShowStore.swift`:

1. Add above the class:

```swift
/// Sync's view of show mutations; CloudSyncService conforms.
protocol ShowSyncNotifying: AnyObject {
    func showChanged(_ id: UUID)
    func showDeleted(_ id: UUID)
}
```

2. Add to the class: `weak var syncNotifier: ShowSyncNotifying?`

3. Append notifications to the existing CRUD methods (after their `save()` call):
   - `add`: `syncNotifier?.showChanged(new.id)` (note: `new`, not `show` — sortOrder was assigned)
   - `update`: notify ONLY when a synced field actually changed. `ShowRefreshService` calls `update` for every show on every feed refresh (episode caches, rating caches), and those must not re-upload records. Capture the old value before replacing:

```swift
    func update(_ show: Show) {
        guard let index = shows.firstIndex(where: { $0.id == show.id }) else { return }
        let old = shows[index]
        shows[index] = show
        save()
        if Show.syncedFieldsDiffer(old, show) {
            syncNotifier?.showChanged(show.id)
        }
    }
```

     with this helper added to `Show.swift` (or an extension in ShowStore.swift):

```swift
extension Show {
    /// True when any field that syncs to CloudKit differs. Cache fields
    /// (episodes, ratings, unseen counts, lastRefreshed) are ignored.
    static func syncedFieldsDiffer(_ a: Show, _ b: Show) -> Bool {
        if a.title != b.title || a.artistName != b.artistName { return true }
        if a.podcastId != b.podcastId || a.feedURL != b.feedURL { return true }
        if a.applePodcastsURL != b.applePodcastsURL { return true }
        if a.spotifyURL != b.spotifyURL || a.youtubeChannelURL != b.youtubeChannelURL
            || a.castroURL != b.castroURL { return true }
        if a.dateAdded != b.dateAdded || a.sortOrder != b.sortOrder { return true }
        if a.podcastId == nil, a.artworkData != b.artworkData { return true }
        return false
    }
}
```

   - `delete`: `syncNotifier?.showDeleted(show.id)`
   - `move`: after `normalizeSortOrder()`, `for show in shows { syncNotifier?.showChanged(show.id) }`
   - `normalizeSortOrder` is also called from `delete`; notifying every show on delete is harmless but noisy. Move the per-show notification loop into `move` only, as written above.

4. Add the remote-apply methods (no sync notification, cache-preserving merge):

```swift
    // MARK: - Sync (remote changes; never re-notify sync)

    func applyRemote(_ show: Show) {
        if let index = shows.firstIndex(where: { $0.id == show.id }) {
            // Keep every per-device cache field; take the synced fields.
            var updated = shows[index]
            updated.title = show.title
            updated.artistName = show.artistName
            updated.podcastId = show.podcastId
            updated.feedURL = show.feedURL
            updated.applePodcastsURL = show.applePodcastsURL
            updated.spotifyURL = show.spotifyURL
            updated.youtubeChannelURL = show.youtubeChannelURL
            updated.castroURL = show.castroURL
            updated.dateAdded = show.dateAdded
            updated.sortOrder = show.sortOrder
            if show.podcastId == nil, let artwork = show.artworkData {
                updated.artworkData = artwork
            }
            shows[index] = updated
        } else {
            shows.append(show)
        }
        shows.sort { $0.sortOrder < $1.sortOrder }
        save()
    }

    func applyRemoteDeletion(id: UUID) {
        shows.removeAll { $0.id == id }
        save()
    }

    /// First-sync dedupe: swap a pre-sync local show for its merged remote twin.
    func replaceForDedupe(localID: UUID, with merged: Show) {
        guard let index = shows.firstIndex(where: { $0.id == localID }) else { return }
        var replacement = merged
        // Local caches are per-device and the local copy's are fresher.
        replacement.episodes = shows[index].episodes
        replacement.unseenEpisodeCount = shows[index].unseenEpisodeCount
        replacement.lastRefreshed = shows[index].lastRefreshed
        if replacement.artworkData == nil { replacement.artworkData = shows[index].artworkData }
        shows[index] = replacement
        save()
    }
```

- [ ] **Step 4: Implement the AppState side**

Create `ChapterPod/Sync/AppState+Sync.swift`:

```swift
//
//  AppState+Sync.swift
//  ChapterPod
//

import Foundation
import CloudKit

extension CloudSyncService: ShowSyncNotifying {}

extension AppState: SyncDataSource {
    func show(id: UUID) -> Show? { showStore.show(id: id) }
    func allShowIDs() -> [UUID] { showStore.shows.map(\.id) }

    // Episode halves are completed in the next task.
    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot? { nil }
    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)? { nil }
    func allEpisodeIDs() -> [UUID] { [] }
    func allChapterIDs(episodeID: UUID) -> [UUID] { [] }
}

extension AppState: SyncChangeApplier {
    func applyRemoteShow(_ show: Show) { showStore.applyRemote(show) }
    func applyRemoteShowDeletion(id: UUID) { showStore.applyRemoteDeletion(id: id) }

    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) {}       // Task 11
    func applyRemoteEpisodeDeletion(id: UUID) {}                      // Task 11
    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID) {}   // Task 11
    func applyRemoteChapterDeletion(id: UUID) {}                      // Task 11
    func syncDidReportQuotaExceeded() {}                              // Task 12

    /// First fetch ever finished: reconcile pre-sync local shows with the
    /// cloud, then push everything the cloud has never seen.
    func initialFetchDidComplete() {
        runFirstSyncReconciliation()
    }

    func runFirstSyncReconciliation() {
        // At this point applyRemoteShow has already upserted every cloud show
        // into showStore, so "remote" shows are the ones the sync catalog
        // knows, and purely-local shows are the rest.
        let knownNames = syncService.knownRecordNamesForDedupe()
        let remote = showStore.shows.filter { knownNames.contains("show-\($0.id.uuidString)") }
        let local = showStore.shows.filter { !knownNames.contains("show-\($0.id.uuidString)") }
        let resolution = ShowDeduplicator.resolve(localShows: local, remoteShows: remote)

        for pair in resolution.merged {
            showStore.replaceForDedupe(localID: pair.localID, with: pair.merged)
            remapDocuments(showID: pair.localID, to: pair.merged.id)
            if pair.mergedNeedsUpload {
                syncService.showChanged(pair.merged.id)
            }
        }
        // Uploads: shows the cloud has never seen, and (Task 13) episodes.
        for show in resolution.toUpload {
            syncService.showChanged(show.id)
        }
        // Deduped local shows are gone; their record was never uploaded, so
        // nothing to delete cloud-side.
        print("📝 [Sync] First-sync reconciliation: \(resolution.merged.count) merged, \(resolution.toUpload.count) uploaded")
    }

    private func remapDocuments(showID oldID: UUID, to newID: UUID) {
        for doc in documents where doc.showID == oldID {
            doc.showID = newID
            doc.saveSession()
        }
    }
}
```

And expose the catalog names from `CloudSyncService` (add to the class):

```swift
    /// For first-sync dedupe: which record names the catalog already knows.
    func knownRecordNamesForDedupe() -> Set<String> { catalog.knownRecordNames() }
```

In `ChapterPod/AppState.swift`:

1. Add near `let showStore = ShowStore()` (~line 69):

```swift
    let syncService = CloudSyncService()
```

2. At the end of `init(restoreSessions:)` (~line 142), add:

```swift
        syncService.dataSource = self
        syncService.applier = self
        showStore.syncNotifier = syncService
        if restoreSessions {
            syncService.startIfEnabled()
        }
```

(`restoreSessions: false` is the test path; tests must never start a real engine.)

- [ ] **Step 5: Run tests, build, commit**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
Expected: PASS, including the new ShowStore sync tests.

```bash
git add ChapterPod/Services/ShowStore.swift ChapterPod/Sync/AppState+Sync.swift ChapterPod/AppState.swift ChapterPod/Sync/CloudSyncService.swift ChapterPodTests/ShowStoreTests.swift
git commit -m "Sync shows through CloudKit with first-sync deduplication"
```

---

### Task 11: Wire episodes and chapters into sync

The biggest integration task: local edits notify sync, remote records become documents, audio-less arrivals gate playback/export.

**Files:**
- Modify: `ChapterPod/DocumentState.swift`
- Modify: `ChapterPod/Sync/AppState+Sync.swift` (fill the episode stubs)
- Modify: `ChapterPod/AppState.swift` (`closeDocument` deletes from cloud; `addDocument` registers new episodes)
- Test: `ChapterPodTests/DocumentStateTests.swift` (spy tests)

**Interfaces:**
- Consumes: everything from Tasks 1-10.
- Produces:
  - `protocol EpisodeSyncNotifying: AnyObject { func episodeChanged(_ id: UUID); func chapterChanged(_ id: UUID); func chapterDeleted(_ id: UUID); func playbackPositionChanged(episodeID: UUID, force: Bool) }` — `CloudSyncService` conforms (its methods already match).
  - `DocumentState.syncNotifier: EpisodeSyncNotifying?` (weak)
  - `DocumentState.isAwaitingRemoteAudio: Bool` (published; Task 12 renders it)
  - `DocumentState.syncSnapshot() -> EpisodeSyncSnapshot?`
  - `DocumentState.applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot)` and `applyRemoteChapter/_Deletion`

- [ ] **Step 1: Write the failing tests**

Add to `ChapterPodTests/DocumentStateTests.swift` (match the file's XCTest style):

```swift
    @MainActor
    final class EpisodeSyncSpy: EpisodeSyncNotifying {
        var episodeChanges: [UUID] = []
        var chapterChanges: [UUID] = []
        var chapterDeletes: [UUID] = []
        var positionPushes: [(UUID, Bool)] = []
        func episodeChanged(_ id: UUID) { episodeChanges.append(id) }
        func chapterChanged(_ id: UUID) { chapterChanges.append(id) }
        func chapterDeleted(_ id: UUID) { chapterDeletes.append(id) }
        func playbackPositionChanged(episodeID: UUID, force: Bool) { positionPushes.append((episodeID, force)) }
    }

    func testChapterMutationsNotifySync() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.addChapter(startTime: 10, title: "One")
        XCTAssertEqual(spy.chapterChanges.count, 1)

        var chapter = doc.episode!.chapters[0]
        chapter.title = "One edited"
        doc.updateChapter(chapter)
        XCTAssertEqual(spy.chapterChanges.count, 2)

        doc.deleteChapter(chapter)
        XCTAssertEqual(spy.chapterDeletes, [chapter.id])
    }

    func testMetadataEditsNotifyEpisodeChanged() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.updateEpisodeTitle("New Title")
        doc.setEpisodeArtwork(Data([1]))
        XCTAssertEqual(spy.episodeChanges.count, 2)
    }

    func testTextImportNotifiesReplacedChapters() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 3600)
        doc.addChapter(startTime: 5, title: "Old")
        let oldChapterID = doc.episode!.chapters[0].id
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.importChaptersFromText("0:10 First\n0:20 Second")
        // Replacement = old chapters deleted, new ones created.
        XCTAssertEqual(spy.chapterDeletes, [oldChapterID])
        XCTAssertEqual(spy.chapterChanges.count, 2)
    }

    func testApplyRemoteChapterUpsertsWithoutNotifying() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        let remote = Chapter(startTime: 50, title: "From iPhone")
        doc.applyRemoteChapter(remote)
        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["From iPhone"])
        XCTAssertTrue(spy.chapterChanges.isEmpty)

        var edited = remote
        edited.title = "From iPhone v2"
        doc.applyRemoteChapter(edited)
        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["From iPhone v2"])

        doc.applyRemoteChapterDeletion(id: remote.id)
        XCTAssertEqual(doc.episode?.chapters.count, 0)
        XCTAssertTrue(spy.chapterDeletes.isEmpty)
    }

    func testSavePlaybackPositionNotifiesThrottleAware() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.savePlaybackPosition(10)
        XCTAssertEqual(spy.positionPushes.count, 1)
        XCTAssertFalse(spy.positionPushes[0].1)   // periodic saves are not forced

        doc.pushPlaybackPositionNow()
        XCTAssertTrue(spy.positionPushes.last?.1 == true)   // pause/background forces
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentStateTests 2>&1 | tail -20`
Expected: BUILD FAILS ("EpisodeSyncNotifying" not found).

- [ ] **Step 3: Implement DocumentState sync hooks**

In `ChapterPod/DocumentState.swift`:

1. Add above the class:

```swift
/// Sync's view of episode-level mutations; CloudSyncService conforms.
protocol EpisodeSyncNotifying: AnyObject {
    func episodeChanged(_ id: UUID)
    func chapterChanged(_ id: UUID)
    func chapterDeleted(_ id: UUID)
    func playbackPositionChanged(episodeID: UUID, force: Bool)
}
```

2. Add to the class:

```swift
    weak var syncNotifier: EpisodeSyncNotifying?
    /// True when this document arrived from iCloud but its audio asset has
    /// not landed yet. Gates playback, transcription, and export like
    /// isConverting does.
    @Published var isAwaitingRemoteAudio = false
    /// Stamped whenever playback position changes, synced as positionModifiedAt.
    private(set) var positionModifiedAt = Date.distantPast
    /// Stamped at import so devices agree on episode ordering later if needed.
    var createdAt = Date()
```

3. Notify from each mutation, right after its `saveSession()` call:
   - `addChapter`: `syncNotifier?.chapterChanged(chapter.id)`
   - `updateChapter`: `syncNotifier?.chapterChanged(chapter.id)`
   - `deleteChapter`: `syncNotifier?.chapterDeleted(chapter.id)`
   - `deleteChapters(at:)`: capture removed IDs before removal (`let removed = offsets.map { ep.chapters[$0].id }`), then `for id in removed { syncNotifier?.chapterDeleted(id) }`
   - `setChapterImage`: `syncNotifier?.chapterChanged(chapter.id)`
   - `updateEpisodeTitle`, `updateShowName`, `setEpisodeArtwork`, `applyImportedShowName`: `syncNotifier?.episodeChanged(id)`
   - `importChaptersFromText`, `importChaptersFromJSON`, and the magic-chapters success path: these REPLACE the chapter list. Before assigning, capture old IDs and notify deletions, then notify `chapterChanged` for each new chapter:

```swift
            let oldChapterIDs = ep.chapters.map(\.id)
            // ... existing replacement code ...
            for oldID in oldChapterIDs { syncNotifier?.chapterDeleted(oldID) }
            for chapter in chapters { syncNotifier?.chapterChanged(chapter.id) }
```

   - `setSubtitles` and `importSRTFile` success path and `performBackgroundTranscription` success path and `resetTranscription`: `syncNotifier?.episodeChanged(id)` (subtitles are an episode asset)
   - `savePlaybackPosition`: add `positionModifiedAt = Date()` and `syncNotifier?.playbackPositionChanged(episodeID: id, force: false)`
   - Add the forced variant:

```swift
    /// Push position immediately (pause, app background) bypassing the throttle.
    func pushPlaybackPositionNow() {
        syncNotifier?.playbackPositionChanged(episodeID: id, force: true)
    }
```

   - `loadAudioFile` non-conversion path (after `saveSession(...)`) and `performBackgroundConversion` success path (after `saveSession(...)`): the audio is now final, so the whole episode uploads:

```swift
            syncNotifier?.episodeChanged(id)
            for chapter in (episode?.chapters ?? []) { syncNotifier?.chapterChanged(chapter.id) }
```

4. Add snapshot + remote-apply:

```swift
    // MARK: - Sync

    func syncSnapshot() -> EpisodeSyncSnapshot? {
        guard let ep = episode else { return nil }
        let hasAudio = FileManager.default.fileExists(atPath: workingMP3URL.path)
        let subtitlesFile = workingDirectory.appendingPathComponent("subtitles.json")
        return EpisodeSyncSnapshot(
            episodeID: id,
            episodeTitle: ep.title,
            showName: ep.showName,
            showID: showID,
            originalFileName: originalFileName ?? ep.title,
            createdAt: createdAt,
            playbackPosition: savedPlaybackPosition,
            positionModifiedAt: positionModifiedAt,
            artwork: ep.artwork,
            audioFileURL: hasAudio ? workingMP3URL : nil,
            subtitlesFileURL: FileManager.default.fileExists(atPath: subtitlesFile.path) ? subtitlesFile : nil
        )
    }

    /// A remote Episode record landed. Copies assets into the working
    /// directory and rebuilds local state. Never notifies syncNotifier.
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) {
        let fm = FileManager.default

        if let audioURL = snapshot.audioFileURL, !fm.fileExists(atPath: workingMP3URL.path) {
            try? fm.copyItem(at: audioURL, to: workingMP3URL)
        }
        if let subtitlesURL = snapshot.subtitlesFileURL {
            let localURL = workingDirectory.appendingPathComponent("subtitles.json")
            try? fm.removeItem(at: localURL)
            try? fm.copyItem(at: subtitlesURL, to: localURL)
        }

        let hasAudio = fm.fileExists(atPath: workingMP3URL.path)
        let audioJustArrived = isAwaitingRemoteAudio && hasAudio
        isAwaitingRemoteAudio = !hasAudio

        if var ep = episode {
            // Update fields on an already-open document.
            ep.title = snapshot.episodeTitle
            ep.showName = snapshot.showName
            if let artwork = snapshot.artwork { ep.artwork = artwork }
            if audioJustArrived {
                // The placeholder had duration 0; the real file knows better.
                if let read = try? id3Service.readEpisode(from: workingMP3URL) {
                    ep.duration = read.duration
                }
                prepareWaveform()
            }
            episode = ep
        } else if hasAudio {
            var ep = (try? id3Service.readEpisode(from: workingMP3URL))
                ?? Episode(title: snapshot.episodeTitle)
            ep.title = snapshot.episodeTitle
            ep.showName = snapshot.showName
            ep.artwork = snapshot.artwork
            ep.chapters = []   // chapters arrive as their own records
            episode = ep
            prepareWaveform()
        } else {
            // Metadata-only placeholder until the audio asset arrives.
            var ep = Episode(title: snapshot.episodeTitle)
            ep.showName = snapshot.showName
            ep.artwork = snapshot.artwork
            episode = ep
        }

        originalFileName = snapshot.originalFileName
        showID = snapshot.showID
        createdAt = snapshot.createdAt
        if snapshot.positionModifiedAt > positionModifiedAt {
            savedPlaybackPosition = snapshot.playbackPosition
            positionModifiedAt = snapshot.positionModifiedAt
            sessionStore.savePlaybackPosition(snapshot.playbackPosition)
        }
        restoreSubtitles()
        saveSession()
    }

    /// A remote Chapter record landed: upsert, keep sort order, no notify.
    func applyRemoteChapter(_ chapter: Chapter) {
        guard var ep = episode else { return }
        if let index = ep.chapters.firstIndex(where: { $0.id == chapter.id }) {
            ep.chapters[index] = chapter
        } else {
            ep.chapters.append(chapter)
        }
        ep.chapters.sort { $0.startTime < $1.startTime }
        episode = ep
        saveSession()
    }

    func applyRemoteChapterDeletion(id chapterID: UUID) {
        guard var ep = episode else { return }
        ep.chapters.removeAll { $0.id == chapterID }
        episode = ep
        saveSession()
    }
```

Also make `sessionStore` accessible to `applyRemoteEpisode` (it is in the same file; it stays `private`).

- [ ] **Step 4: Fill the AppState episode stubs**

In `ChapterPod/Sync/AppState+Sync.swift`, replace the Task 10 stubs:

```swift
extension CloudSyncService: EpisodeSyncNotifying {}

// In AppState: SyncDataSource —
    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot? {
        documents.first { $0.id == id }?.syncSnapshot()
    }

    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)? {
        for doc in documents {
            if let chapter = doc.episode?.chapters.first(where: { $0.id == id }) {
                return (chapter, doc.id)
            }
        }
        return nil
    }

    func allEpisodeIDs() -> [UUID] {
        documents.filter(\.hasEpisode).map(\.id)
    }

    func allChapterIDs(episodeID: UUID) -> [UUID] {
        documents.first { $0.id == episodeID }?.episode?.chapters.map(\.id) ?? []
    }

// In AppState: SyncChangeApplier —
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) {
        if let doc = documents.first(where: { $0.id == snapshot.episodeID }) {
            doc.applyRemoteEpisode(snapshot)
        } else {
            let doc = DocumentState(id: snapshot.episodeID)
            doc.purchaseManager = purchaseManager
            doc.syncNotifier = syncService
            observeDocument(doc)
            doc.applyRemoteEpisode(snapshot)
            documents.append(doc)
            if selectedDocumentID == nil { selectedDocumentID = doc.id }
            saveTabState()
            print("📝 [Sync] New episode arrived from iCloud: '\(snapshot.episodeTitle)'")
        }
    }

    func applyRemoteEpisodeDeletion(id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let doc = documents[index]
        stopObservingDocument(id: id)
        doc.clearWorkingDirectory()
        documents.remove(at: index)
        if selectedDocumentID == id { selectedDocumentID = documents.first?.id }
        saveTabState()
    }

    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID) {
        documents.first { $0.id == episodeID }?.applyRemoteChapter(chapter)
        // Chapter for an episode we have not seen yet: CloudKit batches are
        // unordered, but the episode record is in the same fetch. The applier
        // retries naturally because CKSyncEngine redelivers on next fetch if
        // the episode was genuinely missing. No buffering in v1.
    }

    func applyRemoteChapterDeletion(id: UUID) {
        for doc in documents { doc.applyRemoteChapterDeletion(id: id) }
    }
```

`observeDocument` and `stopObservingDocument` are `private` in AppState; loosen them to internal (remove `private`) so the extension can use them, or move these two applier methods into AppState.swift itself. Prefer loosening: it is two keywords.

Ordering caveat for the executor: if two-device testing (Task 13) shows chapters arriving before their episode record within one batch and getting dropped, add a small `pendingChapters: [UUID: [Chapter]]` buffer on AppState, flushed at the end of `applyRemoteEpisode`. Do not build it preemptively.

- [ ] **Step 5: Deletes and imports in AppState core**

In `ChapterPod/AppState.swift`:

1. In `closeDocument(id:)`, after `doc.clearWorkingDirectory()` (~line 223), add:

```swift
        if doc.hasEpisode {
            syncService.episodeDeleted(id)
        }
```

2. In `addDocument(from:...)` (~line 243), after `doc.purchaseManager = purchaseManager`, add:

```swift
        doc.syncNotifier = syncService
```

3. In `addEmptyDocument`, `addDocumentSmartly` (both branches), and `restoreAllSessions`, add the same `doc.syncNotifier = syncService` line beside each `doc.purchaseManager = purchaseManager`.

4. In `associate(documentID:with:)`, after `doc.saveSession()` (~line 385), add: `syncService.episodeChanged(documentID)`.

- [ ] **Step 6: Force position push on pause and background**

In `ChapterPod/Views/EpisodeEditorView.swift`, find the pause handler (~lines 140-145) and `onDisappear` (~lines 183-188) that call `savePlaybackPosition`; after each, add:

```swift
        appState.selectedDocument?.pushPlaybackPositionNow()
```

(Adapt to however that view references the document; read the surrounding code first.)

- [ ] **Step 7: Run tests, build, commit**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
Expected: PASS.

```bash
git add ChapterPod/DocumentState.swift ChapterPod/Sync/AppState+Sync.swift ChapterPod/AppState.swift ChapterPod/Views/EpisodeEditorView.swift ChapterPodTests/DocumentStateTests.swift
git commit -m "Sync episodes and chapters through CloudKit"
```

---

### Task 12: User-facing surface — Settings toggle, sidebar states, gating

**Files:**
- Modify: `ChapterPod/Views/SettingsView.swift`
- Modify: `ChapterPod/Views/DocumentRowView.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (gate on `isAwaitingRemoteAudio`)
- Modify: `ChapterPod/Views/ExportSummaryView.swift` or wherever export is triggered (read the code first; the export button lives in the editor toolbar)

**Interfaces:**
- Consumes: `CloudSyncService.isEnabled/setEnabled/accountStatus/isQuotaExceeded`, `DocumentState.isAwaitingRemoteAudio`.

- [ ] **Step 1: Settings**

Read `ChapterPod/Views/SettingsView.swift` first to match its section structure. Add an "iCloud Sync" section between the existing sections, with copy that follows the no-em-dash rule:

```swift
    // Inside the settings form, with appState (or syncService) available via
    // environment. Pass the sync service in the same way PurchaseManager is passed.
    Section {
        Toggle("Sync with iCloud", isOn: Binding(
            get: { appState.syncService.isEnabled },
            set: { appState.syncService.setEnabled($0) }
        ))
        if appState.syncService.accountStatus != .available {
            Text("iCloud is not signed in on this device. Your library stays on this device until you sign in.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if appState.syncService.isQuotaExceeded {
            Text("Your iCloud storage is full, so recent changes are waiting to upload. Free up space or upgrade your iCloud plan to resume syncing.")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    } header: {
        Text("iCloud")
    } footer: {
        Text("Shows and studio episodes, including audio, chapters, and transcripts, sync to your other devices automatically.")
    }
```

`SettingsView` may not have `appState` in its environment; check how it accesses other global objects and pass `CloudSyncService` the same way (likely `@EnvironmentObject`; add `.environmentObject(appState.syncService)` in `ChapterPodApp` beside the existing ones).

- [ ] **Step 2: Sidebar row state**

Read `ChapterPod/Views/DocumentRowView.swift`. Add a trailing status glyph when the document is receiving from iCloud:

```swift
    if document.isAwaitingRemoteAudio {
        Image(systemName: "icloud.and.arrow.down")
            .foregroundStyle(.secondary)
            .symbolEffect(.pulse)
            .help("Downloading audio from iCloud")
    }
```

(Adapt property names to the row's actual API; it may take a `DocumentState` or precomputed fields. Read first.)

Known deviation from the spec, decided here: the spec says "per-episode upload/download progress". CKSyncEngine exposes no per-record transfer progress, so v1 ships an indeterminate download state (this glyph + the editor banner) and no upload indicator; uploads are invisible-but-automatic. Mention this in the final report to Matt.

- [ ] **Step 3: Gate playback/transcribe/export while audio is missing**

In `ChapterPod/Views/EpisodeEditorView.swift`, find where `isConverting` gates UI (the conversion banner and export disabling). Extend the same conditions with `|| document.isAwaitingRemoteAudio`, and where the conversion banner shows progress text, show "Downloading from iCloud" (no percentage; CKSyncEngine gives no per-asset progress) when `isAwaitingRemoteAudio` is the cause. Read the file and follow its existing pattern; the ConversionProgressBanner likely takes a message string.

- [ ] **Step 4: Build, visually sanity-check, commit**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -5`
Expected: BUILD SUCCEEDED.

```bash
git add ChapterPod/Views/ ChapterPod/ChapterPodApp.swift
git commit -m "Add iCloud sync settings, sidebar download state, and audio gating"
```

---

### Task 13: First-run upload, screenshot-mode guard, manual test script, docs

**Files:**
- Modify: `ChapterPod/Sync/AppState+Sync.swift` (episodes in first-sync upload)
- Create: `docs/superpowers/specs/2026-07-27-icloud-sync-manual-test-script.md`
- Modify: `CLAUDE.md` (document the sync architecture)

- [ ] **Step 1: Include episodes in first-sync upload**

In `AppState.runFirstSyncReconciliation()` (Task 10), after the show loop, add:

```swift
        // Episodes the cloud has never seen upload too, with their chapters.
        let knownEpisodeNames = knownNames
        for episodeID in allEpisodeIDs()
        where !knownEpisodeNames.contains("episode-\(episodeID.uuidString)") {
            syncService.episodeChanged(episodeID)
            for chapterID in allChapterIDs(episodeID: episodeID) {
                syncService.chapterChanged(chapterID)
            }
        }
```

Note `initialFetchDidComplete` fires only when the catalog started empty (first sync on this device), so reinstalls and later launches skip this path; steady-state changes flow through the normal notifiers.

- [ ] **Step 2: Confirm ScreenshotDemo stays silent**

`CloudSyncService.isEnabled` already returns false under `ScreenshotDemo.isActive` (Task 9), and `AppState(restoreSessions: false)` never calls `startIfEnabled()` (Task 10). Verify both by inspection and run:
`grep -n "ScreenshotDemo.isActive" ChapterPod/Sync/CloudSyncService.swift`
Expected: one hit inside `isEnabled`.

- [ ] **Step 3: Write the manual two-device test script**

Create `docs/superpowers/specs/2026-07-27-icloud-sync-manual-test-script.md` with this content:

```markdown
# iCloud Sync Manual Test Script (Mac + iPhone)

Prereqs: both devices signed into the same iCloud account, app installed via
TestFlight or Xcode on both, iCloud sync toggle ON (default) on both.

## 1. Handoff (the headline flow)
1. Mac: import an MP3, add two chapters, start playback, pause at ~2:00.
2. iPhone: open the app. Expect the episode to appear in the sidebar within
   ~30s (silent push) with a download indicator, then become playable.
3. iPhone: confirm both chapters, artwork, and title match. Confirm playback
   resumes near 2:00.
4. iPhone: add a chapter at the playhead while playing.
5. Mac: confirm the new chapter appears without relaunching.
6. Mac: export the MP3. Confirm all three chapters are in the exported file.

## 2. Offline edits on both sides (merge)
1. Put BOTH devices in airplane mode / drop network.
2. Mac: add chapter "Mac offline". iPhone: add chapter "iPhone offline";
   also edit an existing chapter's title on iPhone only.
3. Restore network on both. Wait ~1 min.
4. Expect BOTH devices to show the union: "Mac offline", "iPhone offline",
   and the iPhone's title edit. Nothing lost.

## 3. Delete vs edit race
1. iPhone in airplane mode: edit a chapter title on episode X.
2. Mac (online): close/delete episode X (confirm the dialog).
3. iPhone back online. Expect episode X to disappear from the iPhone
   (delete wins), no crash, no resurrected episode on the Mac.

## 4. Subtitles and transcript
1. Mac: generate or import an SRT for an episode.
2. iPhone: confirm the transcript view appears for that episode.

## 5. Show list
1. Mac: add a show from Apple Podcasts; set a Spotify URL manually.
2. iPhone: expect the show with artwork and the Spotify URL. Reorder shows
   on iPhone; expect the order on Mac to follow.
3. Delete the show on iPhone; expect it gone on Mac. Episode documents
   associated with it must survive (association is soft).

## 6. Pre-sync duplicate shows (first-sync dedupe)
1. With sync OFF on both devices (Settings toggle), add the same show on
   both.
2. Turn sync ON on the Mac first, wait for upload, then ON on iPhone.
3. Expect exactly one copy of the show on both devices afterward, with any
   manual URLs from either device preserved.

## 7. Quota exhaustion
1. On a test account with a nearly full 5GB plan (or fill it), import a
   large episode.
2. Expect: episode fully usable locally, Settings shows the storage-full
   notice, no error dialogs, no blocked editing/export.
3. Free space; expect the upload to complete eventually without user action.

## 8. No-account behavior
1. Sign out of iCloud on one device.
2. Expect: app works exactly as before sync existed; Settings shows the
   not-signed-in note; no prompts, no errors.

## 9. Fresh device restore
1. Delete the app from the iPhone, reinstall, launch.
2. Expect the full library (shows + episodes with chapters, artwork,
   transcripts, positions) to arrive without any user action.
```

- [ ] **Step 4: Update CLAUDE.md**

Add to the project `CLAUDE.md`, as a new `### iCloud sync` subsection under "Features and Key Services", a compressed version of: architecture (CKSyncEngine, private DB, `ChapterPodZone`, three record types with chapter-per-record for union merges), the Sync/ directory layout (`SyncSchema`, `SyncRecordMapper`, `SyncConflictResolver`, `ShowDeduplicator`, `SyncedCounters`, `SyncCatalog`, `CloudSyncService`, `AppState+Sync`), what does not sync (feed caches, ratings, waveforms, tabs.json, settings), the on-by-default `iCloudSyncEnabled` toggle, KVS-shared free-tier counters, and the session persistence v2 file layout from Task 1 (this also amends the existing Session Persistence section, which still describes v1 session.json). Also note the "delete wins over concurrent edit" policy and that ScreenshotDemo disables sync.

- [ ] **Step 5: Final full verification and commit**

Run both:
`xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -20`
`xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -5`
Expected: tests PASS, build SUCCEEDED.

```bash
git add ChapterPod/Sync/AppState+Sync.swift docs/superpowers/specs/2026-07-27-icloud-sync-manual-test-script.md CLAUDE.md
git commit -m "Add first-sync library upload, manual test script, and sync docs"
```

---

## Post-plan notes for the final report to Matt

- The CloudKit schema deploys to the Development environment automatically on first run from Xcode. Before the TestFlight beta, deploy the schema to Production in the CloudKit Console (Container `iCloud.birchtree.ChapterPod` > Deploy Schema Changes), or TestFlight builds will fail to sync.
- Provisioning: the new capabilities (iCloud, push) need the App ID updated; one Xcode-managed signing pass (or `-allowProvisioningUpdates`) on each platform handles it. Fastlane beta uploads may need refreshed profiles once.
- The manual two-device script (Task 13) is the real acceptance test; unit tests cover the logic but only devices prove the sync loop.
```
