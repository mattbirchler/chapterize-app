# Audio Enhancement Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** macOS-only "Enhance Audio" that denoises (RNNoise), levels (speechnorm), and normalizes (-16 LUFS / -1.5 dBTP) an episode's working MP3 in place, with the replacement propagating to iOS/iPadOS via the existing CKSyncEngine sync.

**Architecture:** Vendor the ffmpeg-driving engine from the Audio Leveler app (path on this machine: `/Users/matt/Apps/Audio Leveler`) as a local Swift package, add a thin macOS-only service that runs the pipeline and re-encodes with the app's existing SwiftLAME path, extend `DocumentState` with an atomic audio-swap flow, and extend the EpisodeAudio sync record with an `audioRevision` counter that turns the write-once asset policy into replace-with-newer.

**Tech Stack:** Swift 5 mode, SwiftUI, ffmpeg subprocesses (Homebrew, bundle-first lookup), SwiftLAME, CKSyncEngine.

## Global Constraints

- The feature is macOS-only: all engine-consuming code is inside `#if os(macOS)`; the iOS build MUST keep compiling (verify with an iOS Simulator build).
- Loudness targets: `-16` LUFS integrated, `-1.5` dBTP, LRA `11`. Speech leveling filter exactly `speechnorm=e=6.25:r=0.0001:l=1`. Denoise model `bd.rnnn`, always on for enhancement.
- No em dashes in any user-facing copy (UI labels, error messages).
- No monetization gating on enhancement.
- Never let Xcode re-serialize `ChapterPod.xcodeproj/project.pbxproj`: do NOT launch the app; hand-edit the pbxproj only as specified; if a task accidentally dirties it beyond the specified edit, `git checkout` it and re-apply the specified edit.
- Enhancement must be atomic: `current.mp3` is only replaced after the whole pipeline succeeds; a failure leaves the document untouched.
- The audio player must be stopped (via the `.audioFileWillBeReplaced` notification) before `current.mp3` is swapped.
- `waveform.json` must be deleted whenever `current.mp3` changes (the cache has no invalidation).
- Commit messages: plain imperative subjects, no attribution footers.
- All work happens in `/Users/matt/Apps/ChapterPod` on a feature branch (`audio-enhancement`).

---

### Task 1: Vendor AudioLevelerCore as a local package and wire it into the project

**Files:**
- Create: `AudioLevelerCore/Package.swift`
- Create: `AudioLevelerCore/Sources/AudioLevelerCore/` (7 files copied from the Audio Leveler repo, then wrapped in `#if os(macOS)`)
- Create: `AudioLevelerCore/Sources/AudioLevelerCore/Resources/bd.rnnn` (copied binary)
- Create: `AudioLevelerCore/Tests/AudioLevelerCoreTests/` (5 test files copied, then wrapped)
- Modify: `ChapterPod.xcodeproj/project.pbxproj` (add local package reference + product dependency)
- Modify: `.gitignore` if it does not already ignore `.build/` (check; add a line `AudioLevelerCore/.build/` if needed)

**Interfaces:**
- Produces (used by Task 2): `FFmpegLocator.locate() -> FFmpegLocator.Paths?`; `AudioProber(paths:).probe(_ url: URL) async throws -> AudioFileInfo` (has `.sampleRate: Int`, `.duration: TimeInterval`); `LevelingEngine(paths:)` with `measureLeveled(of: URL, denoise: Bool) async throws -> LoudnessMeasurement` and `process(_ url: URL, info: AudioFileInfo, measured: LoudnessMeasurement, denoise: Bool, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws`.

- [ ] **Step 1: Create the package manifest**

Write `AudioLevelerCore/Package.swift`:

```swift
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "AudioLevelerCore",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "AudioLevelerCore", targets: ["AudioLevelerCore"])
    ],
    targets: [
        .target(
            name: "AudioLevelerCore",
            resources: [.copy("Resources/bd.rnnn")]),
        .testTarget(name: "AudioLevelerCoreTests", dependencies: ["AudioLevelerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
```

Note: iOS is listed only so the app target can link the product on both platforms; every source file compiles to nothing on iOS via `#if os(macOS)`. The ~300 KB `bd.rnnn` resource does ship in the iOS bundle; accepted for simplicity.

- [ ] **Step 2: Copy the sources, model, and tests (one-time vendor copy)**

```bash
cd "/Users/matt/Apps/ChapterPod"
mkdir -p AudioLevelerCore/Sources/AudioLevelerCore/Resources AudioLevelerCore/Tests/AudioLevelerCoreTests
SRC="/Users/matt/Apps/Audio Leveler/AudioLevelerCore"
for f in FFmpegLocator CommandRunner PipelineLog NoiseReduction AudioProber LoudnessMeasurement LevelingEngine; do
  cp "$SRC/Sources/AudioLevelerCore/$f.swift" AudioLevelerCore/Sources/AudioLevelerCore/
done
cp "$SRC/Sources/AudioLevelerCore/Resources/bd.rnnn" AudioLevelerCore/Sources/AudioLevelerCore/Resources/
for f in FFmpegLocatorTests CommandRunnerTests AudioProberTests LoudnessMeasurementTests LevelingEngineTests; do
  cp "$SRC/Tests/AudioLevelerCoreTests/$f.swift" AudioLevelerCore/Tests/AudioLevelerCoreTests/
done
```

Do NOT copy Exporter, WaveformExtractor, FFmpegPipeline, DocumentModel, or their tests; ChapterPod has its own equivalents.

- [ ] **Step 3: Wrap every copied .swift file in `#if os(macOS)`**

For each of the 12 copied `.swift` files: insert `#if os(macOS)` as the very first line and `#endif` as the very last line (imports stay inside the guard).

- [ ] **Step 4: Run the package tests**

Run: `swift test --package-path AudioLevelerCore` (from the ChapterPod repo root)
Expected: all copied tests pass (some skip if ffmpeg is missing; Homebrew ffmpeg is installed on this machine, so expect real runs).

- [ ] **Step 5: Wire the package into the app target (hand-edit pbxproj)**

`ChapterPod.xcodeproj/project.pbxproj` is objectVersion 77. Make exactly four edits:

1. In the app target's `packageProductDependencies` list (currently containing `OutcastID3`, `SwiftLAME`, `PostHog` around line 147), add:
```
				CAFE0000000000000000B002 /* AudioLevelerCore */,
```
2. In the project's `packageReferences` list (around line 234), add:
```
				CAFE0000000000000000B001 /* XCLocalSwiftPackageReference "AudioLevelerCore" */,
```
3. Add a new section before the `XCRemoteSwiftPackageReference` section:
```
/* Begin XCLocalSwiftPackageReference section */
		CAFE0000000000000000B001 /* XCLocalSwiftPackageReference "AudioLevelerCore" */ = {
			isa = XCLocalSwiftPackageReference;
			relativePath = AudioLevelerCore;
		};
/* End XCLocalSwiftPackageReference section */
```
4. In the existing `XCSwiftPackageProductDependency` section, add:
```
		CAFE0000000000000000B002 /* AudioLevelerCore */ = {
			isa = XCSwiftPackageProductDependency;
			productName = AudioLevelerCore;
		};
```

This mirrors the working wiring in `/Users/matt/Apps/Audio Leveler/Audio Leveler.xcodeproj/project.pbxproj` (see its `CAFE…A1`/`CAFE…A2` entries).

- [ ] **Step 6: Verify both platform builds**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED (all package sources compile to nothing on iOS)

- [ ] **Step 7: Commit**

```bash
git add -A && git commit -m "Vendor AudioLevelerCore engine as a local package"
```

---

### Task 2: AudioEnhancementService (macOS-only pipeline runner)

**Files:**
- Create: `ChapterPod/Services/AudioEnhancementService.swift`
- Modify: `ChapterPod/Services/AudioConversionService.swift` (make `encodeToMP3` internal: change `private static func encodeToMP3` to `static func encodeToMP3`)
- Test: `ChapterPodTests/AudioEnhancementServiceTests.swift`

**Interfaces:**
- Consumes: Task 1's package API; `AudioConversionService.encodeToMP3(from:to:quality:progress:)`; `MP3Quality`.
- Produces (used by Task 3): `AudioEnhancementStep` enum with `.label: String`; `AudioEnhancementService.isAvailable: Bool`; `AudioEnhancementService.enhance(mp3:workingDirectory:quality:progress:) async throws -> URL` (returns the enhanced temp MP3; caller swaps it in).

- [ ] **Step 1: Write the failing test**

`ChapterPodTests/AudioEnhancementServiceTests.swift`:

```swift
#if os(macOS)
import XCTest
import AVFoundation
@testable import ChapterPod

final class AudioEnhancementServiceTests: XCTestCase {
    /// Runs the real ffmpeg pipeline end to end on a generated quiet MP3.
    func testEnhanceProducesReplacementMP3() async throws {
        guard AudioEnhancementService.isAvailable else { throw XCTSkip("ffmpeg not installed") }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("enhance-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Generate a 4 second quiet tone MP3 with ffmpeg itself.
        let input = dir.appendingPathComponent("quiet.mp3")
        let ffmpeg = Process()
        ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        if !FileManager.default.fileExists(atPath: "/opt/homebrew/bin/ffmpeg") {
            ffmpeg.executableURL = URL(fileURLWithPath: "/usr/local/bin/ffmpeg")
        }
        ffmpeg.arguments = ["-hide_banner", "-nostdin", "-y",
                            "-f", "lavfi", "-i", "sine=frequency=220:duration=4",
                            "-af", "volume=0.05", "-ar", "44100",
                            "-c:a", "libmp3lame", "-b:a", "128k", input.path]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        XCTAssertEqual(ffmpeg.terminationStatus, 0)

        let output = try await AudioEnhancementService.enhance(
            mp3: input, workingDirectory: dir, quality: .standard, progress: { _, _ in })

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertNotEqual(output, input)
        let inSize = try FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int ?? 0
        let outSize = try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(outSize, inSize / 4, "output should be a real MP3, not a stub")
        let duration = AVURLAsset(url: output).duration.seconds
        XCTAssertEqual(duration, 4.0, accuracy: 0.5)
    }
}
#endif
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test -only-testing:ChapterPodTests/AudioEnhancementServiceTests`
Expected: compile FAILURE ("cannot find 'AudioEnhancementService' in scope").

- [ ] **Step 3: Implement the service**

First, in `ChapterPod/Services/AudioConversionService.swift`, change `private static func encodeToMP3(` to `static func encodeToMP3(` (around line 307).

Then create `ChapterPod/Services/AudioEnhancementService.swift`:

```swift
#if os(macOS)
import Foundation
import AudioLevelerCore

enum AudioEnhancementStep: Equatable {
    case measuring
    case leveling
    case encoding

    var label: String {
        switch self {
        case .measuring: return "Measuring loudness"
        case .leveling: return "Reducing noise and leveling"
        case .encoding: return "Encoding MP3"
        }
    }
}

enum AudioEnhancementError: LocalizedError {
    case ffmpegMissing

    var errorDescription: String? {
        "Audio enhancement needs ffmpeg. Install it with Homebrew: brew install ffmpeg"
    }
}

/// Runs the Audio Leveler pipeline (RNNoise denoise, speechnorm speech
/// leveling, two-pass loudnorm to -16 LUFS / -1.5 dBTP) on an MP3 and
/// returns a new enhanced MP3 in the given directory. The caller owns
/// swapping the result into place; on any error nothing is replaced.
enum AudioEnhancementService {
    static var isAvailable: Bool { FFmpegLocator.locate() != nil }

    static func enhance(
        mp3 url: URL,
        workingDirectory: URL,
        quality: MP3Quality,
        progress: @escaping @Sendable (AudioEnhancementStep, Double) -> Void
    ) async throws -> URL {
        guard let paths = FFmpegLocator.locate() else {
            throw AudioEnhancementError.ffmpegMissing
        }
        let engine = LevelingEngine(paths: paths)
        let prober = AudioProber(paths: paths)
        let tempWAV = workingDirectory.appendingPathComponent("enhance-temp.wav")
        let tempMP3 = workingDirectory.appendingPathComponent("enhance-temp.mp3")
        defer { try? FileManager.default.removeItem(at: tempWAV) }
        try? FileManager.default.removeItem(at: tempMP3)

        progress(.measuring, 0)
        let info = try await prober.probe(url)
        let measured = try await engine.measureLeveled(of: url, denoise: true)

        progress(.leveling, 0)
        try await engine.process(url, info: info, measured: measured, denoise: true, to: tempWAV) { fraction in
            progress(.leveling, fraction)
        }

        progress(.encoding, 0)
        try await AudioConversionService.encodeToMP3(
            from: tempWAV, to: tempMP3, quality: quality
        ) { fraction in
            progress(.encoding, fraction)
        }
        return tempMP3
    }
}
#endif
```

- [ ] **Step 4: Run the test to verify it passes**

Same command as Step 2. Expected: PASS (takes a few seconds; real ffmpeg runs).

- [ ] **Step 5: Verify the iOS build still compiles, then commit**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED

```bash
git add -A && git commit -m "Add AudioEnhancementService running the leveling pipeline"
```

---

### Task 3: DocumentState enhancement flow (swap, backup, revert, revision)

**Files:**
- Modify: `ChapterPod/DocumentState.swift` (new properties + `enhanceAudio()`/`revertEnhancement()`/swap helpers; `waveformURL` is private to this class so the delete happens here)
- Modify: `ChapterPod/Services/DocumentSessionStore.swift` (persist `audioRevision`)
- Modify: `ChapterPod/Services/Analytics.swift` (new `audio_enhanced` event)
- Test: extend the existing DocumentState XCTest file (find it via `grep -rl "DocumentState" ChapterPodTests/`) with the session-persistence test below.

**Interfaces:**
- Consumes: Task 2's `AudioEnhancementService` / `AudioEnhancementStep`.
- Produces (used by Tasks 4-6): `DocumentState.audioRevision: Int`; `@Published var isEnhancing: Bool`; `@Published var enhancementStepLabel: String`; `@Published var enhancementProgress: Double`; `var canRevertEnhancement: Bool`; `func enhanceAudio()` and `func revertEnhancement()` (both macOS-only); private helper `applyLocalAudioSwap()` (reused by Task 5); `Notification.Name.audioFileWillBeReplaced` posted with `object:` = the document's `UUID` BEFORE the file is swapped; `syncNotifier?.episodeAudioReplaced(id)` called after a local swap (protocol method added in Task 4 - coordinate: this task adds the call site commented out with `// enabled in the sync task` OR lands after Task 4; simplest is to implement Task 4's one-line protocol addition here if the compiler needs it, but the plan orders Task 4 next so leave the call in place and add the protocol method + conformances in this task as a stub that only `CloudSyncService` fills in later; see Step 3).

- [ ] **Step 1: Add the notification name and DocumentState properties**

In `DocumentState.swift`, near the top of the file (after the `EpisodeSyncNotifying` protocol), add:

```swift
extension Notification.Name {
    /// Posted (object: the document's UUID) just before current.mp3 is
    /// replaced, so any player holding the file can stop first.
    static let audioFileWillBeReplaced = Notification.Name("audioFileWillBeReplaced")
}
```

Add to the `EpisodeSyncNotifying` protocol:

```swift
    /// The episode's current.mp3 was replaced (enhance or revert). The
    /// implementation clears write-once audio bookkeeping and re-uploads.
    func episodeAudioReplaced(_ id: UUID)
```

Then update every conformer so the project compiles: `CloudSyncService` gets a real implementation in Task 4; in THIS task add a temporary empty body there (`func episodeAudioReplaced(_ id: UUID) {}`) plus empty bodies in any test spies/mocks (`grep -rn "EpisodeSyncNotifying" ChapterPod ChapterPodTests`).

Inside `DocumentState`, next to `isAwaitingRemoteAudio` (around line 139), add:

```swift
    // MARK: - Audio Enhancement

    /// True while the leveling/denoise pipeline is rewriting current.mp3.
    @Published var isEnhancing = false
    @Published var enhancementStepLabel = ""
    @Published var enhancementProgress: Double = 0

    /// Monotonic counter identifying the audio content of current.mp3.
    /// Bumped by enhance/revert, compared against the EpisodeAudio record's
    /// audioRevision when a fetch arrives, persisted in session.json.
    var audioRevision = 0

    private var enhancementTask: Task<Void, Never>?

    var preEnhanceBackupURL: URL {
        workingDirectory.appendingPathComponent("pre-enhance.mp3")
    }

    var canRevertEnhancement: Bool {
        FileManager.default.fileExists(atPath: preEnhanceBackupURL.path)
    }
```

- [ ] **Step 2: Add the swap helpers and macOS-only enhance/revert**

Add to `DocumentState` (place after `applyRemoteAudio`):

```swift
    // MARK: - Audio Enhancement (swap machinery)

    /// Swaps `newAudio` in as current.mp3: stops any player holding the old
    /// file, optionally backs the old file up for revert, invalidates the
    /// waveform cache, re-reads duration, bumps the audio revision, and
    /// notifies sync. Throws without touching current.mp3 on failure.
    private func adoptReplacementAudio(from newAudio: URL, keepingBackup: Bool) throws {
        NotificationCenter.default.post(name: .audioFileWillBeReplaced, object: id)
        let fm = FileManager.default
        if keepingBackup {
            try? fm.removeItem(at: preEnhanceBackupURL)
            try fm.copyItem(at: workingMP3URL, to: preEnhanceBackupURL)
        }
        _ = try fm.replaceItemAt(workingMP3URL, withItemAt: newAudio)
        if !keepingBackup {
            try? fm.removeItem(at: preEnhanceBackupURL)
        }
        applyLocalAudioSwap()
        audioRevision += 1
        saveSession()
        syncNotifier?.episodeAudioReplaced(id)
    }

    /// Post-swap bookkeeping shared by local swaps and remote replacements:
    /// waveform cache invalidation, duration re-read, waveform rebuild.
    func applyLocalAudioSwap() {
        try? FileManager.default.removeItem(at: waveformURL)
        waveformLevels = nil
        if var ep = episode {
            if let read = try? id3Service.readEpisode(from: workingMP3URL) {
                ep.duration = read.duration
            }
            ep.sourceURL = workingMP3URL
            episode = ep
        }
        prepareWaveform()
    }

#if os(macOS)
    func enhanceAudio() {
        guard episode != nil, !isEnhancing, !isConverting, !isAwaitingRemoteAudio,
              FileManager.default.fileExists(atPath: workingMP3URL.path) else { return }
        isEnhancing = true
        enhancementProgress = 0
        enhancementStepLabel = AudioEnhancementStep.measuring.label
        errorMessage = nil
        let qualityRawValue = UserDefaults.standard.integer(forKey: "mp3Quality")
        let quality = MP3Quality(rawValue: qualityRawValue) ?? .standard
        enhancementTask = Task { [weak self] in
            guard let self else { return }
            do {
                let enhanced = try await AudioEnhancementService.enhance(
                    mp3: self.workingMP3URL,
                    workingDirectory: self.workingDirectory,
                    quality: quality
                ) { step, fraction in
                    Task { @MainActor [weak self] in
                        self?.enhancementStepLabel = step.label
                        self?.enhancementProgress = fraction
                    }
                }
                try self.adoptReplacementAudio(from: enhanced, keepingBackup: true)
                Analytics.capture(.audioEnhanced(
                    durationBucket: AnalyticsDurationBucket.bucket(for: self.episode?.duration ?? 0)))
            } catch {
                self.errorMessage = "Audio enhancement failed: \(error.localizedDescription)"
            }
            self.isEnhancing = false
        }
    }

    func revertEnhancement() {
        guard canRevertEnhancement, !isEnhancing, !isConverting else { return }
        do {
            try adoptReplacementAudio(from: preEnhanceBackupURL, keepingBackup: false)
        } catch {
            errorMessage = "Could not revert enhanced audio: \(error.localizedDescription)"
        }
    }
#endif
```

Notes for the implementer: `DocumentState` is `@MainActor`, so the `Task { }` body is main-actor isolated and the property writes are safe. Check the actual name of the error property (`errorMessage`) and the analytics bucket helper's exact signature (`AnalyticsDurationBucket.bucket(for:)` in `Services/Analytics.swift`) and adapt if they differ.

- [ ] **Step 3: Add the `audio_enhanced` analytics event**

In `ChapterPod/Services/Analytics.swift`, in the `AnalyticsEvent` factories extension, add (matching the existing style and the bucket helper's real return type):

```swift
    static func audioEnhanced(durationBucket: String) -> AnalyticsEvent {
        AnalyticsEvent(
            name: "audio_enhanced",
            properties: ["duration_bucket": durationBucket]
        )
    }
```

- [ ] **Step 4: Persist audioRevision in the session**

In `ChapterPod/Services/DocumentSessionStore.swift`:
- `DocumentSessionSnapshot`: add `var audioRevision: Int = 0` after `awaitingRemoteAudio`.
- `SessionV2`: add `/// Absent in sessions written before audio enhancement existed.` `var audioRevision: Int?` after `awaitingRemoteAudio`.
- Mirror `awaitingRemoteAudio`'s handling exactly at every save/load site in this file: write `audioRevision: snapshot.audioRevision` on save, read `audioRevision: v2.audioRevision ?? 0` on v2 load, default `0` on v1 load.

In `DocumentState.swift`: in `saveSession` include `audioRevision: audioRevision` in the snapshot it builds, and in `restoreSession`/`restorePlaceholder` set `audioRevision = snapshot.audioRevision` (grep for `awaitingRemoteAudio` in `DocumentState.swift` to find every snapshot construction/consumption site and mirror it).

- [ ] **Step 5: Write the failing session round-trip test**

In the existing DocumentState/session test file (find with `grep -rln "DocumentSessionStore\|restoreSession" ChapterPodTests/`), add, following the file's existing fixture pattern for creating a store in a temp directory:

```swift
    func testAudioRevisionSurvivesSessionRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-revision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DocumentSessionStore(directory: dir)
        var snapshot = DocumentSessionSnapshot(
            originalFileName: "ep", episodeTitle: "Ep", showName: nil, showID: nil,
            hasUnsavedChanges: false, chapters: [], artwork: nil)
        snapshot.audioRevision = 3
        try store.save(snapshot)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.audioRevision, 3)
    }
```

(Adapt the `save`/`load` method names to the store's real API surface; read the file first.)

- [ ] **Step 6: Run the tests, then build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test -only-testing:ChapterPodTests`
Expected: PASS including the new test.
Run the iOS Simulator build as in Task 1 Step 6. Expected: BUILD SUCCEEDED.

- [ ] **Step 7: Commit**

```bash
git add -A && git commit -m "Add audio enhancement swap flow with backup, revert, and revision tracking"
```

---

### Task 4: Sync upload path (audioRevision field, re-upload on replace)

**Files:**
- Modify: `ChapterPod/Sync/SyncSchema.swift` (new field key)
- Modify: `ChapterPod/Sync/SyncRecordMapper.swift` (`EpisodeSyncSnapshot.audioRevision`, revision on the record, reader helper)
- Modify: `ChapterPod/Sync/CloudSyncService.swift` (real `episodeAudioReplaced`, pass revision when building the record)
- Modify: `ChapterPod/DocumentState.swift` (`syncSnapshot()` gains `audioRevision: audioRevision`)
- Test: the existing SyncRecordMapper test file (find with `grep -rln "SyncRecordMapper" ChapterPodTests/`)

**Interfaces:**
- Consumes: `DocumentState.audioRevision` (Task 3); `SyncCatalog.forgetAudioUploaded(recordName:)` (exists).
- Produces (used by Task 5): `SyncSchema.audioRevisionKey`; `SyncRecordMapper.audioRevision(from record: CKRecord) -> Int`; `SyncRecordMapper.record(forEpisodeAudio:fileURL:revision:existing:)`.

- [ ] **Step 1: Write the failing mapper tests**

In the SyncRecordMapper test file, add:

```swift
    func testEpisodeAudioRecordCarriesRevision() {
        let id = UUID()
        let fileURL = URL(fileURLWithPath: "/tmp/current.mp3")
        let record = SyncRecordMapper.record(
            forEpisodeAudio: id, fileURL: fileURL, revision: 2, existing: nil)
        XCTAssertEqual(record[SyncSchema.audioRevisionKey] as? Int, 2)
        XCTAssertEqual(SyncRecordMapper.audioRevision(from: record), 2)
    }

    func testMissingAudioRevisionReadsAsZero() {
        let record = SyncRecordMapper.record(
            forEpisodeAudio: UUID(), fileURL: URL(fileURLWithPath: "/tmp/current.mp3"),
            revision: 0, existing: nil)
        record[SyncSchema.audioRevisionKey] = nil
        XCTAssertEqual(SyncRecordMapper.audioRevision(from: record), 0)
    }
```

(If the existing mapper tests use swift-testing `#expect` instead of XCTest, match that style.)

- [ ] **Step 2: Run to verify compile failure**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test -only-testing:ChapterPodTests`
Expected: FAIL ("extra argument 'revision'" / missing `audioRevisionKey`).

- [ ] **Step 3: Implement schema + mapper + upload trigger**

`SyncSchema.swift`, next to `audioAssetKey`:
```swift
    /// Monotonic content counter on an EpisodeAudio record. 0 or absent for
    /// audio written before enhancement existed; a device replaces its local
    /// file only when a fetched record's revision is greater than its own.
    static let audioRevisionKey: CKRecord.FieldKey = "audioRevision"
```

`SyncRecordMapper.swift`:
- `EpisodeSyncSnapshot`: add `var audioRevision: Int = 0` after `audioFileURL`.
- Change the builder signature to `static func record(forEpisodeAudio episodeID: UUID, fileURL: URL, revision: Int, existing: CKRecord?) -> CKRecord` and inside, after setting the asset, add `record[SyncSchema.audioRevisionKey] = revision as CKRecordValue`. Also update the doc comment: the asset is no longer strictly write-once; it is replace-with-newer, keyed by `audioRevision`.
- Add:
```swift
    /// The revision a fetched EpisodeAudio record carries; 0 when the record
    /// predates audio enhancement.
    static func audioRevision(from record: CKRecord) -> Int {
        (record[SyncSchema.audioRevisionKey] as? Int) ?? 0
    }
```

`DocumentState.syncSnapshot()`: add `audioRevision: audioRevision,` after the `audioFileURL:` argument.

`CloudSyncService.swift`:
- In the record-building `case SyncSchema.RecordType.episodeAudio:` (around line 376), change the return to pass the revision:
```swift
            return SyncRecordMapper.record(
                forEpisodeAudio: parsed.id, fileURL: audioURL,
                revision: snapshot.audioRevision, existing: existing)
```
- Replace the Task 3 stub with the real implementation, next to `enqueueAudioIfNeeded`:
```swift
    /// current.mp3 was replaced locally (enhance or revert). Clears the
    /// write-once bookkeeping so the new asset uploads as an update of the
    /// same audio-<episodeID> record; the revision on the record lets other
    /// devices see it is new content.
    func episodeAudioReplaced(_ id: UUID) {
        let audioRecordID = SyncRecordMapper.recordID(forEpisodeAudio: id)
        catalog.forgetAudioUploaded(recordName: audioRecordID.recordName)
        enqueueSave(audioRecordID, clearsPositionOverlay: false)
    }
```
Mirror whatever enabled/engine guard `episodeChanged` performs at its top, if any.

- [ ] **Step 4: Run the tests to verify they pass**

Same command as Step 2. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "Sync enhanced audio uploads via an audioRevision counter"
```

---

### Task 5: Sync apply path (replace local audio when a newer revision arrives)

**Files:**
- Modify: `ChapterPod/Sync/CloudSyncService.swift` (pass revision through `apply(record:)`)
- Modify: the `SyncChangeApplier` protocol (find with `grep -rn "applyRemoteEpisodeAudio" ChapterPod/`) - signature gains `revision: Int`
- Modify: `ChapterPod/Sync/AppState+Sync.swift` (routing + staging branch now overwrites)
- Modify: `ChapterPod/DocumentState.swift` (`applyRemoteAudio(fileURL:revision:)`)
- Test: the existing DocumentState XCTest file

**Interfaces:**
- Consumes: `SyncRecordMapper.audioRevision(from:)` (Task 4); `applyLocalAudioSwap()` and `.audioFileWillBeReplaced` (Task 3).
- Produces: `DocumentState.applyRemoteAudio(fileURL: URL, revision: Int)` replacing the old single-argument version.

- [ ] **Step 1: Write the failing replacement test**

In the DocumentState test file (match its existing fixture pattern for constructing a `DocumentState` with a temp working directory; if none exists, construct via the same initializer `restoreSessions: false` harness the AppState tests use):

```swift
    func testRemoteAudioWithNewerRevisionReplacesLocalFile() throws {
        // doc: a DocumentState whose workingDirectory exists and whose
        // workingMP3URL contains the bytes "OLD".
        try Data("OLD".utf8).write(to: doc.workingMP3URL)
        doc.audioRevision = 1

        let incoming = FileManager.default.temporaryDirectory
            .appendingPathComponent("incoming-\(UUID().uuidString).mp3")
        try Data("NEW".utf8).write(to: incoming)
        defer { try? FileManager.default.removeItem(at: incoming) }

        // Same revision: ignored.
        doc.applyRemoteAudio(fileURL: incoming, revision: 1)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), Data("OLD".utf8))

        // Newer revision: replaces and records the revision.
        doc.applyRemoteAudio(fileURL: incoming, revision: 2)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), Data("NEW".utf8))
        XCTAssertEqual(doc.audioRevision, 2)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test -only-testing:ChapterPodTests`
Expected: FAIL (no `revision:` parameter yet).

- [ ] **Step 3: Implement the apply path**

`DocumentState.swift` - replace `applyRemoteAudio(fileURL:)` with:

```swift
    /// The episode's MP3 landed (or was replaced) as its own EpisodeAudio
    /// record. First arrival adopts it; a record with a newer audioRevision
    /// replaces the local file (enhancement done on another device). Silent
    /// towards `syncNotifier` like every other remote-apply method.
    func applyRemoteAudio(fileURL: URL, revision: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

        if fm.fileExists(atPath: workingMP3URL.path) {
            // Same or older content than what we already have: nothing to do.
            guard revision > audioRevision else { return }
            NotificationCenter.default.post(name: .audioFileWillBeReplaced, object: id)
            do {
                let staged = workingDirectory.appendingPathComponent("remote-replacement.mp3")
                try? fm.removeItem(at: staged)
                try fm.copyItem(at: fileURL, to: staged)
                _ = try fm.replaceItemAt(workingMP3URL, withItemAt: staged)
            } catch {
                print("⚠️ [Sync] Failed to adopt replacement audio from iCloud: \(error)")
                return
            }
            // The pre-enhancement backup no longer matches this audio lineage.
            try? fm.removeItem(at: preEnhanceBackupURL)
        } else {
            do {
                try fm.copyItem(at: fileURL, to: workingMP3URL)
            } catch {
                print("⚠️ [Sync] Failed to store audio from iCloud: \(error)")
                return
            }
        }

        isAwaitingRemoteAudio = false
        audioRevision = revision
        applyLocalAudioSwap()
        saveSession()
    }
```

`CloudSyncService.apply(record:)`, episodeAudio case: pass `revision: SyncRecordMapper.audioRevision(from: record)` through `applier.applyRemoteEpisodeAudio(...)`. Update the `SyncChangeApplier` protocol signature accordingly (and any test doubles).

`AppState+Sync.applyRemoteEpisodeAudio(episodeID:fileURL:revision:)`: forward `revision` to the open document; in the staging branch (no open document), replace the `guard !fm.fileExists` early-return with overwrite semantics:

```swift
        if fm.fileExists(atPath: destination.path) {
            let staged = directory.appendingPathComponent("remote-replacement.mp3")
            try? fm.removeItem(at: staged)
            do {
                try fm.copyItem(at: fileURL, to: staged)
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
                print("📝 [Sync] Replaced staged audio for an episode that is not open")
            } catch {
                print("⚠️ [Sync] Failed to replace staged audio from iCloud: \(error)")
            }
        } else {
            do {
                try fm.copyItem(at: fileURL, to: destination)
                print("📝 [Sync] Staged audio for an episode that has not arrived yet")
            } catch {
                print("⚠️ [Sync] Failed to stage audio from iCloud: \(error)")
            }
        }
```

- [ ] **Step 4: Run the tests to verify they pass**

Same command as Step 2. Expected: PASS, including all pre-existing sync tests.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "Adopt replacement audio from iCloud when a newer revision arrives"
```

---

### Task 6: UI - toolbar action, progress banner, player stop, AppState forwarding

**Files:**
- Modify: `ChapterPod/AppState.swift` (forwarders next to the existing `isConverting`/`isAwaitingRemoteAudio` forwarders)
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (menu items, banner, onReceive, export gate)

**Interfaces:**
- Consumes: everything from Tasks 2, 3.

- [ ] **Step 1: AppState forwarding**

In `AppState.swift`, next to the existing `selectedDocument` forwarders (grep `isAwaitingRemoteAudio`), add:

```swift
    var isEnhancing: Bool { selectedDocument?.isEnhancing ?? false }
    var enhancementStepLabel: String { selectedDocument?.enhancementStepLabel ?? "" }
    var enhancementProgress: Double { selectedDocument?.enhancementProgress ?? 0 }
    var canRevertEnhancement: Bool { selectedDocument?.canRevertEnhancement ?? false }

    func enhanceCurrentAudio() {
        #if os(macOS)
        selectedDocument?.enhanceAudio()
        #endif
    }

    func revertCurrentEnhancement() {
        #if os(macOS)
        selectedDocument?.revertEnhancement()
        #endif
    }
```

- [ ] **Step 2: Toolbar menu items (macOS only)**

In `EpisodeEditorView.swift`, inside the toolbar `Menu` that contains the "Export MP3..." button (around line 260), append after the existing items:

```swift
                        #if os(macOS)
                        if AudioEnhancementService.isAvailable {
                            Divider()
                            Button {
                                appState.enhanceCurrentAudio()
                            } label: {
                                Label("Enhance Audio", systemImage: "wand.and.stars")
                            }
                            .disabled(appState.isConverting || appState.isAwaitingRemoteAudio || appState.isEnhancing)

                            if appState.canRevertEnhancement {
                                Button {
                                    appState.revertCurrentEnhancement()
                                } label: {
                                    Label("Revert Enhanced Audio", systemImage: "arrow.uturn.backward")
                                }
                                .disabled(appState.isEnhancing)
                            }
                        }
                        #endif
```

- [ ] **Step 3: Progress banner**

Next to `ConversionProgressBanner` (bottom of `EpisodeEditorView.swift`), add:

```swift
struct EnhancementProgressBanner: View {
    let stepLabel: String
    let progress: Double

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(.secondary)

                Text(stepLabel)
                    .font(.subheadline)
                    .fontWeight(.medium)

                Spacer()

                Text("\(Int(progress * 100))%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            ProgressView(value: progress)
                .progressViewStyle(.linear)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }
}
```

And in `editorContent` where `ConversionProgressBanner` is shown (around line 77), extend the conditions:

```swift
                if appState.isEnhancing {
                    EnhancementProgressBanner(
                        stepLabel: appState.enhancementStepLabel,
                        progress: appState.enhancementProgress
                    )
                } else if appState.isConverting || appState.isAwaitingRemoteAudio {
                    ConversionProgressBanner(
                        progress: appState.conversionProgress,
                        isAwaitingRemoteAudio: appState.isAwaitingRemoteAudio
                    )
                }
```

- [ ] **Step 4: Stop the player when its file is about to be swapped**

On the editor's outermost content (same view that has the existing `.onChange(of: appState.currentEpisode?.sourceURL)` around line 134), add:

```swift
            .onReceive(NotificationCenter.default.publisher(for: .audioFileWillBeReplaced)) { note in
                guard let docID = note.object as? UUID,
                      case .document(let loadedID) = audioPlayer.source,
                      loadedID == docID else { return }
                audioPlayer.stop()
            }
```

(Check the real shape of `AudioPlayerService.source` / `PlaybackSource` in `Services/AudioPlayerService.swift` and adapt the pattern match.)

- [ ] **Step 5: Gate export while enhancing**

In the export button handler (the `if appState.isConverting { ... }` chain around line 262) add a branch before the export path:

```swift
                            } else if appState.isEnhancing {
                                appState.errorMessage = "Please wait for audio enhancement to complete"
```

and add `|| appState.isEnhancing` to that button's `.disabled(...)`. Apply the same two changes to the video export button if it has the same guard chain.

- [ ] **Step 6: Build both platforms, run the app-adjacent tests**

Run macOS build, iOS Simulator build (as Task 1 Step 6), and `xcodebuild ... -destination 'platform=macOS' test -only-testing:ChapterPodTests`.
Expected: both builds succeed, tests pass.

- [ ] **Step 7: Commit**

```bash
git add -A && git commit -m "Add Enhance Audio action, progress banner, and player handoff"
```

---

### Task 7: Full verification, docs, and wrap-up

**Files:**
- Modify: `CLAUDE.md` (feature documentation)

- [ ] **Step 1: Run the entire test suite and both builds**

```bash
swift test --package-path AudioLevelerCore
xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' test
xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build
```
Expected: everything green. If the full `test` action has scheme/test-plan issues, fall back to `-only-testing:ChapterPodTests` and say so in the report.

- [ ] **Step 2: Document the feature in CLAUDE.md**

Add an "Audio enhancement" subsection under "Features and Key Services" covering: macOS-only (`AudioEnhancementService` + vendored `AudioLevelerCore` local package, ffmpeg via bundle-first-then-Homebrew lookup, hidden when missing); the pipeline (arnndn bd.rnnn -> speechnorm -> two-pass loudnorm -16 LUFS, re-encode via SwiftLAME at `mp3Quality`); atomic swap with `pre-enhance.mp3` backup and Revert; `.audioFileWillBeReplaced` notification; `audioRevision` on the EpisodeAudio record replacing the write-once policy (record still one-per-episode, same name; a fetched newer revision replaces local audio); session.json v2 `audioRevision` field; the `audio_enhanced` analytics event. Also update the existing sync section's "write-once" wording to "replace-with-newer, keyed by audioRevision".

- [ ] **Step 3: Commit**

```bash
git add -A && git commit -m "Document the audio enhancement feature"
```

**Release notes for the controller's final report (not a task):** the CloudKit production schema gains a field (`audioRevision` on EpisodeAudio); it must be deployed Development -> Production in the CloudKit Console before the next TestFlight build, or synced enhancements will fail for testers. Manual QA that only Matt can do: enhance a real episode on the Mac, confirm the banner steps, A/B by ear, confirm Revert, and (multi-device) confirm the enhanced audio lands on an iPhone with the waveform rebuilt.
