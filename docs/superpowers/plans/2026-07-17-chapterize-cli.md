# Chapterize CLI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A standalone `chapterize` CLI that stages audio + SRT/VTT files into an app group inbox and opens the Chapterize app, plus an `InboxService` in the app that ingests those drops as new documents.

**Architecture:** The CLI (new repo at `/Users/matt/Apps/chapterize`) copies files into `~/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/` (assemble in `Staging/<UUID>/`, write `manifest.json` last, atomically rename into `Inbox/<UUID>/`), then launches the app by bundle ID. The app (this repo) gains a macOS-only app group entitlement and an `InboxService` that scans the inbox at launch, watches it while running, and re-scans on activation, feeding each drop through the existing `AppState.addDocument(from:)` import path.

**Tech Stack:** Swift 6 SPM package with swift-argument-parser and swift-testing (CLI); SwiftUI/XCTest in the existing ChapterPod Xcode project (app); Homebrew formula in mattbirchler/homebrew-tap.

**Spec:** `docs/superpowers/specs/2026-07-17-chapterize-cli-design.md`

## Global Constraints

- Never use em dashes (the "—" character) in any user-facing text: CLI help, error messages, README, release notes, app UI strings.
- Do NOT build the ChapterPod Xcode project or run its tests yourself. The user builds and tests in Xcode. CLI package builds/tests via `swift build` / `swift test` are fine and encouraged.
- App group ID is exactly `ZPU7B69KH3.birchtree.ChapterPod`. App bundle ID is `birchtree.ChapterPod`.
- Manifest fields (schemaVersion 1): `schemaVersion` Int, `audioFilename` String, `subtitleFilename` String?, `sourcePath` String, `cliVersion` String, `createdAt` ISO 8601 String. `createdAt` is an opaque string on the app side (never Date-decoded).
- Accepted audio extensions: mp3, m4a, mp4, m4b, wav, wave, aif, aiff (case-insensitive). Subtitles: srt, vtt.
- Exit codes: 0 success, 1 bad input or usage, 2 handoff failure (app missing, staging or open failure).
- GitHub releases get human-written release notes, never auto-generated ones alone.
- The app-side change ships in app version 1.6 (current is 1.5.2). The CLI README states that minimum.
- Commits in ChapterPod use plain imperative subjects like the existing history (no conventional-commit prefixes).

---

### Task 1: Scaffold the chapterize CLI package

**Files:**
- Create: `/Users/matt/Apps/chapterize/Package.swift`
- Create: `/Users/matt/Apps/chapterize/.gitignore`
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/CLIInfo.swift`
- Create: `/Users/matt/Apps/chapterize/Sources/chapterize/main.swift`
- Test: `/Users/matt/Apps/chapterize/Tests/ChapterizeKitTests/CLIInfoTests.swift`

**Interfaces:**
- Consumes: nothing (first task)
- Produces: `CLIInfo.version: String`, `CLIInfo.appBundleID: String` in module `ChapterizeKit`; an executable target named `chapterize` whose real command is filled in by Task 5.

- [ ] **Step 1: Create the package skeleton**

```bash
mkdir -p /Users/matt/Apps/chapterize/Sources/ChapterizeKit \
         /Users/matt/Apps/chapterize/Sources/chapterize \
         /Users/matt/Apps/chapterize/Tests/ChapterizeKitTests \
         /Users/matt/Apps/chapterize/Scripts
cd /Users/matt/Apps/chapterize && git init
```

`Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "chapterize",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "ChapterizeKit"),
        .executableTarget(
            name: "chapterize",
            dependencies: [
                "ChapterizeKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "ChapterizeKitTests", dependencies: ["ChapterizeKit"]),
    ]
)
```

`.gitignore`:

```
.build/
build/
.DS_Store
```

`Sources/ChapterizeKit/CLIInfo.swift`:

```swift
public enum CLIInfo {
    public static let version = "1.0.0"
    public static let appBundleID = "birchtree.ChapterPod"
}
```

`Sources/chapterize/main.swift` (placeholder until Task 5):

```swift
import ChapterizeKit

print("chapterize \(CLIInfo.version)")
```

- [ ] **Step 2: Write the failing test**

`Tests/ChapterizeKitTests/CLIInfoTests.swift`:

```swift
import Testing
@testable import ChapterizeKit

@Test func versionIsSemver() {
    let parts = CLIInfo.version.split(separator: ".")
    #expect(parts.count == 3)
    #expect(parts.allSatisfy { Int($0) != nil })
}

@Test func bundleIDMatchesApp() {
    #expect(CLIInfo.appBundleID == "birchtree.ChapterPod")
}
```

- [ ] **Step 3: Build and test**

Run: `cd /Users/matt/Apps/chapterize && swift test`
Expected: both tests PASS (the "failing first" cycle is trivial here; the deliverable is a package that resolves dependencies, builds, and tests green).

Run: `swift run chapterize`
Expected output: `chapterize 1.0.0`

- [ ] **Step 4: Commit**

```bash
cd /Users/matt/Apps/chapterize
git add -A
git commit -m "Scaffold chapterize CLI package"
```

---

### Task 2: Manifest model and inbox locations (ChapterizeKit)

**Files:**
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/InboxManifest.swift`
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/InboxLocation.swift`
- Test: `/Users/matt/Apps/chapterize/Tests/ChapterizeKitTests/ManifestTests.swift`

**Interfaces:**
- Consumes: `CLIInfo` from Task 1.
- Produces:
  - `InboxManifest(audioFilename: String, subtitleFilename: String?, sourcePath: String, cliVersion: String, createdAt: Date)` with stored properties `schemaVersion: Int` (always 1), `audioFilename`, `subtitleFilename`, `sourcePath`, `cliVersion`, `createdAt: String`; method `encodedJSON() throws -> Data`.
  - `InboxLocation.appGroupID: String`, `InboxLocation.inboxURL(home: URL) -> URL`, `InboxLocation.stagingURL(home: URL) -> URL`.

- [ ] **Step 1: Write the failing tests**

`Tests/ChapterizeKitTests/ManifestTests.swift`:

```swift
import Foundation
import Testing
@testable import ChapterizeKit

@Test func manifestRoundTrips() throws {
    let manifest = InboxManifest(
        audioFilename: "ep.mp3",
        subtitleFilename: "ep.srt",
        sourcePath: "/Users/me/ep.mp3",
        cliVersion: "1.0.0",
        createdAt: Date(timeIntervalSince1970: 1_752_800_000)
    )
    let data = try manifest.encodedJSON()
    let decoded = try JSONDecoder().decode(InboxManifest.self, from: data)
    #expect(decoded == manifest)
    #expect(decoded.schemaVersion == 1)
    #expect(decoded.createdAt.hasSuffix("Z"))
}

@Test func manifestOmittedSubtitleIsNil() throws {
    let manifest = InboxManifest(
        audioFilename: "ep.mp3",
        subtitleFilename: nil,
        sourcePath: "/Users/me/ep.mp3",
        cliVersion: "1.0.0",
        createdAt: Date()
    )
    let decoded = try JSONDecoder().decode(InboxManifest.self, from: manifest.encodedJSON())
    #expect(decoded.subtitleFilename == nil)
}

@Test func inboxPathsLiveInGroupContainer() {
    let home = URL(fileURLWithPath: "/Users/me")
    #expect(InboxLocation.inboxURL(home: home).path ==
        "/Users/me/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/Inbox")
    #expect(InboxLocation.stagingURL(home: home).path ==
        "/Users/me/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/Staging")
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test`
Expected: FAIL to compile ("cannot find 'InboxManifest' in scope").

- [ ] **Step 3: Implement**

`Sources/ChapterizeKit/InboxManifest.swift`:

```swift
import Foundation

public struct InboxManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let audioFilename: String
    public let subtitleFilename: String?
    public let sourcePath: String
    public let cliVersion: String
    public let createdAt: String

    public init(
        audioFilename: String,
        subtitleFilename: String?,
        sourcePath: String,
        cliVersion: String,
        createdAt: Date
    ) {
        self.schemaVersion = 1
        self.audioFilename = audioFilename
        self.subtitleFilename = subtitleFilename
        self.sourcePath = sourcePath
        self.cliVersion = cliVersion
        self.createdAt = ISO8601DateFormatter().string(from: createdAt)
    }

    public func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
```

`Sources/ChapterizeKit/InboxLocation.swift`:

```swift
import Foundation

public enum InboxLocation {
    public static let appGroupID = "ZPU7B69KH3.birchtree.ChapterPod"

    public static func groupContainerURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent(appGroupID, isDirectory: true)
    }

    public static func inboxURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        groupContainerURL(home: home).appendingPathComponent("Inbox", isDirectory: true)
    }

    public static func stagingURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        groupContainerURL(home: home).appendingPathComponent("Staging", isDirectory: true)
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "Add inbox manifest model and group container locations"
```

---

### Task 3: Input validation and sidecar pairing (ChapterizeKit)

**Files:**
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/CLIError.swift`
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/InputValidator.swift`
- Test: `/Users/matt/Apps/chapterize/Tests/ChapterizeKitTests/InputValidatorTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces:
  - `CLIError` enum: `.usage(String)`, `.fileNotFound(String)`, `.unsupportedType(String)`, `.appNotInstalled`, `.stagingFailed(String)`, `.openFailed(String)`; properties `exitCode: Int32` (1 for usage/fileNotFound/unsupportedType, 2 otherwise) and `message: String`.
  - `DropPlan` struct: `audioURL: URL`, `subtitleURL: URL?`.
  - `InputValidator.plans(audioPaths: [String], subtitlePath: String?, autoPairSidecars: Bool) throws -> [DropPlan]`.

- [ ] **Step 1: Write the failing tests**

`Tests/ChapterizeKitTests/InputValidatorTests.swift`:

```swift
import Foundation
import Testing
@testable import ChapterizeKit

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("chapterize-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func touch(_ url: URL) throws {
    try Data("x".utf8).write(to: url)
}

@Test func acceptsAudioWithExplicitSubtitle() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("ep.mp3")
    let subs = dir.appendingPathComponent("other.vtt")
    try touch(audio); try touch(subs)

    let plans = try InputValidator.plans(
        audioPaths: [audio.path], subtitlePath: subs.path, autoPairSidecars: true)
    #expect(plans.count == 1)
    #expect(plans[0].audioURL.lastPathComponent == "ep.mp3")
    #expect(plans[0].subtitleURL?.lastPathComponent == "other.vtt")
}

@Test func pairsSidecarSRTOverVTT() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("ep.wav")
    try touch(audio)
    try touch(dir.appendingPathComponent("ep.srt"))
    try touch(dir.appendingPathComponent("ep.vtt"))

    let plans = try InputValidator.plans(
        audioPaths: [audio.path], subtitlePath: nil, autoPairSidecars: true)
    #expect(plans[0].subtitleURL?.lastPathComponent == "ep.srt")
}

@Test func noAutoSubsSkipsSidecar() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("ep.mp3")
    try touch(audio)
    try touch(dir.appendingPathComponent("ep.srt"))

    let plans = try InputValidator.plans(
        audioPaths: [audio.path], subtitlePath: nil, autoPairSidecars: false)
    #expect(plans[0].subtitleURL == nil)
}

@Test func rejectsSubtitleFlagWithMultipleAudio() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("a.mp3")
    let b = dir.appendingPathComponent("b.mp3")
    let s = dir.appendingPathComponent("a.srt")
    try touch(a); try touch(b); try touch(s)

    #expect(throws: CLIError.self) {
        try InputValidator.plans(
            audioPaths: [a.path, b.path], subtitlePath: s.path, autoPairSidecars: true)
    }
}

@Test func rejectsMissingFileAndBadExtensions() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = dir.appendingPathComponent("nope.mp3")
    #expect(throws: CLIError.self) {
        try InputValidator.plans(audioPaths: [missing.path], subtitlePath: nil, autoPairSidecars: true)
    }

    let text = dir.appendingPathComponent("notes.txt")
    try touch(text)
    #expect(throws: CLIError.self) {
        try InputValidator.plans(audioPaths: [text.path], subtitlePath: nil, autoPairSidecars: true)
    }
}

@Test func exitCodesMatchSpec() {
    #expect(CLIError.usage("x").exitCode == 1)
    #expect(CLIError.fileNotFound("x").exitCode == 1)
    #expect(CLIError.unsupportedType("x").exitCode == 1)
    #expect(CLIError.appNotInstalled.exitCode == 2)
    #expect(CLIError.stagingFailed("x").exitCode == 2)
    #expect(CLIError.openFailed("x").exitCode == 2)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test`
Expected: FAIL to compile ("cannot find 'InputValidator'").

- [ ] **Step 3: Implement**

`Sources/ChapterizeKit/CLIError.swift`:

```swift
import Foundation

public enum CLIError: Error, Equatable {
    case usage(String)
    case fileNotFound(String)
    case unsupportedType(String)
    case appNotInstalled
    case stagingFailed(String)
    case openFailed(String)

    public var exitCode: Int32 {
        switch self {
        case .usage, .fileNotFound, .unsupportedType: return 1
        case .appNotInstalled, .stagingFailed, .openFailed: return 2
        }
    }

    public var message: String {
        switch self {
        case .usage(let detail):
            return detail
        case .fileNotFound(let path):
            return "File not found: \(path)"
        case .unsupportedType(let path):
            return "Unsupported file type: \(path). Audio must be mp3, m4a, mp4, m4b, wav, or aiff; subtitles must be srt or vtt."
        case .appNotInstalled:
            return "The Chapterize app is not installed. Get it from the Mac App Store, then try again."
        case .stagingFailed(let detail):
            return "Could not hand files to Chapterize: \(detail)"
        case .openFailed(let detail):
            return "Could not open Chapterize: \(detail)"
        }
    }
}
```

`Sources/ChapterizeKit/InputValidator.swift`:

```swift
import Foundation

public struct DropPlan: Equatable, Sendable {
    public let audioURL: URL
    public let subtitleURL: URL?

    public init(audioURL: URL, subtitleURL: URL?) {
        self.audioURL = audioURL
        self.subtitleURL = subtitleURL
    }
}

public enum InputValidator {
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "mp4", "m4b", "wav", "aiff"]
    public static let subtitleExtensions: Set<String> = ["srt", "vtt"]

    public static func plans(
        audioPaths: [String],
        subtitlePath: String?,
        autoPairSidecars: Bool
    ) throws -> [DropPlan] {
        guard !audioPaths.isEmpty else {
            throw CLIError.usage("Provide at least one audio file, or use --open to just open the app.")
        }
        if subtitlePath != nil && audioPaths.count != 1 {
            throw CLIError.usage("--subtitles can only be used with a single audio file.")
        }

        var explicitSubtitle: URL?
        if let subtitlePath {
            let url = resolved(subtitlePath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CLIError.fileNotFound(url.path)
            }
            guard subtitleExtensions.contains(url.pathExtension.lowercased()) else {
                throw CLIError.unsupportedType(url.path)
            }
            explicitSubtitle = url
        }

        return try audioPaths.map { path in
            let url = resolved(path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CLIError.fileNotFound(url.path)
            }
            guard audioExtensions.contains(url.pathExtension.lowercased()) else {
                throw CLIError.unsupportedType(url.path)
            }
            let subtitle = explicitSubtitle ?? (autoPairSidecars ? sidecar(for: url) : nil)
            return DropPlan(audioURL: url, subtitleURL: subtitle)
        }
    }

    static func resolved(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    static func sidecar(for audioURL: URL) -> URL? {
        let base = audioURL.deletingPathExtension()
        for ext in ["srt", "vtt"] {
            let candidate = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "Add input validation and sidecar subtitle pairing"
```

---

### Task 4: Stager (ChapterizeKit)

**Files:**
- Create: `/Users/matt/Apps/chapterize/Sources/ChapterizeKit/Stager.swift`
- Test: `/Users/matt/Apps/chapterize/Tests/ChapterizeKitTests/StagerTests.swift`

**Interfaces:**
- Consumes: `DropPlan`, `InboxManifest`, `InboxLocation`, `CLIError`, `CLIInfo`.
- Produces: `StagedDrop` struct (`dropURL: URL`, `manifest: InboxManifest`); `Stager.stage(_ plan: DropPlan, home: URL, cliVersion: String, now: Date) throws -> StagedDrop`.

- [ ] **Step 1: Write the failing tests**

`Tests/ChapterizeKitTests/StagerTests.swift`:

```swift
import Foundation
import Testing
@testable import ChapterizeKit

private func makeFixture() throws -> (home: URL, audio: URL, subs: URL) {
    let fm = FileManager.default
    let home = fm.temporaryDirectory
        .appendingPathComponent("chapterize-home-\(UUID().uuidString)", isDirectory: true)
    let src = home.appendingPathComponent("src", isDirectory: true)
    try fm.createDirectory(at: src, withIntermediateDirectories: true)
    let audio = src.appendingPathComponent("ep.mp3")
    let subs = src.appendingPathComponent("ep.srt")
    try Data("audio".utf8).write(to: audio)
    try Data("subs".utf8).write(to: subs)
    return (home, audio, subs)
}

@Test func stagesCompleteDropIntoInbox() throws {
    let (home, audio, subs) = try makeFixture()
    defer { try? FileManager.default.removeItem(at: home) }

    let drop = try Stager.stage(
        DropPlan(audioURL: audio, subtitleURL: subs),
        home: home, cliVersion: "1.0.0", now: Date())

    let inbox = InboxLocation.inboxURL(home: home)
    #expect(drop.dropURL.deletingLastPathComponent().path == inbox.path)
    #expect(FileManager.default.fileExists(atPath: drop.dropURL.appendingPathComponent("ep.mp3").path))
    #expect(FileManager.default.fileExists(atPath: drop.dropURL.appendingPathComponent("ep.srt").path))

    let manifestData = try Data(contentsOf: drop.dropURL.appendingPathComponent("manifest.json"))
    let manifest = try JSONDecoder().decode(InboxManifest.self, from: manifestData)
    #expect(manifest.audioFilename == "ep.mp3")
    #expect(manifest.subtitleFilename == "ep.srt")
    #expect(manifest.sourcePath == audio.path)

    // Staging area holds no leftovers after a successful stage.
    let stagingContents = (try? FileManager.default.contentsOfDirectory(
        atPath: InboxLocation.stagingURL(home: home).path)) ?? []
    #expect(stagingContents.isEmpty)
}

@Test func stagesAudioOnlyDrop() throws {
    let (home, audio, _) = try makeFixture()
    defer { try? FileManager.default.removeItem(at: home) }

    let drop = try Stager.stage(
        DropPlan(audioURL: audio, subtitleURL: nil),
        home: home, cliVersion: "1.0.0", now: Date())
    #expect(drop.manifest.subtitleFilename == nil)
    let contents = try FileManager.default.contentsOfDirectory(atPath: drop.dropURL.path).sorted()
    #expect(contents == ["ep.mp3", "manifest.json"])
}

@Test func distinctDropsGetDistinctFolders() throws {
    let (home, audio, _) = try makeFixture()
    defer { try? FileManager.default.removeItem(at: home) }

    let plan = DropPlan(audioURL: audio, subtitleURL: nil)
    let a = try Stager.stage(plan, home: home, cliVersion: "1.0.0", now: Date())
    let b = try Stager.stage(plan, home: home, cliVersion: "1.0.0", now: Date())
    #expect(a.dropURL != b.dropURL)
}

@Test func unreadableAudioThrowsStagingFailed() throws {
    let (home, audio, _) = try makeFixture()
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.removeItem(at: audio)

    #expect(throws: CLIError.self) {
        try Stager.stage(
            DropPlan(audioURL: audio, subtitleURL: nil),
            home: home, cliVersion: "1.0.0", now: Date())
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test`
Expected: FAIL to compile ("cannot find 'Stager'").

- [ ] **Step 3: Implement**

`Sources/ChapterizeKit/Stager.swift`:

```swift
import Foundation

public struct StagedDrop: Equatable, Sendable {
    public let dropURL: URL
    public let manifest: InboxManifest
}

public enum Stager {
    /// Assembles the drop in Staging/<UUID>, writes manifest.json last, then
    /// atomically renames the folder into Inbox/<UUID>. The rename is the
    /// completion signal the app's directory watcher relies on, so the app
    /// only ever sees finished drops.
    public static func stage(
        _ plan: DropPlan,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        cliVersion: String = CLIInfo.version,
        now: Date = Date()
    ) throws -> StagedDrop {
        let fm = FileManager.default
        let id = UUID().uuidString
        let stagingFolder = InboxLocation.stagingURL(home: home)
            .appendingPathComponent(id, isDirectory: true)
        let inboxFolder = InboxLocation.inboxURL(home: home)
            .appendingPathComponent(id, isDirectory: true)

        do {
            try fm.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
            try fm.createDirectory(at: InboxLocation.inboxURL(home: home), withIntermediateDirectories: true)

            try fm.copyItem(
                at: plan.audioURL,
                to: stagingFolder.appendingPathComponent(plan.audioURL.lastPathComponent))
            if let subtitleURL = plan.subtitleURL {
                try fm.copyItem(
                    at: subtitleURL,
                    to: stagingFolder.appendingPathComponent(subtitleURL.lastPathComponent))
            }

            let manifest = InboxManifest(
                audioFilename: plan.audioURL.lastPathComponent,
                subtitleFilename: plan.subtitleURL?.lastPathComponent,
                sourcePath: plan.audioURL.path,
                cliVersion: cliVersion,
                createdAt: now)
            try manifest.encodedJSON().write(
                to: stagingFolder.appendingPathComponent("manifest.json"),
                options: .atomic)

            try fm.moveItem(at: stagingFolder, to: inboxFolder)
            return StagedDrop(dropURL: inboxFolder, manifest: manifest)
        } catch {
            try? fm.removeItem(at: stagingFolder)
            throw CLIError.stagingFailed(
                "\(error.localizedDescription) If macOS asked whether to allow access to data from other apps, allow it and run the command again.")
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "Add stager that assembles drops and renames them into the inbox"
```

---

### Task 5: Command, app launcher, and JSON output (executable target)

**Files:**
- Create: `/Users/matt/Apps/chapterize/Sources/chapterize/AppLauncher.swift`
- Create: `/Users/matt/Apps/chapterize/Sources/chapterize/ChapterizeCommand.swift`
- Modify: `/Users/matt/Apps/chapterize/Sources/chapterize/main.swift` (replace placeholder)
- Test: `/Users/matt/Apps/chapterize/Tests/ChapterizeKitTests/` (no new file; command parsing is exercised by the smoke steps below because the executable target is not importable from tests)

**Interfaces:**
- Consumes: everything from Tasks 1 to 4.
- Produces: the final `chapterize` binary behavior. Flags: positional `audioFiles: [String]`, `-s/--subtitles <path>`, `--no-auto-subs`, `--no-open`, `--open`, `--json`, `-q/--quiet`, plus ArgumentParser's `--version` and `--help`.

- [ ] **Step 1: Implement AppLauncher**

`Sources/chapterize/AppLauncher.swift`:

```swift
import AppKit
import ChapterizeKit
import Foundation

enum AppLauncher {
    static func isAppInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: CLIInfo.appBundleID) != nil
    }

    static func openApp() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", CLIInfo.appBundleID]
        do {
            try process.run()
        } catch {
            throw CLIError.openFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CLIError.openFailed("open exited with status \(process.terminationStatus)")
        }
    }
}
```

- [ ] **Step 2: Implement the command**

`Sources/chapterize/ChapterizeCommand.swift`:

```swift
import ArgumentParser
import ChapterizeKit
import Foundation

struct ChapterizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "chapterize",
        abstract: "Load audio and subtitle files into the Chapterize app.",
        discussion: """
            Copies audio files (with optional SRT or VTT subtitles) into the \
            Chapterize Mac app as new documents, then opens the app. Subtitle \
            files sitting next to an audio file with the same name are picked \
            up automatically.
            """,
        version: CLIInfo.version
    )

    @Argument(help: "Audio files to load (mp3, m4a, mp4, m4b, wav, wave, aif, aiff).")
    var audioFiles: [String] = []

    @Option(name: [.customShort("s"), .customLong("subtitles")],
            help: "Subtitle file (srt or vtt). Only valid with a single audio file.")
    var subtitles: String?

    @Flag(name: .customLong("no-auto-subs"),
          help: "Do not auto-pair sidecar subtitle files by basename.")
    var noAutoSubs = false

    @Flag(name: .customLong("no-open"), help: "Stage files without opening the app.")
    var noOpen = false

    @Flag(name: .customLong("open"), help: "Just open the app without loading files.")
    var openOnly = false

    @Flag(name: .customLong("json"), help: "Print a machine-readable JSON summary to stdout.")
    var json = false

    @Flag(name: [.customShort("q"), .customLong("quiet")], help: "Suppress progress output.")
    var quiet = false

    func run() throws {
        if noOpen && openOnly {
            throw CLIError.usage("--open and --no-open cannot be combined.")
        }
        if openOnly {
            guard audioFiles.isEmpty else {
                throw CLIError.usage("--open does not take file arguments.")
            }
            guard AppLauncher.isAppInstalled() else { throw CLIError.appNotInstalled }
            try AppLauncher.openApp()
            emitSummary(staged: [], opened: true)
            return
        }
        guard !audioFiles.isEmpty else {
            throw CLIError.usage("Provide at least one audio file, or use --open to just open the app.")
        }
        guard AppLauncher.isAppInstalled() else { throw CLIError.appNotInstalled }

        let plans = try InputValidator.plans(
            audioPaths: audioFiles,
            subtitlePath: subtitles,
            autoPairSidecars: !noAutoSubs)

        var staged: [StagedDrop] = []
        for plan in plans {
            progress("Staging \(plan.audioURL.lastPathComponent)...")
            staged.append(try Stager.stage(plan))
        }

        if !noOpen {
            progress("Opening Chapterize...")
            try AppLauncher.openApp()
        }
        emitSummary(staged: staged, opened: !noOpen, plans: plans)
    }

    private func progress(_ text: String) {
        guard !quiet else { return }
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    private struct Summary: Codable {
        struct Item: Codable {
            let audio: String
            let subtitles: String?
            let drop: String
        }
        let staged: [Item]
        let opened: Bool
    }

    private func emitSummary(staged: [StagedDrop], opened: Bool, plans: [DropPlan] = []) {
        if json {
            let summary = Summary(
                staged: zip(staged, plans).map { drop, plan in
                    Summary.Item(
                        audio: plan.audioURL.path,
                        subtitles: plan.subtitleURL?.path,
                        drop: drop.dropURL.path)
                },
                opened: opened)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(summary), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return
        }
        guard !quiet else { return }
        for (drop, plan) in zip(staged, plans) {
            if let sub = plan.subtitleURL {
                print("Loaded \(drop.manifest.audioFilename) with \(sub.lastPathComponent)")
            } else {
                print("Loaded \(drop.manifest.audioFilename)")
            }
        }
        if staged.isEmpty && opened {
            print("Opened Chapterize")
        }
    }
}
```

- [ ] **Step 3: Replace main.swift**

`Sources/chapterize/main.swift`:

```swift
import ArgumentParser
import ChapterizeKit
import Foundation

do {
    let command = try ChapterizeCommand.parse()
    try command.run()
} catch let error as CLIError {
    FileHandle.standardError.write(Data(("chapterize: " + error.message + "\n").utf8))
    exit(error.exitCode)
} catch {
    // ArgumentParser errors: help/version exit 0, parse failures exit 1.
    let exitCode = ChapterizeCommand.exitCode(for: error)
    let message = ChapterizeCommand.fullMessage(for: error)
    if exitCode.isSuccess {
        print(message)
        exit(0)
    }
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
```

- [ ] **Step 4: Build and smoke-test every flag path**

```bash
cd /Users/matt/Apps/chapterize && swift build
BIN=.build/debug/chapterize

$BIN --help                            # exit 0, shows all flags
$BIN --version                         # exit 0, prints 1.0.0
$BIN; echo "exit=$?"                   # usage error on stderr, exit=1
$BIN missing.mp3; echo "exit=$?"       # file not found, exit=1
$BIN --open --no-open; echo "exit=$?"  # usage error, exit=1
```

Then a real staging run (Chapterize is installed on this machine via Xcode builds, so the install check passes):

```bash
cd "$(mktemp -d)"
cp /System/Library/Sounds/Submarine.aiff test.aiff
printf '1\n00:00:01,000 --> 00:00:02,000\nHello\n' > test.srt
$BIN test.aiff --no-open --json
```

Expected: JSON summary on stdout with `"subtitles"` ending in `test.srt` (sidecar auto-paired), and a complete drop folder visible under `~/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/Inbox/`. Note: macOS may show an "access data from other apps" permission prompt on the first staging run; approve it.

Then clean up the staged drop (the app cannot ingest it yet):

```bash
rm -rf ~/Library/Group\ Containers/ZPU7B69KH3.birchtree.ChapterPod/Inbox/*
```

- [ ] **Step 5: Run the full test suite**

Run: `swift test`
Expected: PASS (all Kit tests still green).

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "Add chapterize command with staging, open, and JSON output"
```

---

### Task 6: README and release script (CLI repo)

**Files:**
- Create: `/Users/matt/Apps/chapterize/README.md`
- Create: `/Users/matt/Apps/chapterize/Scripts/release.sh`

**Interfaces:**
- Consumes: the finished binary behavior from Task 5.
- Produces: `Scripts/release.sh <version>` producing `build/chapterize-<version>.zip` plus its sha256 (used by Task 10).

- [ ] **Step 1: Write README.md**

```markdown
# chapterize

Load audio and subtitle files into the [Chapterize](https://apps.apple.com/app/chapterize)
Mac app from the command line. Point it at an episode (with optional SRT or
VTT subtitles) and it appears in Chapterize as a new document, ready for
chapter editing.

Pairs well with [quicksubs](https://github.com/mattbirchler/quicksubs):
transcribe an episode, then hand the audio and transcript straight to
Chapterize.

## Install

```sh
brew install mattbirchler/tap/chapterize
```

Requires macOS 26 (Tahoe) or later, and Chapterize 1.6 or later.

## Usage

```sh
chapterize episode.mp3                 # load into the app, then open it
chapterize ep.mp3 -s ep.srt            # load with a specific subtitle file
chapterize a.mp3 b.mp3                 # load two documents at once
chapterize ep.mp3 --no-open            # stage without opening the app
chapterize --open                      # just open the app
chapterize ep.mp3 --json -q            # silent run, JSON result on stdout
```

Audio can be mp3, m4a, mp4, m4b, wav, or aiff (non-MP3 formats are converted
inside the app, exactly like a drag-and-drop import). A subtitle file sitting
next to the audio with the same name (`ep.mp3` plus `ep.srt` or `ep.vtt`) is
picked up automatically; `--no-auto-subs` turns that off.

Progress goes to stderr and results go to stdout, so it pipes cleanly.

The first run may trigger a macOS prompt asking to allow access to data from
other apps. Approve it: the tool works by handing files to Chapterize's
inbox.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Bad input or usage error |
| 2 | Handoff failure (Chapterize not installed, staging or open failed) |
```

- [ ] **Step 2: Write Scripts/release.sh**

```bash
#!/bin/bash
# Builds, signs, notarizes, and packages the chapterize CLI for distribution.
#
#   ./Scripts/release.sh <version>        e.g. ./Scripts/release.sh 1.0.0
#
# Requirements:
#   - A "Developer ID Application" certificate in the login keychain.
#   - Notarization credentials: the App Store Connect API key env vars from
#     ChapterPod's fastlane/.env (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH)
#     are used automatically when that file exists; otherwise a keychain
#     profile named by NOTARY_PROFILE (default "chapterize-notary").
#
# Output: build/chapterize-<version>.zip, notarized and ready to attach to a
# GitHub release. Prints the sha256 for the Homebrew formula.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Usage: ./Scripts/release.sh <version>}"
NOTARY_PROFILE="${NOTARY_PROFILE:-chapterize-notary}"
ENV_FILE="${ENV_FILE:-$HOME/Apps/ChapterPod/fastlane/.env}"
ZIP_PATH="build/chapterize-${VERSION}.zip"

if [[ -f "$ENV_FILE" ]]; then
  set -a
  source "$ENV_FILE"
  set +a
fi

echo "Building chapterize ${VERSION} (release, universal)..."
swift build -c release --arch arm64 --arch x86_64

BIN=".build/apple/Products/Release/chapterize"
test -x "$BIN"

echo "Signing with Developer ID..."
codesign --force --options runtime --timestamp \
  --sign "Developer ID Application" \
  "$BIN"

echo "Zipping..."
mkdir -p build
rm -f "$ZIP_PATH"
ditto -c -k --keepParent "$BIN" "$ZIP_PATH"

echo "Submitting to the Apple notary service (this can take a few minutes)..."
if [[ -n "${ASC_KEY_PATH:-}" ]]; then
  xcrun notarytool submit "$ZIP_PATH" \
    --key "$ASC_KEY_PATH" \
    --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" \
    --wait
else
  xcrun notarytool submit "$ZIP_PATH" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait
fi

# Command-line tools cannot be stapled (no bundle). Gatekeeper checks the
# ticket online, and Homebrew installs skip quarantine anyway.

SHA256=$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')
echo ""
echo "Done: $ZIP_PATH"
echo "  sha256: $SHA256"
echo ""
echo "Next steps:"
echo "  1. Create a GitHub release with human-readable notes and attach the zip."
echo "  2. Update Formula/chapterize.rb in homebrew-tap with the URL and sha256."
```

- [ ] **Step 3: Verify script syntax and permissions**

```bash
chmod +x Scripts/release.sh
bash -n Scripts/release.sh && echo "syntax OK"
```

Expected: `syntax OK`.

- [ ] **Step 4: Commit**

```bash
git add -A && git commit -m "Add README and release script"
```

---

### Task 7: InboxService and manifest parsing (ChapterPod app)

**Files:**
- Create: `/Users/matt/Apps/ChapterPod/ChapterPod/Services/InboxService.swift`
- Modify: `/Users/matt/Apps/ChapterPod/ChapterPod/AppState.swift:195` (make `addDocument(from:)` return the document)
- Test: `/Users/matt/Apps/ChapterPod/ChapterPodTests/InboxServiceTests.swift`

The Xcode project uses filesystem-synchronized groups, so new files under `ChapterPod/` and `ChapterPodTests/` join their targets automatically.

**Interfaces:**
- Consumes: `AppState.addDocument(from:)`, `DocumentState.importSRTFile(from:)`, `DocumentState.isLoading` / `isConverting` / `errorMessage`.
- Produces:
  - `AppState.addDocument(from url: URL) async -> DocumentState` (now `@discardableResult`).
  - `InboxService` (macOS only, `ObservableObject`): `init(rootURL: URL? = nil)` (nil means the real app group container), `collectDrops() -> [Drop]`, `ingestPendingDrops() async`, `start(appState: AppState)`, `pruneStaleStaging(olderThan: TimeInterval)`; nested `InboxManifest` (Codable, fields per Global Constraints) and `Drop` (`folderURL`, `manifest`, `audioURL`, `subtitleURL`).

- [ ] **Step 1: Write the failing tests**

`ChapterPodTests/InboxServiceTests.swift`:

```swift
#if os(macOS)
import XCTest
@testable import ChapterPod

@MainActor
final class InboxServiceTests: XCTestCase {
    private var root: URL!
    private var service: InboxService!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        service = InboxService(rootURL: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func manifestJSON(audio: String = "ep.mp3", subtitle: String? = nil,
                              createdAt: String = "2026-07-17T10:00:00Z") -> String {
        let subtitleField = subtitle.map { "\"\($0)\"" } ?? "null"
        return """
        {"schemaVersion":1,"audioFilename":"\(audio)","subtitleFilename":\(subtitleField),
        "sourcePath":"/tmp/\(audio)","cliVersion":"1.0.0","createdAt":"\(createdAt)"}
        """
    }

    @discardableResult
    private func makeDrop(named name: String = UUID().uuidString,
                          files: [String],
                          manifest: String?) throws -> URL {
        let folder = root.appendingPathComponent("Inbox/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        if let manifest {
            try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        }
        return folder
    }

    func testCollectsCompleteDrop() throws {
        let folder = try makeDrop(files: ["ep.mp3", "ep.srt"],
                                  manifest: manifestJSON(subtitle: "ep.srt"))
        let drops = service.collectDrops()
        XCTAssertEqual(drops.count, 1)
        XCTAssertEqual(drops[0].folderURL.lastPathComponent, folder.lastPathComponent)
        XCTAssertEqual(drops[0].audioURL.lastPathComponent, "ep.mp3")
        XCTAssertEqual(drops[0].subtitleURL?.lastPathComponent, "ep.srt")
    }

    func testIgnoresFolderWithoutManifest() throws {
        let folder = try makeDrop(files: ["ep.mp3"], manifest: nil)
        XCTAssertTrue(service.collectDrops().isEmpty)
        // Folder is left alone; a copy may still be in progress.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeletesDropWithMalformedManifest() throws {
        let folder = try makeDrop(files: ["ep.mp3"], manifest: "not json at all")
        XCTAssertTrue(service.collectDrops().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeletesDropWhoseAudioIsMissing() throws {
        let folder = try makeDrop(files: [], manifest: manifestJSON())
        XCTAssertTrue(service.collectDrops().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDropsSortByCreatedAt() throws {
        try makeDrop(named: "b", files: ["ep.mp3"],
                     manifest: manifestJSON(createdAt: "2026-07-17T11:00:00Z"))
        try makeDrop(named: "a", files: ["ep.mp3"],
                     manifest: manifestJSON(createdAt: "2026-07-17T09:00:00Z"))
        let drops = service.collectDrops()
        XCTAssertEqual(drops.map { $0.folderURL.lastPathComponent }, ["a", "b"])
    }

    func testPruneStaleStagingRemovesOldEntriesOnly() throws {
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let old = staging.appendingPathComponent("old", isDirectory: true)
        let fresh = staging.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)

        service.pruneStaleStaging(olderThan: 3600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }
}
#endif
```

- [ ] **Step 2: Make addDocument return the document**

In `AppState.swift`, change the `addDocument(from:)` declaration (currently `func addDocument(from url: URL) async {` at line 195) to:

```swift
    @discardableResult
    func addDocument(from url: URL) async -> DocumentState {
```

and add `return doc` as the last line of the method body, after the existing `saveTabState()` call. No call sites need changes because of `@discardableResult`.

- [ ] **Step 3: Implement InboxService**

`ChapterPod/Services/InboxService.swift`:

```swift
//
//  InboxService.swift
//  ChapterPod
//
//  Ingests documents staged by the chapterize CLI. The CLI assembles each
//  drop in Staging/<UUID> inside the shared app group container, writes
//  manifest.json last, then renames the folder into Inbox/<UUID>. That
//  rename is what the directory watcher sees, so every event corresponds
//  to a complete drop.
//

#if os(macOS)
import AppKit
import Foundation

@MainActor
final class InboxService: ObservableObject {
    static let appGroupID = "ZPU7B69KH3.birchtree.ChapterPod"

    struct InboxManifest: Codable {
        let schemaVersion: Int
        let audioFilename: String
        let subtitleFilename: String?
        let sourcePath: String
        let cliVersion: String
        let createdAt: String
    }

    struct Drop {
        let folderURL: URL
        let manifest: InboxManifest
        let audioURL: URL
        let subtitleURL: URL?
    }

    private let rootURL: URL?
    private weak var appState: AppState?
    private var watcher: DispatchSourceFileSystemObject?
    private var activationObserver: NSObjectProtocol?
    private var started = false
    private var isIngesting = false
    private var rescanRequested = false

    private var inboxURL: URL? {
        rootURL?.appendingPathComponent("Inbox", isDirectory: true)
    }

    private var stagingURL: URL? {
        rootURL?.appendingPathComponent("Staging", isDirectory: true)
    }

    init(rootURL: URL? = nil) {
        self.rootURL = rootURL ?? FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID)
    }

    // MARK: - Lifecycle

    func start(appState: AppState) {
        guard !started, let inboxURL else { return }
        started = true
        self.appState = appState

        try? FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)
        pruneStaleStaging(olderThan: 3600)
        startWatching(inboxURL)

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.ingestPendingDrops()
            }
        }

        Task { await ingestPendingDrops() }
    }

    deinit {
        watcher?.cancel()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    private func startWatching(_ inboxURL: URL) {
        let fd = open(inboxURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.ingestPendingDrops()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: - Scanning

    /// Complete drops (folder + parseable manifest + audio file), oldest
    /// first. Malformed drops are deleted; folders without a manifest are
    /// left alone because a copy may still be in progress.
    func collectDrops() -> [Drop] {
        guard let inboxURL else { return [] }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: inboxURL, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var drops: [Drop] = []
        for folder in children {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                continue
            }
            let manifestURL = folder.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else { continue }
            do {
                let data = try Data(contentsOf: manifestURL)
                let manifest = try JSONDecoder().decode(InboxManifest.self, from: data)
                let audioURL = folder.appendingPathComponent(manifest.audioFilename)
                guard fm.fileExists(atPath: audioURL.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                var subtitleURL: URL?
                if let subtitleFilename = manifest.subtitleFilename {
                    let url = folder.appendingPathComponent(subtitleFilename)
                    guard fm.fileExists(atPath: url.path) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    subtitleURL = url
                }
                drops.append(Drop(
                    folderURL: folder, manifest: manifest,
                    audioURL: audioURL, subtitleURL: subtitleURL))
            } catch {
                print("⚠️ [Inbox] Removing malformed drop \(folder.lastPathComponent): \(error)")
                try? fm.removeItem(at: folder)
            }
        }
        return drops.sorted { $0.manifest.createdAt < $1.manifest.createdAt }
    }

    // MARK: - Ingestion

    func ingestPendingDrops() async {
        guard let appState else { return }
        if isIngesting {
            rescanRequested = true
            return
        }
        isIngesting = true
        defer { isIngesting = false }

        for drop in collectDrops() {
            let doc = await appState.addDocument(from: drop.audioURL)

            // Background conversion reads from the drop folder; wait for it
            // to finish before deleting the folder.
            while doc.isLoading || doc.isConverting {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }

            if let subtitleURL = drop.subtitleURL, doc.errorMessage == nil {
                doc.importSRTFile(from: subtitleURL)
            }
            try? FileManager.default.removeItem(at: drop.folderURL)
        }

        if rescanRequested {
            rescanRequested = false
            await ingestPendingDrops()
        }
    }

    // MARK: - Staging cleanup

    /// Removes Staging leftovers abandoned by a crashed CLI run.
    func pruneStaleStaging(olderThan age: TimeInterval) {
        guard let stagingURL else { return }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: stagingURL, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date(timeIntervalSinceNow: -age)
        for child in children {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: child)
            }
        }
    }
}
#endif
```

- [ ] **Step 4: Ask the user to run the tests**

Per project rules, do not build or test this Xcode project yourself. Ask the user: "Please run the ChapterPodTests suite in Xcode (or just InboxServiceTests) and report the results." All new tests should pass and existing tests stay green.

- [ ] **Step 5: Commit**

```bash
cd /Users/matt/Apps/ChapterPod
git add ChapterPod/Services/InboxService.swift ChapterPod/AppState.swift ChapterPodTests/InboxServiceTests.swift
git commit -m "Add InboxService for CLI document ingestion"
```

---

### Task 8: App group entitlement and lifecycle wiring (ChapterPod app)

**Files:**
- Create: `/Users/matt/Apps/ChapterPod/ChapterPod/ChapterPod-macOS.entitlements`
- Modify: `/Users/matt/Apps/ChapterPod/ChapterPod.xcodeproj/project.pbxproj` (two build configurations, next to the existing `CODE_SIGN_ENTITLEMENTS` lines at 432 and 496)
- Modify: `/Users/matt/Apps/ChapterPod/ChapterPod/ChapterPodApp.swift:17` (create and start the service)

**Interfaces:**
- Consumes: `InboxService.start(appState:)` from Task 7.
- Produces: a macOS app that ingests inbox drops at launch, while running, and on activation.

- [ ] **Step 1: Create the macOS entitlements file**

`ChapterPod/ChapterPod-macOS.entitlements`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.application-groups</key>
	<array>
		<string>ZPU7B69KH3.birchtree.ChapterPod</string>
	</array>
</dict>
</plist>
```

The iOS side keeps the existing empty `ChapterPod.entitlements`; the team-prefixed group ID is a macOS convention and must not reach the iOS provisioning profile.

- [ ] **Step 2: Point the macOS build at it**

In `project.pbxproj`, immediately after each of the two lines reading

```
				CODE_SIGN_ENTITLEMENTS = ChapterPod/ChapterPod.entitlements;
```

add:

```
				"CODE_SIGN_ENTITLEMENTS[sdk=macosx*]" = "ChapterPod/ChapterPod-macOS.entitlements";
```

(Both the Debug and Release configurations, around lines 432 and 496.)

- [ ] **Step 3: Wire the service into the app**

In `ChapterPodApp.swift`, add a state object below the existing three (line 19):

```swift
    #if os(macOS)
    @StateObject private var inboxService = InboxService()
    #endif
```

And inside the macOS main `Window` scene, extend the existing `.task` modifier on `ContentView()`:

```swift
                .task {
                    appState.purchaseManager = purchaseManager
                    await purchaseManager.checkEntitlement()
                    inboxService.start(appState: appState)
                }
```

`start` is idempotent (`started` guard), so window re-creation is harmless.

- [ ] **Step 4: Ask the user to build and verify**

Ask the user to build and run the macOS app in Xcode once, confirming:
1. The app builds for both macOS and iOS (the iOS build proves the entitlement split works).
2. On launch, `~/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/Inbox/` exists.

- [ ] **Step 5: Commit**

```bash
cd /Users/matt/Apps/ChapterPod
git add ChapterPod/ChapterPod-macOS.entitlements ChapterPod.xcodeproj/project.pbxproj ChapterPod/ChapterPodApp.swift
git commit -m "Ingest CLI inbox drops with app group entitlement"
```

---

### Task 9: End-to-end verification and docs (ChapterPod repo)

**Files:**
- Modify: `/Users/matt/Apps/ChapterPod/CLAUDE.md` (document the CLI handoff)
- Verify: full pipeline manually with the user

**Interfaces:**
- Consumes: everything.
- Produces: verified end-to-end behavior and updated project docs.

- [ ] **Step 1: End-to-end test with the app closed**

Ask the user to quit Chapterize, then run (using any real MP3 and matching SRT they have; the Task 5 smoke fixture works too):

```bash
/Users/matt/Apps/chapterize/.build/debug/chapterize episode.mp3 -s episode.srt
```

Expected: the app launches, a new document tab appears with the episode loaded and the transcript imported, the drop folder under `Inbox/` is gone, and the new tab is selected.

- [ ] **Step 2: End-to-end test with the app running**

With Chapterize still open, run the command again with another file.
Expected: a new tab appears within a second or two without relaunching, transcript included.

- [ ] **Step 3: Conversion-format test**

Run with a WAV or AIFF file: the document should appear with the conversion banner, and the inbox drop folder must survive until conversion finishes, then disappear.

- [ ] **Step 4: Update CLAUDE.md**

Add a bullet under "Features and Key Services" in `CLAUDE.md`:

```markdown
### CLI inbox - `InboxService`
- macOS only. The standalone `chapterize` CLI (repo: mattbirchler/chapterize,
  installed via mattbirchler/homebrew-tap) stages drops into the app group
  container (`ZPU7B69KH3.birchtree.ChapterPod`): each drop is
  `Inbox/<UUID>/` with the audio file, optional SRT/VTT, and a
  `manifest.json` written last (the CLI assembles in `Staging/` and renames
  in, so watcher events only fire for complete drops). `InboxService` scans
  at launch, watches the folder while running, re-scans on app activation,
  waits out background conversion before deleting a drop, and imports
  subtitles via `importSRTFile`. Entitlement lives in
  `ChapterPod-macOS.entitlements` (macOS build only).
```

- [ ] **Step 5: Commit**

```bash
cd /Users/matt/Apps/ChapterPod
git add CLAUDE.md
git commit -m "Document CLI inbox ingestion"
```

---

### Task 10: Publish the CLI repo, release 1.0.0, and add the tap formula

**Files:**
- Create: GitHub repo `mattbirchler/chapterize` (push of `/Users/matt/Apps/chapterize`)
- Create: `Formula/chapterize.rb` in a fresh clone of `mattbirchler/homebrew-tap` (clone to `/Users/matt/Apps/homebrew-tap`)

**Interfaces:**
- Consumes: `Scripts/release.sh` from Task 6.
- Produces: `brew install mattbirchler/tap/chapterize` working.

This task needs the user's Developer ID certificate and notarization credentials; run each step and surface any credential prompts to the user. Note the app-side support ships with app 1.6; if that has not shipped yet, still publish, since the README states the minimum app version.

- [ ] **Step 1: Create and push the GitHub repo**

```bash
cd /Users/matt/Apps/chapterize
gh repo create mattbirchler/chapterize --public --source=. --push \
  --description "Load audio and subtitle files into the Chapterize Mac app from the command line"
```

- [ ] **Step 2: Build, sign, and notarize**

```bash
./Scripts/release.sh 1.0.0
```

Expected: ends with `Done: build/chapterize-1.0.0.zip` and a sha256 line. If notarization credentials are missing, pause and ask the user to either confirm `ASC_KEY_PATH` points at a valid `.p8` in ChapterPod's `fastlane/.env` or run `xcrun notarytool store-credentials chapterize-notary` once.

- [ ] **Step 3: Create the release with human-written notes**

```bash
cd /Users/matt/Apps/chapterize
git tag v1.0.0 && git push --tags
gh release create v1.0.0 build/chapterize-1.0.0.zip --title "chapterize 1.0.0" --notes "First release. Load audio files (with optional SRT or VTT subtitles) into the Chapterize Mac app from the command line: chapterize episode.mp3 -s episode.srt stages the files and opens the app, ready for chapter editing. Supports mp3, m4a, mp4, m4b, wav, and aiff input, sidecar subtitle auto-pairing, a --json mode for automations, and a --no-open flag for staging without switching apps. Requires macOS 26 and Chapterize 1.6 or later."
```

- [ ] **Step 4: Add the formula**

```bash
gh repo clone mattbirchler/homebrew-tap /Users/matt/Apps/homebrew-tap
```

`/Users/matt/Apps/homebrew-tap/Formula/chapterize.rb` (replace `SHA256_FROM_RELEASE_SCRIPT` with the sha256 printed in Step 2):

```ruby
class Chapterize < Formula
  desc "Load audio and subtitle files into the Chapterize Mac app"
  homepage "https://github.com/mattbirchler/chapterize"
  url "https://github.com/mattbirchler/chapterize/releases/download/v1.0.0/chapterize-1.0.0.zip"
  sha256 "SHA256_FROM_RELEASE_SCRIPT"
  version "1.0.0"

  depends_on macos: :tahoe

  def install
    bin.install "chapterize"
  end

  test do
    assert_match "Chapterize", shell_output("#{bin}/chapterize --help")
  end
end
```

```bash
cd /Users/matt/Apps/homebrew-tap
git add Formula/chapterize.rb
git commit -m "Add chapterize formula"
git push
```

- [ ] **Step 5: Verify the install end to end**

```bash
brew install mattbirchler/tap/chapterize
chapterize --version
```

Expected: `1.0.0`. Then a final live check: `chapterize --open` opens Chapterize.
