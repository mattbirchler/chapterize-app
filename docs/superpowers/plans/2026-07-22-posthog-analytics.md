# PostHog Analytics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Vercel `AnalyticsService` with PostHog, and measure what share of users use the subtitles feature.

**Architecture:** A testable `AnalyticsEvent` value type describes each event (name, properties, person properties). An `AnalyticsSink` protocol separates event construction from delivery, so `PostHogSink` ships events in production while a spy sink verifies them in tests. An `Analytics` facade keeps every call site a single line.

**Tech Stack:** Swift 6, SwiftUI, posthog-ios 3.67.0 (already linked to the app target), swift-testing.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-22-posthog-analytics-design.md`
- PostHog project token: `<POSTHOG_PROJECT_TOKEN>`
- PostHog host: `https://us.i.posthog.com`
- Event names are snake_case; property keys are snake_case.
- Never send PII: no filenames, episode titles, show names, or transcript text. Counts, enums, and buckets only.
- No em dashes in any user-facing string.
- Analytics is fire-and-forget: never throws, never blocks the UI, never shows an error.
- No events at all when `ScreenshotDemo.isActive`.
- Build both platforms before committing:
  `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
  `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build`

---

### Task 1: Analytics event model and sink

**Files:**
- Create: `ChapterPod/Services/Analytics.swift`
- Test: `ChapterPodTests/AnalyticsTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `struct AnalyticsEvent { let name: String; let properties: [String: Any]; let personProperties: [String: Any]?; let personPropertiesSetOnce: [String: Any]? }`
  - Factories: `.appLaunched`, `.episodeExported(chapterCount: Int, hasArtwork: Bool)`, `.videoExported(resolution: String, contentMode: String)`, `.clipExported(segmentCount: Int)`, `.transcriptGenerated(segmentCount: Int, duration: TimeInterval)`, `.transcriptImported(source: TranscriptImportSource, format: String)`, `.transcriptExported(format: String)`, `.magicChaptersGenerated(chapterCount: Int)`, `.showAdded(source: String)`, `.purchaseCompleted(productID: String)`
  - `enum TranscriptImportSource: String { case drop, toolbar, cli }`
  - `enum AnalyticsDurationBucket { static func bucket(for: TimeInterval) -> String }`
  - `protocol AnalyticsSink { func capture(_ event: AnalyticsEvent) }`

- [ ] **Step 1: Write the failing tests**

```swift
//
//  AnalyticsTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@Suite("Analytics events")
struct AnalyticsTests {

    @Test("Episode export carries a snake_case name and chapter count")
    func episodeExported() {
        let event = AnalyticsEvent.episodeExported(chapterCount: 12, hasArtwork: true)
        #expect(event.name == "episode_exported")
        #expect(event.properties["chapter_count"] as? Int == 12)
        #expect(event.properties["has_artwork"] as? Bool == true)
        #expect(event.personProperties == nil)
    }

    @Test("All three transcript events flag the user as a subtitles user")
    func transcriptEventsSetPersonFlag() {
        let events = [
            AnalyticsEvent.transcriptGenerated(segmentCount: 400, duration: 3600),
            AnalyticsEvent.transcriptImported(source: .drop, format: "srt"),
            AnalyticsEvent.transcriptExported(format: "vtt")
        ]

        for event in events {
            #expect(event.personProperties?["used_subtitles"] as? Bool == true)
            #expect(event.personPropertiesSetOnce?["first_subtitle_at"] != nil)
        }
    }

    @Test("Transcript import records where the file came from")
    func transcriptImportSource() {
        let event = AnalyticsEvent.transcriptImported(source: .cli, format: "vtt")
        #expect(event.name == "transcript_imported")
        #expect(event.properties["source"] as? String == "cli")
        #expect(event.properties["format"] as? String == "vtt")
    }

    @Test("Transcript generation buckets duration instead of sending it raw")
    func transcriptGeneratedBucketsDuration() {
        let event = AnalyticsEvent.transcriptGenerated(segmentCount: 400, duration: 2700)
        #expect(event.properties["segment_count"] as? Int == 400)
        #expect(event.properties["duration_bucket"] as? String == "30_60m")
        #expect(event.properties["duration"] == nil)
    }

    @Test("Duration buckets map at their boundaries")
    func durationBuckets() {
        #expect(AnalyticsDurationBucket.bucket(for: 60) == "under_15m")
        #expect(AnalyticsDurationBucket.bucket(for: 15 * 60) == "15_30m")
        #expect(AnalyticsDurationBucket.bucket(for: 30 * 60) == "30_60m")
        #expect(AnalyticsDurationBucket.bucket(for: 60 * 60) == "60_120m")
        #expect(AnalyticsDurationBucket.bucket(for: 120 * 60) == "over_120m")
    }

    @Test("Non-subtitle events set no person properties")
    func nonSubtitleEventsHaveNoPersonProperties() {
        let events = [
            AnalyticsEvent.appLaunched,
            AnalyticsEvent.videoExported(resolution: "hd1080", contentMode: "chapters"),
            AnalyticsEvent.clipExported(segmentCount: 3),
            AnalyticsEvent.magicChaptersGenerated(chapterCount: 8),
            AnalyticsEvent.showAdded(source: "apple"),
            AnalyticsEvent.purchaseCompleted(productID: "fullunlock")
        ]

        for event in events {
            #expect(event.personProperties == nil)
            #expect(event.personPropertiesSetOnce == nil)
        }
    }

    @Test("Every event name is snake_case")
    func namesAreSnakeCase() {
        let names = [
            AnalyticsEvent.appLaunched.name,
            AnalyticsEvent.episodeExported(chapterCount: 0, hasArtwork: false).name,
            AnalyticsEvent.videoExported(resolution: "hd1080", contentMode: "chapters").name,
            AnalyticsEvent.clipExported(segmentCount: 1).name,
            AnalyticsEvent.transcriptGenerated(segmentCount: 1, duration: 1).name,
            AnalyticsEvent.transcriptImported(source: .toolbar, format: "srt").name,
            AnalyticsEvent.transcriptExported(format: "srt").name,
            AnalyticsEvent.magicChaptersGenerated(chapterCount: 1).name,
            AnalyticsEvent.showAdded(source: "rss").name,
            AnalyticsEvent.purchaseCompleted(productID: "fullunlock").name
        ]

        for name in names {
            #expect(name == name.lowercased())
            #expect(!name.contains(" "))
            #expect(!name.contains("-"))
        }
    }

    @Test("The sink receives what the facade captures")
    func spySinkRecordsEvents() {
        let spy = SpyAnalyticsSink()
        spy.capture(.appLaunched)
        spy.capture(.episodeExported(chapterCount: 3, hasArtwork: false))
        #expect(spy.captured.map(\.name) == ["app_launched", "episode_exported"])
    }
}

/// Records events instead of shipping them.
final class SpyAnalyticsSink: AnalyticsSink, @unchecked Sendable {
    private(set) var captured: [AnalyticsEvent] = []
    func capture(_ event: AnalyticsEvent) { captured.append(event) }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/AnalyticsTests 2>&1 | grep -E "error:|TEST"`
Expected: compile failure, "cannot find 'AnalyticsEvent' in scope"

- [ ] **Step 3: Write the event model**

Create `ChapterPod/Services/Analytics.swift` with the event value type, the
import-source enum, the duration bucketer, and the sink protocol. Do not add
the PostHog import yet, that is Task 2.

```swift
//
//  Analytics.swift
//  ChapterPod
//

import Foundation

/// Where a subtitle file entered the app.
enum TranscriptImportSource: String {
    case drop      // the SRT drop chip
    case toolbar   // the toolbar file importer
    case cli       // a chapterize CLI inbox drop
}

/// Buckets a duration so we never send a raw episode length.
enum AnalyticsDurationBucket {
    static func bucket(for duration: TimeInterval) -> String {
        switch duration {
        case ..<(15 * 60): return "under_15m"
        case ..<(30 * 60): return "15_30m"
        case ..<(60 * 60): return "30_60m"
        case ..<(120 * 60): return "60_120m"
        default: return "over_120m"
        }
    }
}

/// A single analytics event. Deliberately holds no PostHog types so event
/// naming and properties can be tested without the SDK or a network.
struct AnalyticsEvent {
    let name: String
    let properties: [String: Any]
    /// Applied to the person record via `$set`.
    let personProperties: [String: Any]?
    /// Applied via `$set_once`, so the first value wins.
    let personPropertiesSetOnce: [String: Any]?

    init(
        name: String,
        properties: [String: Any] = [:],
        personProperties: [String: Any]? = nil,
        personPropertiesSetOnce: [String: Any]? = nil
    ) {
        self.name = name
        self.properties = properties
        self.personProperties = personProperties
        self.personPropertiesSetOnce = personPropertiesSetOnce
    }
}

extension AnalyticsEvent {

    static let appLaunched = AnalyticsEvent(name: "app_launched")

    static func episodeExported(chapterCount: Int, hasArtwork: Bool) -> AnalyticsEvent {
        AnalyticsEvent(
            name: "episode_exported",
            properties: ["chapter_count": chapterCount, "has_artwork": hasArtwork]
        )
    }

    static func videoExported(resolution: String, contentMode: String) -> AnalyticsEvent {
        AnalyticsEvent(
            name: "video_exported",
            properties: ["resolution": resolution, "content_mode": contentMode]
        )
    }

    static func clipExported(segmentCount: Int) -> AnalyticsEvent {
        AnalyticsEvent(name: "clip_exported", properties: ["segment_count": segmentCount])
    }

    static func transcriptGenerated(segmentCount: Int, duration: TimeInterval) -> AnalyticsEvent {
        subtitleEvent(
            name: "transcript_generated",
            properties: [
                "segment_count": segmentCount,
                "duration_bucket": AnalyticsDurationBucket.bucket(for: duration)
            ]
        )
    }

    static func transcriptImported(source: TranscriptImportSource, format: String) -> AnalyticsEvent {
        subtitleEvent(
            name: "transcript_imported",
            properties: ["source": source.rawValue, "format": format]
        )
    }

    static func transcriptExported(format: String) -> AnalyticsEvent {
        subtitleEvent(name: "transcript_exported", properties: ["format": format])
    }

    static func magicChaptersGenerated(chapterCount: Int) -> AnalyticsEvent {
        AnalyticsEvent(name: "magic_chapters_generated", properties: ["chapter_count": chapterCount])
    }

    static func showAdded(source: String) -> AnalyticsEvent {
        AnalyticsEvent(name: "show_added", properties: ["source": source])
    }

    static func purchaseCompleted(productID: String) -> AnalyticsEvent {
        AnalyticsEvent(name: "purchase_completed", properties: ["product_id": productID])
    }

    /// Every way a transcript touches the app marks the person as a subtitles
    /// user, so adoption is one person property rather than a union of events.
    private static func subtitleEvent(name: String, properties: [String: Any]) -> AnalyticsEvent {
        AnalyticsEvent(
            name: name,
            properties: properties,
            personProperties: ["used_subtitles": true],
            personPropertiesSetOnce: ["first_subtitle_at": ISO8601DateFormatter().string(from: Date())]
        )
    }
}

/// Delivers events. Production ships them to PostHog; tests record them.
protocol AnalyticsSink {
    func capture(_ event: AnalyticsEvent)
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/AnalyticsTests 2>&1 | grep -E "error:|TEST"`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Services/Analytics.swift ChapterPodTests/AnalyticsTests.swift
git commit -m "Add analytics event model and sink protocol"
```

---

### Task 2: PostHog sink, facade, and app configuration

**Files:**
- Modify: `ChapterPod/Services/Analytics.swift` (append the sink and facade)
- Modify: `ChapterPod/ChapterPodApp.swift:24-33`
- Delete: `ChapterPod/Services/AnalyticsService.swift`

**Interfaces:**
- Consumes: `AnalyticsEvent`, `AnalyticsSink` from Task 1.
- Produces: `enum Analytics { static func configure(); static func capture(_ event: AnalyticsEvent); static func setEnabled(_ enabled: Bool) }` and `let analyticsEnabledKey = "analyticsEnabled"`.

Note: the test target does not link PostHog, so `PostHogSink` must be the only
type touching the SDK and nothing in `AnalyticsEvent` may reference it.

- [ ] **Step 1: Append the PostHog sink and facade to `Analytics.swift`**

```swift
import PostHog
#if os(iOS)
import UIKit
#endif

/// UserDefaults key backing the Settings opt-out toggle.
let analyticsEnabledKey = "analyticsEnabled"

/// Ships events to PostHog.
struct PostHogSink: AnalyticsSink {
    func capture(_ event: AnalyticsEvent) {
        PostHogSDK.shared.capture(
            event.name,
            properties: event.properties,
            userProperties: event.personProperties,
            userPropertiesSetOnce: event.personPropertiesSetOnce
        )
    }
}

/// The app-facing analytics API. Fire and forget: never throws, never blocks.
enum Analytics {
    private static let projectToken = "<POSTHOG_PROJECT_TOKEN>"
    private static let host = "https://us.i.posthog.com"

    private static var sink: AnalyticsSink?

    /// Starts PostHog. Screenshot runs send nothing at all.
    static func configure(sink: AnalyticsSink? = nil) {
        guard !ScreenshotDemo.isActive else { return }

        if let sink {
            Self.sink = sink
            return
        }

        let config = PostHogConfig(apiKey: projectToken, host: host)
        // Person properties are dropped for anonymous users unless profiles are
        // always processed, and every user here is anonymous.
        config.personProfiles = .always
        // PostHog's own "Application Opened" fires on every didBecomeActive,
        // which counts app switches. `app_launched` is the honest count.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        // Session replay is iOS-only in the SDK and defaults to off. We leave it
        // off: recording a window full of unreleased audio is a privacy risk.
        config.optOut = !UserDefaults.standard.bool(forKey: analyticsEnabledKey)

        PostHogSDK.shared.setup(config)
        PostHogSDK.shared.register(superProperties)
        Self.sink = PostHogSink()
    }

    static func capture(_ event: AnalyticsEvent) {
        sink?.capture(event)
    }

    /// Backs the Settings toggle.
    static func setEnabled(_ enabled: Bool) {
        guard sink != nil else { return }
        if enabled {
            PostHogSDK.shared.optIn()
        } else {
            PostHogSDK.shared.optOut()
        }
    }

    /// Attached to every event.
    private static var superProperties: [String: Any] {
        [
            "platform": platform,
            "app_version": appVersion,
            "os_version": osVersion,
            "build_type": buildType
        ]
    }

    private static var platform: String {
        #if os(macOS)
        return "macos"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "ipados" : "ios"
        #endif
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    private static var osVersion: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        return "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #else
        return "iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #endif
    }

    private static var buildType: String {
        #if DEBUG
        return "debug"
        #else
        return "release"
        #endif
    }
}
```

- [ ] **Step 2: Register the opt-in default and configure at launch**

In `ChapterPod/ChapterPodApp.swift`, replace the `AnalyticsService.logAction(.appLaunched)` line in `init()`:

```swift
    init() {
        if ScreenshotDemo.isActive {
            Tips.hideAllTipsForTesting()
        } else {
            try? Tips.configure([
                .displayFrequency(.immediate)
            ])
            UserDefaults.standard.register(defaults: [analyticsEnabledKey: true])
            Analytics.configure()
            Analytics.capture(.appLaunched)
        }
    }
```

- [ ] **Step 3: Delete the old service**

```bash
git rm ChapterPod/Services/AnalyticsService.swift
```

The build will now fail at the seven remaining call sites. Task 3 fixes them.

- [ ] **Step 4: Verify only the expected call sites are broken**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | grep -E "error:" | sort -u`
Expected: "cannot find 'AnalyticsService' in scope" in `DocumentState.swift` (3), `SRTDownloadButton.swift`, `EpisodeEditorView.swift`, `AddShowSheet.swift`, `PurchaseManager.swift`. No other errors.

- [ ] **Step 5: Do not commit yet**

The tree does not build until Task 3. Commit both together.

---

### Task 3: Port every call site

**Files:**
- Modify: `ChapterPod/DocumentState.swift:543` (`importSRTFile`), `:607`, `:663`, `:748`, `:806`
- Modify: `ChapterPod/AppState.swift:559`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift:349`, `:479`, `:489`
- Modify: `ChapterPod/Views/SRTDownloadButton.swift:97`
- Modify: `ChapterPod/Views/Dashboard/AddShowSheet.swift:159`
- Modify: `ChapterPod/Services/PurchaseManager.swift:100`
- Modify: `ChapterPod/Services/InboxService.swift:184`

**Interfaces:**
- Consumes: `Analytics.capture(_:)`, all `AnalyticsEvent` factories, `TranscriptImportSource`.
- Produces: `DocumentState.importSRTFile(from url: URL, source: TranscriptImportSource)` and the matching `AppState.importSRTFile(from url: URL, source: TranscriptImportSource)`. Both parameters are required, so every caller states where the file came from.

- [ ] **Step 1: Thread an import source through `importSRTFile`**

In `DocumentState.swift`, change the signature and capture on success. The
format comes from the file extension, not the filename, so no PII is sent.

```swift
    func importSRTFile(from url: URL, source: TranscriptImportSource) {
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer {
            if accessGranted {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let subtitles = try [Subtitle].fromSRTString(content)

            transcriptionTask?.cancel()
            transcriptionTask = nil

            generatedSubtitles = subtitles
            transcriptionState = .completed
            transcriptionProgress = 1.0
            saveSubtitles()
            Analytics.capture(.transcriptImported(
                source: source,
                format: url.pathExtension.lowercased() == "vtt" ? "vtt" : "srt"
            ))
        } catch {
            errorMessage = "Failed to import SRT: \(error.localizedDescription)"
        }
    }
```

In `AppState.swift:559`, forward it:

```swift
    func importSRTFile(from url: URL, source: TranscriptImportSource) {
        selectedDocument?.importSRTFile(from: url, source: source)
    }
```

Update the three callers:
- `EpisodeEditorView.swift:349` (drop chip): `appState.importSRTFile(from: url, source: .drop)`
- `EpisodeEditorView.swift:489` (file importer): `appState.importSRTFile(from: url, source: .toolbar)`
- `InboxService.swift:184`: `doc.importSRTFile(from: subtitleURL, source: .cli)`

- [ ] **Step 2: Port the remaining six call sites**

`DocumentState.swift:607` (video export success), replacing `AnalyticsService.logAction(.exportedVideo)`:

```swift
                Analytics.capture(.videoExported(
                    resolution: config.resolution.rawValue,
                    contentMode: config.contentMode.rawValue
                ))
```

`DocumentState.swift:663` (clip export success), replacing `AnalyticsService.logAction(.exportedClip)`:

```swift
                Analytics.capture(.clipExported(segmentCount: subtitles.count))
```

`DocumentState.swift:748` (background transcription success), immediately after `saveSubtitles()`:

```swift
            Analytics.capture(.transcriptGenerated(
                segmentCount: result.count,
                duration: episode?.duration ?? 0
            ))
```

`DocumentState.swift:806` (magic chapters), replacing `AnalyticsService.logAction(.magicChaptersGenerated)`:

```swift
            Analytics.capture(.magicChaptersGenerated(chapterCount: chapters.count))
```

`SRTDownloadButton.swift:97`, replacing `AnalyticsService.logAction(.exportedTranscript)`:

`SRTDocument.ExportFormat` is a plain enum with no raw value, so use its
`fileExtension` property, which is exactly `"srt"` or `"vtt"`:

```swift
                Analytics.capture(.transcriptExported(format: selectedExportFormat.fileExtension))
```

`EpisodeEditorView.swift:479`, replacing `AnalyticsService.logAction(.exportedEpisode)`:

```swift
            Analytics.capture(.episodeExported(
                chapterCount: appState.currentEpisode?.chapters.count ?? 0,
                hasArtwork: appState.currentEpisode?.artwork != nil
            ))
```

`AddShowSheet.swift:159`, replacing `AnalyticsService.logAction(.addShow)`. A
show added by RSS stores `"rss:<url>"` in `podcastId`:

```swift
        Analytics.capture(.showAdded(
            source: show.podcastId?.hasPrefix("rss:") == true ? "rss" : "apple"
        ))
```

`PurchaseManager.swift:100`, replacing the `AnalyticsService.logAction(.purchaseCompleted, metadata:)` call. The price is dropped: it is a constant, not a measurement.

```swift
                Analytics.capture(.purchaseCompleted(productID: product.id))
```

- [ ] **Step 3: Verify no references to the old service remain**

Run: `grep -rn "AnalyticsService" --include="*.swift" .`
Expected: no output.

- [ ] **Step 4: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | grep -E "error:|BUILD"`
Expected: `** BUILD SUCCEEDED **`

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build 2>&1 | grep -E "error:|BUILD"`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "Replace Vercel analytics with PostHog"
```

---

### Task 4: Settings opt-out toggle

**Files:**
- Modify: `ChapterPod/Views/SettingsView.swift` (add to the About section, after the version row)

**Interfaces:**
- Consumes: `Analytics.setEnabled(_:)`, `analyticsEnabledKey` from Task 2.
- Produces: nothing.

- [ ] **Step 1: Add the stored property**

Alongside the other `@AppStorage` declarations near `SettingsView.swift:15`:

```swift
    @AppStorage("analyticsEnabled") private var analyticsEnabled = true
```

- [ ] **Step 2: Add the row to the About section**

Inside `SettingsSection(header: "About")`, after the existing version
`SettingsRow`. Note the copy has no em dashes:

```swift
                        SettingsRow(
                            icon: "chart.bar.fill",
                            iconColor: .blue,
                            title: "Share anonymous usage data",
                            subtitle: "Helps me see which features get used. No personal data or file names are ever sent."
                        ) {
                            Toggle("", isOn: $analyticsEnabled)
                                .labelsHidden()
                                .onChange(of: analyticsEnabled) { _, newValue in
                                    Analytics.setEnabled(newValue)
                                }
                        }
```

- [ ] **Step 3: Build both platforms**

Run the two `xcodebuild` commands from the Global Constraints.
Expected: `** BUILD SUCCEEDED **` for each.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/SettingsView.swift
git commit -m "Add analytics opt-out toggle to Settings"
```

---

### Task 5: Documentation

**Files:**
- Modify: `CLAUDE.md` (the Analytics bullet under "Features and Key Services")

**Interfaces:**
- Consumes: nothing. Produces: nothing.

- [ ] **Step 1: Rewrite the Analytics section**

Replace the existing bullet:

```markdown
### Analytics - `Analytics`, `AnalyticsEvent`
- PostHog (`posthog-ios`, project 523730). `AnalyticsEvent` is a PostHog-free
  value type (name, properties, person properties) built by static factories;
  `AnalyticsSink` splits construction from delivery so tests use a spy.
  `Analytics.configure()` runs at launch with `personProfiles = .always`
  (required for person properties on anonymous users), lifecycle/screen-view
  autocapture and session replay off. Super properties: platform, app_version,
  os_version, build_type.
- Events: `app_launched`, `episode_exported`, `video_exported`, `clip_exported`,
  `transcript_generated`, `transcript_imported`, `transcript_exported`,
  `magic_chapters_generated`, `show_added`, `purchase_completed`. The three
  transcript events set the `used_subtitles` person property, so subtitle
  adoption is a single insight and any chart can be broken down by it.
- No PII: counts, enums, and duration buckets only. Opt-out toggle in Settings
  (`analyticsEnabled`, default on). Nothing is sent in ScreenshotDemo mode.
```

- [ ] **Step 2: Run the full test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' 2>&1 | grep -E "error:|failed|TEST"`
Expected: `** TEST SUCCEEDED **`

- [ ] **Step 3: Commit**

```bash
git add CLAUDE.md
git commit -m "Document PostHog analytics"
```

---

## Manual Verification

After the plan is complete, run a debug build and confirm in PostHog project
523730:

1. `app_launched` arrives with `build_type = debug` and the right `platform`.
2. Importing an SRT via the drop chip sends `transcript_imported` with
   `source = drop`, and the person record gains `used_subtitles = true`.
3. Turning the Settings toggle off stops further events.
