# Shows and Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Feed-backed Shows (added via Apple Podcasts or RSS URL) replace Show Profiles, with an associate-with-show step on import and a Dashboard mode for viewing show info alongside the default Studio (editor) mode.

**Architecture:** Port `iTunesAPIService`/`RSSService`/`RSSFeedParser` and the episode merge logic from `/Users/matt/Apps/Podcast Dashboard/Podcast Dashboard/` (converted from SwiftData to Codable value types), store Shows as JSON via a new `ShowStore` observable owned by `AppState`, and add an `AppMode` switch in `ContentView` between the existing Studio split view and a new Dashboard split view.

**Tech Stack:** SwiftUI (iOS 26 / macOS 26), Foundation URLSession/XMLParser, JSON persistence in Application Support, swift-testing for unit tests.

## Global Constraints

- **No em dashes in any user-facing text** (UI copy, alerts, labels). Rephrase instead.
- Default actor isolation is MainActor (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`). Network/parse types ported as `actor` / `nonisolated` keep those annotations; any CPU-heavy async helper needs `nonisolated` + `@concurrent`.
- Persistence is JSON files (no SwiftData). Shows live at `Application Support/ChapterPod/Shows/shows.json`.
- Studio is the default mode (`@AppStorage("appMode")`, default `.studio`).
- Show matching is first-match-wins, case-insensitive substring of the filename, in sidebar (sortOrder) order.
- `xcodebuild test` is broken in this repo (stale TEST_HOST). Verification is compile-only: build the test target sources via the app build, and the user runs tests in Xcode. Build commands:
  - macOS: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
  - iOS: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build`
- The Xcode project uses filesystem-synchronized groups: files added/removed on disk are picked up automatically, no pbxproj edits.
- Source project for ports: `/Users/matt/Apps/Podcast Dashboard/Podcast Dashboard/` (referred to below as `PD/`).

---

### Task 1: Show model, FeedEpisode, ShowStore with migration and matching

**Files:**
- Create: `ChapterPod/Models/Show.swift`
- Create: `ChapterPod/Services/ShowStore.swift`
- Test: `ChapterPodTests/ShowStoreTests.swift`

**Interfaces:**
- Produces: `struct Show: Codable, Identifiable, Equatable` and `struct FeedEpisode: Codable, Identifiable, Equatable` (fields per spec); `@MainActor final class ShowStore: ObservableObject` with `@Published private(set) var shows: [Show]`, `init(directory: URL? = nil, legacyProfilesURL: URL? = nil)` (injectable for tests, defaults to Application Support paths), `func add(_ show: Show)`, `func update(_ show: Show)`, `func delete(_ show: Show)`, `func move(fromOffsets: IndexSet, toOffset: Int)`, `func matchShow(forFilename: String) -> Show?`, `func show(id: UUID) -> Show?`.

- [ ] **Step 1: Write `Show.swift`**

```swift
import Foundation

/// A podcast the user works on. Replaces the old ShowProfile: keeps the
/// filename match pattern for import auto-association, and adds feed-backed
/// metadata and a cached episode list for the Dashboard.
struct Show: Codable, Identifiable, Equatable {
    var id = UUID()
    /// iTunes collection ID, "rss:<feedURL>" for RSS-added shows, nil for
    /// migrated or manually created shows with no feed.
    var podcastId: String? = nil
    var title: String
    var artistName: String = ""
    var feedURL: String? = nil
    var artworkURL: String? = nil
    /// Downloaded artwork, resized to max 1400x1400 JPEG. Used when
    /// associating imports and as the offline artwork source.
    var artworkData: Data? = nil
    var showDescription: String? = nil
    var genre: String? = nil
    var applePodcastsURL: String? = nil
    var spotifyURL: String? = nil
    var youtubeChannelURL: String? = nil
    var castroURL: String? = nil
    /// Case-insensitive substring matched against imported filenames.
    var matchPattern: String = ""
    var dateAdded = Date()
    var lastRefreshed: Date?
    var sortOrder: Int = 0
    var unseenEpisodeCount: Int = 0
    var episodes: [FeedEpisode] = []

    var hasFeed: Bool { podcastId != nil }
    var isRSSOnly: Bool { podcastId?.hasPrefix("rss:") ?? false }
    /// Numeric iTunes ID for Overcast/Pocket Casts deep links.
    var itunesID: String? {
        guard let podcastId, !podcastId.hasPrefix("rss:") else { return nil }
        return podcastId
    }
    var sortedEpisodes: [FeedEpisode] {
        episodes.sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
    }
    var latestEpisode: FeedEpisode? { sortedEpisodes.first }
}

/// One episode from the show's public feed (iTunes lookup + RSS, merged).
struct FeedEpisode: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Stable feed identity for non-destructive refresh.
    var guid: String?
    /// iTunes track ID; 0 for RSS-only episodes Apple hasn't indexed.
    var trackId: Int = 0
    var title: String
    var episodeDescription: String?
    var releaseDate: Date?
    var durationMillis: Int?
    var artworkURL: String?
}
```

- [ ] **Step 2: Write `ShowStore.swift`**

```swift
import Foundation

/// Owns the user's shows: JSON persistence, one-time migration from the old
/// ShowProfiles file, ordering, and filename matching for imports.
@MainActor
final class ShowStore: ObservableObject {
    @Published private(set) var shows: [Show] = []

    private let showsURL: URL
    private let legacyProfilesURL: URL

    init(directory: URL? = nil, legacyProfilesURL: URL? = nil) {
        let fm = FileManager.default
        let dir = directory ?? {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ChapterPod").appendingPathComponent("Shows")
        }()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.showsURL = dir.appendingPathComponent("shows.json")
        self.legacyProfilesURL = legacyProfilesURL ?? {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ShowProfiles").appendingPathComponent("profiles.json")
        }()
        load()
    }

    // MARK: - Persistence

    private func load() {
        let fm = FileManager.default
        if fm.fileExists(atPath: showsURL.path) {
            do {
                let data = try Data(contentsOf: showsURL)
                shows = try JSONDecoder().decode([Show].self, from: data).sorted { $0.sortOrder < $1.sortOrder }
            } catch {
                print("⚠️ [ShowStore] Failed to load shows: \(error)")
            }
            return
        }
        migrateLegacyProfilesIfPresent()
    }

    /// Old profiles become feed-less shows. The legacy file is left in place;
    /// it is simply never read again once shows.json exists.
    private func migrateLegacyProfilesIfPresent() {
        guard FileManager.default.fileExists(atPath: legacyProfilesURL.path) else { return }
        do {
            let data = try Data(contentsOf: legacyProfilesURL)
            let profiles = try JSONDecoder().decode([ShowProfile].self, from: data)
                .sorted { $0.createdAt < $1.createdAt }
            shows = profiles.enumerated().map { index, profile in
                var show = Show(title: profile.name)
                show.matchPattern = profile.matchPattern
                show.artworkData = profile.artwork
                show.dateAdded = profile.createdAt
                show.sortOrder = index
                return show
            }
            save()
            print("📝 [ShowStore] Migrated \(shows.count) show profiles to shows")
        } catch {
            print("⚠️ [ShowStore] Profile migration failed: \(error)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(shows)
            try data.write(to: showsURL)
        } catch {
            print("⚠️ [ShowStore] Failed to save shows: \(error)")
        }
    }

    // MARK: - CRUD

    func add(_ show: Show) {
        var new = show
        new.sortOrder = (shows.map(\.sortOrder).max() ?? -1) + 1
        shows.append(new)
        save()
    }

    func update(_ show: Show) {
        guard let index = shows.firstIndex(where: { $0.id == show.id }) else { return }
        shows[index] = show
        save()
    }

    func delete(_ show: Show) {
        shows.removeAll { $0.id == show.id }
        normalizeSortOrder()
        save()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        shows.move(fromOffsets: fromOffsets, toOffset: toOffset)
        normalizeSortOrder()
        save()
    }

    private func normalizeSortOrder() {
        for (index, _) in shows.enumerated() where shows[index].sortOrder != index {
            shows[index].sortOrder = index
        }
    }

    // MARK: - Lookup

    func show(id: UUID) -> Show? {
        shows.first { $0.id == id }
    }

    /// First show (in sidebar order) whose matchPattern is a case-insensitive
    /// substring of the filename. Same semantics as the old profile matching.
    func matchShow(forFilename filename: String) -> Show? {
        let lowercased = filename.lowercased()
        return shows.first { show in
            !show.matchPattern.isEmpty && lowercased.contains(show.matchPattern.lowercased())
        }
    }
}
```

- [ ] **Step 3: Write `ShowStoreTests.swift`** (temp-directory store; migration fixture written as legacy JSON)

```swift
import Testing
import Foundation
@testable import ChapterPod

@MainActor
struct ShowStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShowStoreTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func migratesLegacyProfiles() throws {
        let dir = makeTempDir()
        let legacyURL = dir.appendingPathComponent("profiles.json")
        let profiles = [
            ShowProfile(name: "A Show", matchPattern: "ashow", artwork: nil),
            ShowProfile(name: "B Show", matchPattern: "bshow", artwork: Data([1, 2, 3]))
        ]
        try JSONEncoder().encode(profiles).write(to: legacyURL)

        let store = ShowStore(directory: dir, legacyProfilesURL: legacyURL)
        #expect(store.shows.count == 2)
        #expect(store.shows[0].title == "A Show")
        #expect(store.shows[0].podcastId == nil)
        #expect(store.shows[1].artworkData == Data([1, 2, 3]))

        // Migration persisted: a second store reads shows.json, not the legacy file.
        let store2 = ShowStore(directory: dir, legacyProfilesURL: legacyURL)
        #expect(store2.shows.count == 2)
    }

    @Test func matchesFirstShowInOrder() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        var a = Show(title: "First"); a.matchPattern = "pod"
        var b = Show(title: "Second"); b.matchPattern = "podcast"
        store.add(a)
        store.add(b)
        #expect(store.matchShow(forFilename: "MyPodcast-42.mp3")?.title == "First")
        #expect(store.matchShow(forFilename: "unrelated.mp3") == nil)
    }

    @Test func emptyPatternNeverMatches() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "No Pattern"))
        #expect(store.matchShow(forFilename: "anything.mp3") == nil)
    }

    @Test func reorderPersists() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "One"))
        store.add(Show(title: "Two"))
        store.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.shows.map(\.title) == ["Two", "One"])

        let store2 = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        #expect(store2.shows.map(\.title) == ["Two", "One"])
    }
}
```

- [ ] **Step 4: Build macOS** - expect BUILD SUCCEEDED
- [ ] **Step 5: Commit** (`feat: add Show model and ShowStore with profile migration`)

---

### Task 2: Feed services port (iTunes lookup, RSS fetch/parse)

**Files:**
- Create: `ChapterPod/Services/PodcastFeedServices.swift` (port of `PD/Services/iTunesAPIService.swift`, all three types in one file as in the source)
- Test: `ChapterPodTests/PodcastFeedServicesTests.swift`

**Interfaces:**
- Produces: `actor iTunesAPIService` (`static let shared`, `func extractPodcastId(from: String) throws -> String`, `func fetchPodcastById(_:limit:) async throws -> (podcast: PodcastData, episodes: [EpisodeData])`, `func fetchPodcast(from:limit:)`); `struct PodcastData`; `struct EpisodeData`; `nonisolated class RSSFeedParser` with `struct RSSEpisode`, `struct Channel`, `func parse(data:) -> [RSSEpisode]`, `var channel: Channel`; `actor RSSService` (`static let shared`, `fetchRSSEpisodes(feedURL:)`, `fetchFeed(feedURL:) -> (channel:episodes:)`).

- [ ] **Step 1: Copy `PD/Services/iTunesAPIService.swift` into `ChapterPod/Services/PodcastFeedServices.swift`** with these changes only:
  - Header comment updated to ChapterPod.
  - Logger subsystem fallback string `"ChapterPod"`.
  - Remove the verbose `logger.info("Response body: ...")` line in `performRequest` (feed bodies are large).
  - No other changes; the file has no SwiftData dependencies.
- [ ] **Step 2: Write `PodcastFeedServicesTests.swift`** covering `extractPodcastId` (full URL `https://podcasts.apple.com/us/podcast/the-talk-show/id528458508` → `"528458508"`, `id=123456789` query form, bare 9+ digit ID passthrough, garbage throws) and `RSSFeedParser` with an inline fixture XML string containing channel title/author/`itunes:image` + two `<item>`s (one with CDATA description, `itunes:duration` `1:02:03`, guid, enclosure). Assert channel metadata, episode count, titles, guid, enclosure URL, duration string.
- [ ] **Step 3: Build macOS** - expect BUILD SUCCEEDED
- [ ] **Step 4: Commit** (`feat: port iTunes and RSS feed services from Podcast Dashboard`)

---

### Task 3: FeedSyncService (merge + upsert on value types)

**Files:**
- Create: `ChapterPod/Services/FeedSyncService.swift` (port of `PD/Services/EpisodeSyncService.swift`, SwiftData removed)
- Test: `ChapterPodTests/FeedSyncServiceTests.swift`

**Interfaces:**
- Consumes: `EpisodeData`, `RSSFeedParser.RSSEpisode` (Task 2), `FeedEpisode` (Task 1).
- Produces: `enum FeedSyncService` with:
  - `nonisolated static func merge(itunes: [EpisodeData], rss: [RSSFeedParser.RSSEpisode], fallbackArtworkURL: String?) -> [MergedEpisode]` (port verbatim, including `parseRSSDate`, `parseRSSDuration`, `normalizedTitle`, `nonEmpty` helper)
  - `struct FeedUpsertResult { var episodes: [FeedEpisode]; var insertedCount: Int }`
  - `nonisolated static func upsert(existing: [FeedEpisode], merged: [MergedEpisode], fullSuccess: Bool) -> FeedUpsertResult` - replaces the SwiftData plan/apply pair: match by guid → non-zero trackId → normalized title (each existing episode matches at most once, preserving its `id`); update matched in place (backfill trackId/guid, prefer merged description/date/duration/artwork when non-nil, RSS description wins over iTunes description for `episodeDescription`); append unmatched merged rows as new `FeedEpisode`s; drop existing episodes absent from merged only when `fullSuccess` is true.
- Note: `MergedEpisode` keeps separate `episodeDescription`/`rssDescription` during merge; `upsert` collapses them into `FeedEpisode.episodeDescription` preferring the RSS one. `MergedEpisode.duration` (millis) maps to `FeedEpisode.durationMillis`.

- [ ] **Step 1: Write failing tests** in `FeedSyncServiceTests.swift`:
  - merge enriches iTunes row with RSS guid/description on title match
  - merge appends RSS-only episodes with trackId 0 and fallback artwork
  - `parseRSSDuration("1:02:03")` → 3_723_000; `"45:00"` → 2_700_000; `"90"` → 90_000
  - upsert preserves existing `FeedEpisode.id` on guid match and updates title
  - upsert counts inserts, keeps unmatched existing episodes when `fullSuccess: false`, drops them when `true`
  - upsert never clobbers a non-zero trackId with 0
- [ ] **Step 2: Implement `FeedSyncService.swift`** (merge section ported verbatim from source; upsert rewritten for value types per the interface above)
- [ ] **Step 3: Build macOS** - expect BUILD SUCCEEDED
- [ ] **Step 4: Commit** (`feat: add FeedSyncService for merging feed episode data`)

---

### Task 4: ShowRefreshService and artwork download

**Files:**
- Create: `ChapterPod/Services/ShowRefreshService.swift`

**Interfaces:**
- Consumes: Task 1-3 types.
- Produces:
  - `struct ShowRefreshOutcome { var show: Show; var insertedCount: Int; var feedUnreachable: Bool; var fatalError: String? }`
  - `@MainActor enum ShowRefreshService` with `static func refresh(_ show: Show) async -> ShowRefreshOutcome` - Apple-added shows: iTunes lookup (fatalError on failure) + RSS (degrades with `feedUnreachable`); RSS-only shows: feed fetch only; feed-less shows: returns the show unchanged. Updates metadata fields, runs `FeedSyncService.merge` + `upsert` (fullSuccess = RSS succeeded for Apple shows, true for RSS-only), sets `lastRefreshed`, and downloads artwork when `artworkURL` changed or `artworkData == nil`.
  - `static func downloadArtwork(from urlString: String) async -> Data?` - URLSession fetch + resize to max 1400x1400 JPEG via ImageIO (`CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceThumbnailMaxPixelSize: 1400`, encode with `CGImageDestinationCreateWithData` as JPEG quality 0.85). Runs off-main (`nonisolated` + `@concurrent`).
- Mirrors `PD/Services/PodcastRefreshService.swift` logic with SwiftData `apply` replaced by the value-type upsert.

- [ ] **Step 1: Implement `ShowRefreshService.swift`** per the interface (port control flow from `PD/Services/PodcastRefreshService.swift`; only metadata fields present on `Show` are updated: title, artistName, feedURL, artworkURL, showDescription, genre, applePodcastsURL)
- [ ] **Step 2: Build macOS** - expect BUILD SUCCEEDED
- [ ] **Step 3: Commit** (`feat: add ShowRefreshService with artwork download`)

---

### Task 5: AppState/DocumentState integration (association plumbing)

**Files:**
- Modify: `ChapterPod/AppState.swift` (replace showProfiles block, `addDocument(from:)`, add pending association)
- Modify: `ChapterPod/DocumentState.swift` (add `showID`, persist in `SessionData`)
- Modify: `ChapterPod/Views/EpisodeHeaderView.swift` (save-profile action → save-as-show)
- Modify: `ChapterPod/Services/InboxService.swift` (pass `allowAssociationPrompt: false`)

**Interfaces:**
- Produces on `AppState`:
  - `let showStore = ShowStore()` (replaces `showProfiles` + `showProfileService`)
  - `@Published var pendingAssociationDocumentID: UUID?`
  - `func addDocument(from url: URL, show: Show? = nil, allowAssociationPrompt: Bool = true) async -> DocumentState` - explicit `show` skips matching and prompt; otherwise filename match applies silently; no match + shows exist + prompt allowed + episode loaded → sets `pendingAssociationDocumentID`
  - `func associate(documentID: UUID, with show: Show)` - sets the document's `showID`, `episode.showName = show.title`, artwork from `show.artworkData` if episode artwork is nil, saves session, clears pending
  - `func saveAsShow(name: String, artwork: Data?, matchPattern: String)` - creates a feed-less Show (replaces `saveShowProfile`)
- Produces on `DocumentState`: `@Published var showID: UUID?`, round-tripped through `SessionData` (`var showID: UUID?` optional field, backward compatible with existing session files).

- [ ] **Step 1: DocumentState** - add `@Published var showID: UUID?`; add `var showID: UUID?` to `SessionData`; set `session.showID = showID` in `saveSession`; restore it in `restoreSession`.
- [ ] **Step 2: AppState** - delete the `// MARK: - Show Profiles` block (`saveShowProfile`, `updateShowProfile`, `deleteShowProfile`, `applyMatchingProfile`), the `showProfiles` property, and `showProfileService`; add `showStore`, `pendingAssociationDocumentID`, `associate`, `saveAsShow` per the interface. Rewrite `addDocument(from:)`:

```swift
@discardableResult
func addDocument(from url: URL, show: Show? = nil, allowAssociationPrompt: Bool = true) async -> DocumentState {
    let doc = addDocumentSmartly()
    doc.purchaseManager = purchaseManager

    let explicitShow = show
    let matched = explicitShow ?? showStore.matchShow(forFilename: url.lastPathComponent)
    let showTitle = matched?.title
    let showArtwork = matched?.artworkData

    await doc.loadAudioFile(from: url) { _, episode in
        if let showTitle {
            episode.showName = showTitle
            if episode.artwork == nil, let showArtwork {
                episode.artwork = showArtwork
            }
        }
    }
    if let matched {
        doc.showID = matched.id
        doc.saveSession()
    } else if allowAssociationPrompt, doc.hasEpisode, !showStore.shows.isEmpty {
        pendingAssociationDocumentID = doc.id
    }
    saveTabState()
    return doc
}
```

- [ ] **Step 3: EpisodeHeaderView** - the artwork context menu's save action (around line 314) calls `appState.saveAsShow(name:artwork:matchPattern:)`; update visible copy from "Save Show Profile" to "Save as Show" (check the sheet it presents and retitle accordingly, keeping the match pattern field).
- [ ] **Step 4: InboxService** - CLI inbox imports call `addDocument(from:allowAssociationPrompt: false)` so no sheet pops during background ingestion (find the `addDocument` call site and add the argument).
- [ ] **Step 5: Fix all remaining compile errors from the removed profile API** (SettingsView and ShowProfilesView still reference it; leave those for Task 8 if they still compile against `saveAsShow`, otherwise stub Settings' profile section out now by deleting the section and the two profile views in this task instead).
- [ ] **Step 6: Build macOS + iOS** - expect BUILD SUCCEEDED on both
- [ ] **Step 7: Commit** (`feat: wire Shows into import association and sessions`)

---

### Task 6: AppMode, ModeSwitcher, ContentView split, shows sidebar, Add Show sheet

**Files:**
- Create: `ChapterPod/Models/AppMode.swift` (port of `PD/Models/AppMode.swift`, `.studio` first)
- Create: `ChapterPod/Views/Dashboard/ModeSwitcher.swift` (port of `PD/Views/ModeSwitcher.swift`)
- Create: `ChapterPod/Views/Dashboard/DashboardView.swift` (shows sidebar + detail scaffold + Add Show sheet, adapted from `PD/DashboardView.swift`)
- Modify: `ChapterPod/ContentView.swift`
- Modify: `ChapterPod/Views/DocumentListView.swift` (ModeSwitcher at top)

**Interfaces:**
- Consumes: `ShowStore` CRUD, `iTunesAPIService`, `RSSService`, `FeedSyncService`, `ShowRefreshService.downloadArtwork`.
- Produces: `enum AppMode: String, CaseIterable, Identifiable { case studio, dashboard }` with `title`/`icon` (`waveform` / `rectangle.grid.2x2`); `struct ModeSwitcher: View` (`@Binding var mode: AppMode`); `struct DashboardView: View` taking `@Binding var mode: AppMode`; `ContentView` holding `@AppStorage("appMode") private var mode: AppMode = .studio` and switching between the Studio split view (today's body) and `DashboardView(mode: $mode)`.

- [ ] **Step 1: `AppMode.swift` + `ModeSwitcher.swift`** ported (studio case listed first; icons per spec; no other changes).
- [ ] **Step 2: `ContentView.swift`** - wrap today's `NavigationSplitView` in a `switch mode`; dashboard case renders `DashboardView(mode: $mode)`. Keep the error alert attached outside the switch so both modes get it.
- [ ] **Step 3: `DocumentListView.swift`** - insert `ModeSwitcher(mode: $mode)` + `Divider()` at the top of the sidebar VStack/List (pass the binding down from ContentView, or read `@AppStorage("appMode")` directly in DocumentListView; use AppStorage directly to avoid threading a binding through).
- [ ] **Step 4: `DashboardView.swift`** - adapt from `PD/DashboardView.swift`:
  - `NavigationSplitView`: sidebar = ModeSwitcher + `List(selection:)` of show rows (40pt artwork thumbnail from `artworkData` falling back to `AsyncImage(url:)` then mic placeholder; title, artist, unseen badge) + Add Show button; toolbar has Refresh All and Add Show. Detail = `ShowDetailView(showID:)` (Task 7; until then a `Text` placeholder is fine within this task only if Task 7 lands in the same PR - otherwise stub with `ContentUnavailableView`).
  - Selection by `Show.ID?`; on select, clear that show's `unseenEpisodeCount` via `showStore.update`.
  - Drag-to-reorder (`onMove` → `showStore.move`), context-menu delete with confirmation alert, swipe delete on iOS.
  - Add Show sheet ported from the source's `addPodcastSheet`: segmented Apple Podcasts / RSS Feed, required URL field, optional Spotify/YouTube/Castro fields, loading spinner, duplicate check by `podcastId`, error alert. On add: fetch via `iTunesAPIService.fetchPodcast` (+RSS enrich) or `RSSService.fetchFeed`, build a `Show`, run `FeedSyncService.merge`/`upsert(existing: [], ...)`, `await ShowRefreshService.downloadArtwork`, `showStore.add`, select it, fire `AnalyticsService` `addShow`.
  - Background refresh-all on `.task` (15-minute throttle per show, skip the selected one) and manual Refresh All button (force), tallying `insertedCount` into `unseenEpisodeCount` via `showStore.update`.
  - Drop of audio files onto a show row or the detail area: `appState.addDocument(from:show:)`, then `mode = .studio`.
- [ ] **Step 5: Add `case addShow = "added_show"` to `AnalyticsAction`.**
- [ ] **Step 6: Build macOS + iOS** - expect BUILD SUCCEEDED
- [ ] **Step 7: Commit** (`feat: add Dashboard mode with shows sidebar and Add Show sheet`)

---

### Task 7: Show detail view

**Files:**
- Create: `ChapterPod/Utilities/ArtworkColorExtractor.swift` (port of `PD/Utilities/ArtworkColorExtractor.swift`; add a `color(for data: Data?)` overload that skips the network for `artworkData`)
- Create: `ChapterPod/Views/Dashboard/ShowDetailView.swift`
- Create: `ChapterPod/Views/Dashboard/ShowDetailComponents.swift` (`StatTile`, `AppLinkChip`, `FeedEpisodeRowView` ported from `PD/Views/Components/StatTile.swift`, `PD/Views/Components/AppLinkChip.swift`, `PD/Views/EpisodeRowView.swift`)

**Interfaces:**
- Consumes: `ShowStore` (`show(id:)`, `update`), `ShowRefreshService.refresh`, `ArtworkColorExtractor`.
- Produces: `struct ShowDetailView: View` (`let showID: UUID`; reads the show from `appState.showStore`).

- [ ] **Step 1: Port `ArtworkColorExtractor`** (pixel math verbatim; add the Data overload; keep URL variant for shows without cached artwork).
- [ ] **Step 2: Port `StatTile` / `AppLinkChip`** from the source components (check their source before porting; adapt `glassEffect` usage only if it fails to compile on iOS).
- [ ] **Step 3: `ShowDetailView.swift`** adapted from `PD/Views/PodcastDetailView.swift`:
  - Hero header: 92pt artwork (artworkData → AsyncImage → placeholder), title, artist, tinted gradient background from `ArtworkColorExtractor`, app chip row, stat tiles (Episodes / Latest / Refreshed with "-" fallbacks - use a plain hyphen, not an em dash).
  - App chips: Overcast + Pocket Casts from `show.itunesID` (hidden when nil), Apple Podcasts from `applePodcastsURL`, add-or-open chips for Spotify/YouTube/Castro with the alert-based URL entry (edits go through `showStore.update`).
  - Match pattern editor: a labeled TextField in a "Import Matching" group under the header; commits via `showStore.update`. Copy: "Files whose name contains this text are matched to this show automatically."
  - Recent Episodes list of `show.sortedEpisodes` via `FeedEpisodeRowView` (title, formatted date, duration, 2-line description snippet with HTML tags stripped: reuse the simple `String` extension from the source's row view if present, otherwise strip with a regex `<[^>]+>` replace).
  - Feed-less show: header + match pattern only, plus a hint row: "This show has no feed. Add it again from Apple Podcasts or RSS to see episode info." Feed shows also show a feed-unreachable warning row when the last refresh degraded.
  - `.task(id: showID)`: `ShowRefreshService.refresh` when `lastRefreshed` older than 10 minutes (always clears `unseenEpisodeCount`); toolbar Refresh button forces it; results applied via `showStore.update`.
- [ ] **Step 4: Wire `ShowDetailView` into `DashboardView`'s detail column** (replace the Task 6 stub).
- [ ] **Step 5: Build macOS + iOS** - expect BUILD SUCCEEDED
- [ ] **Step 6: Commit** (`feat: add show detail view with stats, links, and episodes`)

---

### Task 8: Associate Show sheet + profile UI removal

**Files:**
- Create: `ChapterPod/Views/Dashboard/AssociateShowSheet.swift` (port of `PD/Views/AssociateShowSheet.swift`, adapted to `Show` + iOS presentation)
- Modify: `ChapterPod/ContentView.swift` (present the sheet from Studio mode)
- Modify: `ChapterPod/Views/SettingsView.swift` (remove the Show Profiles section)
- Delete: `ChapterPod/Models/ShowProfile.swift`, `ChapterPod/Services/ShowProfileService.swift`, `ChapterPod/Views/ShowProfilesView.swift`, `ChapterPod/Views/ShowProfileRowView.swift`

**Interfaces:**
- Consumes: `appState.pendingAssociationDocumentID`, `appState.associate(documentID:with:)`, `showStore.shows`.

- [ ] **Step 1: `AssociateShowSheet.swift`** - port the layout (header, scrolling show rows with artwork/title/artist, Keep Unassociated footer); rows use `artworkData` first; fixed 460x460 frame macOS-only (`#if os(macOS)`), natural sizing + `.presentationDetents([.medium])` on iOS.
- [ ] **Step 2: ContentView** - in the Studio branch, present via `.sheet(isPresented:)` bound to `appState.pendingAssociationDocumentID != nil` (clearing on dismiss); `onAssociate` calls `appState.associate(documentID:with:)`, `onSkip` just clears the pending ID.
- [ ] **Step 3: Remove the profiles Settings section and delete the four legacy files.** Keep `ShowProfile` the struct only if ShowStore migration still needs it - it does (Task 1 decodes it), so move the bare Codable struct declaration into `ShowStore.swift` as a `private struct LegacyShowProfile` (fields: `id`, `name`, `matchPattern`, `artwork`, `createdAt` matching the old coding keys) and update the migration decode, then delete `ShowProfile.swift`. Update `ShowStoreTests` to build its fixture JSON by hand instead of encoding `ShowProfile`.
- [ ] **Step 4: Grep for `ShowProfile`** - expect zero hits outside ShowStore's legacy decode and docs.
- [ ] **Step 5: Build macOS + iOS** - expect BUILD SUCCEEDED
- [ ] **Step 6: Commit** (`feat: add associate-show sheet on import; remove Show Profiles UI`)

---

### Task 9: Docs and final verification

**Files:**
- Modify: `CLAUDE.md` (replace the Show profiles section with Shows/Dashboard; document AppMode, ShowStore path, association flow; update the view hierarchy sketch)

- [ ] **Step 1: Update `CLAUDE.md`.**
- [ ] **Step 2: Full builds** macOS + iOS - expect BUILD SUCCEEDED on both.
- [ ] **Step 3: Grep for em dashes in new user-facing strings** (`grep -rn "—" ChapterPod/Views/Dashboard ChapterPod/Models/AppMode.swift`) - expect none in UI copy.
- [ ] **Step 4: Commit** (`docs: document Shows and Dashboard architecture`)
