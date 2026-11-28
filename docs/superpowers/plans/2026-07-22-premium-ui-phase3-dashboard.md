# Premium UI Phase 3: Dashboard Deluxe Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Upgrade the Dashboard: blurred-artwork hero backdrop, glass stat tiles with a release-cadence sparkline and starred rating, a featured latest-episode card with a New badge, compact expandable rows for older episodes, and sidebar rows with latest-date subtitles and artwork-tinted badges.

**Architecture:** A pure `ReleaseCadenceService` (median-gap frequency + typical weekday, unit tested) feeds a new `CadenceTile`. `ShowDetailView`'s hero swaps its flat gradient for the blurred artwork itself with a background-colored veil. `FeedEpisodeRowView` gains a featured mode; a new `ExpandableEpisodeRow` wraps it for older episodes. Spec: `docs/superpowers/specs/2026-07-22-premium-ui-design.md` (Part 3).

**Tech Stack:** SwiftUI (iOS 26 / macOS 26), swift-testing, no new dependencies. Phase 1's `DocumentTint`/`ArtworkColorExtractor.uiTint` are available app-wide.

## Global Constraints

- Light AND dark mode first-class; the hero veil uses `BackgroundStyle.background` so it adapts automatically.
- Unchanged: add/connect feed flows, `ShowInfoPopover`, rating breakdown popover, refresh throttles, drop-to-import, sidebar reordering/deletion, show-notes rendering, download/copy chips. Every existing episode action stays reachable within one tap.
- New user-facing strings limited to: "New", "Collapse", "Latest", cadence labels ("Daily", "Weekly", "Every 2 weeks", "Monthly", "Varies") and "<Weekday>s" forms. No em dashes anywhere. The cadence caption separator is a middle dot ("Weekly · Fridays").
- Module `Chapterize` for tests; this project has default MainActor isolation, so pure helpers are marked `nonisolated`.
- Commit messages: plain imperative sentence, no prefixes. All commands run from `/Users/matt/Apps/ChapterPod`.
- Do not touch Studio files (`EpisodeEditorView`, `TranscriptChapterView`, `NowPlayingCard`, etc.) in this phase.

---

### Task 1: ReleaseCadenceService

**Files:**
- Create: `ChapterPod/Services/ReleaseCadenceService.swift`
- Create: `ChapterPodTests/ReleaseCadenceServiceTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces (Task 2 depends on these exact names): `struct ReleaseCadence: Equatable` with `frequency: Frequency` (`daily|weekly|biweekly|monthly|irregular`), `typicalWeekday: Int?`, `recentGapsDays: [Double]`, `label: String`, `func weekdayName(calendar:) -> String?`; and `ReleaseCadenceService.cadence(for dates: [Date], calendar: Calendar) -> ReleaseCadence?`.

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/ReleaseCadenceServiceTests.swift`:

```swift
//
//  ReleaseCadenceServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct ReleaseCadenceServiceTests {

    /// Fixed UTC Gregorian calendar so weekday math is deterministic.
    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    /// 2026-07-03 was a Friday. Builds `count` dates stepping back `gapDays`.
    private static func dates(count: Int, gapDays: Double, from start: Date = friday) -> [Date] {
        (0..<count).map { start.addingTimeInterval(-Double($0) * gapDays * 86_400) }
    }

    private static let friday: Date = {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 7; comps.day = 3; comps.hour = 12
        return calendar.date(from: comps)!
    }()

    @Test func fewerThanThreeDatesIsNil() {
        #expect(ReleaseCadenceService.cadence(for: [], calendar: Self.calendar) == nil)
        #expect(ReleaseCadenceService.cadence(for: Self.dates(count: 2, gapDays: 7), calendar: Self.calendar) == nil)
    }

    @Test func weeklyFridaysDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 6, gapDays: 7), calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.typicalWeekday == 6)
        #expect(cadence?.label == "Weekly")
        #expect(cadence?.weekdayName(calendar: Self.calendar) == "Fridays")
        #expect(cadence?.recentGapsDays.count == 5)
    }

    @Test func biweeklyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 5, gapDays: 14), calendar: Self.calendar)
        #expect(cadence?.frequency == .biweekly)
        #expect(cadence?.label == "Every 2 weeks")
    }

    @Test func monthlyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 5, gapDays: 30), calendar: Self.calendar)
        #expect(cadence?.frequency == .monthly)
        #expect(cadence?.label == "Monthly")
    }

    @Test func dailyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 6, gapDays: 1), calendar: Self.calendar)
        #expect(cadence?.frequency == .daily)
        #expect(cadence?.label == "Daily")
    }

    @Test func irregularGapsDetected() {
        let start = Self.friday
        let dates = [start,
                     start.addingTimeInterval(-60 * 86_400),
                     start.addingTimeInterval(-160 * 86_400),
                     start.addingTimeInterval(-360 * 86_400)]
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .irregular)
        #expect(cadence?.label == "Varies")
    }

    @Test func mixedWeekdaysHaveNoTypicalWeekday() {
        // Alternating 6- and 8-day gaps: weekly cadence, but the weekday drifts.
        let start = Self.friday
        var dates = [start]
        var offset = 0.0
        for i in 0..<6 {
            offset += (i % 2 == 0) ? 6 : 8
            dates.append(start.addingTimeInterval(-offset * 86_400))
        }
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.typicalWeekday == nil)
    }

    @Test func usesOnlyTenMostRecentDates() {
        // 12 weekly dates then ancient outliers: outliers beyond 10 are ignored.
        var dates = Self.dates(count: 10, gapDays: 7)
        dates.append(Self.friday.addingTimeInterval(-2000 * 86_400))
        dates.append(Self.friday.addingTimeInterval(-3000 * 86_400))
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.recentGapsDays.count == 9)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ReleaseCadenceServiceTests 2>&1 | tail -8`
Expected: build FAILURE with "cannot find 'ReleaseCadenceService' in scope".

- [ ] **Step 3: Implement**

Create `ChapterPod/Services/ReleaseCadenceService.swift`:

```swift
//
//  ReleaseCadenceService.swift
//  ChapterPod
//

import Foundation

/// How often a show publishes, derived from its recent episode dates.
struct ReleaseCadence: Equatable {
    enum Frequency: Equatable {
        case daily, weekly, biweekly, monthly, irregular
    }

    let frequency: Frequency
    /// Calendar weekday component (1 = Sunday) most recent episodes land on,
    /// when at least 60 percent of them share it; nil otherwise.
    let typicalWeekday: Int?
    /// Gaps between consecutive recent episodes in days, oldest first. Drives
    /// the cadence tile's sparkline.
    let recentGapsDays: [Double]

    var label: String {
        switch frequency {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .biweekly: "Every 2 weeks"
        case .monthly: "Monthly"
        case .irregular: "Varies"
        }
    }

    /// "Fridays" style plural weekday name; nil when there is no typical weekday.
    func weekdayName(calendar: Calendar = .current) -> String? {
        guard let typicalWeekday else { return nil }
        let symbols = calendar.weekdaySymbols
        guard typicalWeekday >= 1, typicalWeekday <= symbols.count else { return nil }
        return symbols[typicalWeekday - 1] + "s"
    }
}

enum ReleaseCadenceService {
    /// Cadence from episode release dates. Nil below 3 dated episodes; uses
    /// only the 10 most recent so a show's ancient history cannot skew it.
    nonisolated static func cadence(for dates: [Date], calendar: Calendar = .current) -> ReleaseCadence? {
        let recent = Array(dates.sorted(by: >).prefix(10))
        guard recent.count >= 3 else { return nil }

        let ordered = Array(recent.reversed())
        var gaps: [Double] = []
        for i in 1..<ordered.count {
            gaps.append(ordered[i].timeIntervalSince(ordered[i - 1]) / 86_400)
        }

        let sortedGaps = gaps.sorted()
        let median = sortedGaps[sortedGaps.count / 2]

        let frequency: ReleaseCadence.Frequency
        switch median {
        case ..<1.5: frequency = .daily
        case ..<9: frequency = .weekly
        case ..<18: frequency = .biweekly
        case ..<45: frequency = .monthly
        default: frequency = .irregular
        }

        var weekdayCounts: [Int: Int] = [:]
        for date in ordered {
            weekdayCounts[calendar.component(.weekday, from: date), default: 0] += 1
        }
        let typicalWeekday = weekdayCounts.max { $0.value < $1.value }.flatMap { best in
            Double(best.value) / Double(ordered.count) >= 0.6 ? best.key : nil
        }

        return ReleaseCadence(frequency: frequency, typicalWeekday: typicalWeekday, recentGapsDays: gaps)
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ReleaseCadenceServiceTests 2>&1 | tail -8`
Expected: TEST SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Services/ReleaseCadenceService.swift ChapterPodTests/ReleaseCadenceServiceTests.swift
git commit -m "Add ReleaseCadenceService for show publish cadence"
```

---

### Task 2: Hero backdrop and stat tiles

**Files:**
- Modify: `ChapterPod/Views/Dashboard/ShowDetailView.swift` (`heroHeader`, `statTiles`)
- Modify: `ChapterPod/Views/Dashboard/ShowDetailComponents.swift` (`StatTile` background; new `CadenceTile`)

**Interfaces:**
- Consumes: `ReleaseCadenceService.cadence(for:)`, `ReleaseCadence` (Task 1), existing `heroTint`, `PlatformImage`.
- Produces: `CadenceTile(cadence: ReleaseCadence, tint: Color)` view.

- [ ] **Step 1: Blurred artwork hero backdrop**

In `ShowDetailView.swift`, add `@Environment(\.colorScheme) private var colorScheme` to the view's properties. Then in `heroHeader(for:)`, replace the existing `.background { LinearGradient(...) }` block with:

```swift
        .background {
            if let data = show.artworkData, let image = PlatformImage(data: data) {
                GeometryReader { geo in
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(1.2)
                        .blur(radius: 40)
                        .saturation(1.4)
                        .opacity(colorScheme == .dark ? 0.55 : 0.40)
                        .clipped()
                }
                .overlay {
                    // Veil: fade the backdrop into the page background so the
                    // header melts into the episode list below.
                    Rectangle()
                        .fill(BackgroundStyle.background)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.35), location: 0.7),
                                    .init(color: .black, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            } else {
                LinearGradient(
                    colors: [heroTint.opacity(0.30), heroTint.opacity(0.12), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipped()
```

- [ ] **Step 2: Glass stat tiles**

In `ShowDetailComponents.swift`, in `StatTile`, replace:

```swift
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 9))
```

with:

```swift
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 9))
```

- [ ] **Step 3: Add CadenceTile**

In `ShowDetailComponents.swift`, below `StatTile`, add:

```swift
// MARK: - Cadence Tile

/// Header stat showing how often the show publishes: a sparkline of the
/// recent gaps between episodes over a "Weekly · Fridays" style caption.
struct CadenceTile: View {
    let cadence: ReleaseCadence
    let tint: Color

    private var caption: String {
        if let weekday = cadence.weekdayName() {
            return "\(cadence.label) · \(weekday)"
        }
        return cadence.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(cadence.recentGapsDays.enumerated()), id: \.offset) { _, gap in
                    let maxGap = cadence.recentGapsDays.max() ?? 1
                    Capsule()
                        .fill(tint)
                        .frame(width: 4, height: 4 + 10 * (maxGap > 0 ? gap / maxGap : 0))
                }
            }
            .frame(height: 15, alignment: .bottom)

            Text(caption)
                .font(.caption2)
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 9))
    }
}
```

- [ ] **Step 4: Wire cadence + star into statTiles**

In `ShowDetailView.statTiles(for:)`, replace the "Latest" `StatTile`:

```swift
            StatTile(
                value: show.latestEpisode?.releaseDate?
                    .formatted(date: .abbreviated, time: .omitted) ?? "-",
                caption: "Latest"
            )
```

with:

```swift
            if let cadence = ReleaseCadenceService.cadence(for: show.episodes.compactMap(\.releaseDate)) {
                CadenceTile(cadence: cadence, tint: heroTint)
            } else {
                StatTile(
                    value: show.latestEpisode?.releaseDate?
                        .formatted(date: .abbreviated, time: .omitted) ?? "-",
                    caption: "Latest"
                )
            }
```

And in the rating tile, change `value: String(format: "%.1f", average)` to `value: String(format: "%.1f ★", average)`.

- [ ] **Step 5: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 6: Commit**

```bash
git add ChapterPod/Views/Dashboard/ShowDetailView.swift ChapterPod/Views/Dashboard/ShowDetailComponents.swift
git commit -m "Back the show hero with blurred artwork and cadence stat tile"
```

---

### Task 3: Featured latest episode and compact rows

**Files:**
- Modify: `ChapterPod/Views/Dashboard/FeedEpisodeRowView.swift` (featured mode; `formattedMeta` extraction; new `ExpandableEpisodeRow`)
- Modify: `ChapterPod/Views/Dashboard/ShowDetailView.swift` (`episodesSection`)

**Interfaces:**
- Consumes: existing `FeedEpisodeRowView`, `heroTint`.
- Produces: `FeedEpisodeRowView(episode:itunesID:isFeatured:featuredTint:)` (new params default to `false`/`.accentColor` so existing call sites compile) and `ExpandableEpisodeRow(episode:itunesID:)`.

- [ ] **Step 1: Extract shared meta text onto FeedEpisode**

In `FeedEpisodeRowView.swift`, the private `metaLine`/`formattedDuration` logic moves to an extension so the compact row reuses it. Add at file scope (bottom of the file):

```swift
// MARK: - Shared meta text

extension FeedEpisode {
    /// "Jul 18 · 1:12:04" style date-and-duration line.
    var formattedMeta: String {
        var parts: [String] = []
        if let date = releaseDate {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if let millis = durationMillis, millis > 0 {
            let hours = millis / 3_600_000
            let minutes = (millis % 3_600_000) / 60_000
            let seconds = (millis % 60_000) / 1000
            parts.append(hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
                : String(format: "%d:%02d", minutes, seconds))
        }
        return parts.joined(separator: " · ")
    }
}
```

Then in `FeedEpisodeRowView`, delete the private `metaLine` and `formattedDuration` members and change their one usage to `episode.formattedMeta` (the `if !metaLine.isEmpty` check becomes `if !episode.formattedMeta.isEmpty`, bound to a local `let meta = episode.formattedMeta` to avoid computing twice).

- [ ] **Step 2: Featured mode on FeedEpisodeRowView**

Add two properties after `itunesID`:

```swift
    /// Featured (latest-episode) treatment: tinted gradient card + New badge.
    var isFeatured = false
    var featuredTint: Color = .accentColor
```

Add next to the other private helpers:

```swift
    private var isNewRelease: Bool {
        guard let date = episode.releaseDate else { return false }
        return Date().timeIntervalSince(date) < 7 * 24 * 3600
    }
```

In the title `HStack`, directly before `downloadButton`, insert the badge:

```swift
                        if isFeatured && isNewRelease {
                            Text("New")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(featuredTint, in: Capsule())
                        }
```

Replace the card background modifier:

```swift
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12))
```

with:

```swift
        .background {
            if isFeatured {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(
                        colors: [featuredTint.opacity(0.22), featuredTint.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(featuredTint.opacity(0.3)))
            } else {
                RoundedRectangle(cornerRadius: 12).fill(cardBackground)
            }
        }
```

(The existing `.shadow` modifier stays.)

- [ ] **Step 3: Add ExpandableEpisodeRow**

In `FeedEpisodeRowView.swift`, at file scope below `FeedEpisodeRowView`, add:

```swift
// MARK: - Expandable Episode Row

/// Older episodes render as a compact one-line row that expands in place to
/// the full card, so every action stays one tap away without the list
/// drowning in chips.
struct ExpandableEpisodeRow: View {
    let episode: FeedEpisode
    let itunesID: String?

    @State private var isExpanded = false

    var body: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded = false }
                } label: {
                    Label("Collapse", systemImage: "chevron.up")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                FeedEpisodeRowView(episode: episode, itunesID: itunesID)
            }
        } else {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded = true }
            } label: {
                compactRow
            }
            .buttonStyle(.plain)
        }
    }

    private var compactRow: some View {
        HStack(spacing: 10) {
            compactArtwork

            Text(episode.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(episode.formattedMeta)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            #if os(macOS)
            RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
            #else
            RoundedRectangle(cornerRadius: 9).fill(Color(uiColor: .secondarySystemBackground))
            #endif
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var compactArtwork: some View {
        if let artworkURL = episode.artworkURL, let url = URL(string: artworkURL) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 5).fill(Color.gray.opacity(0.3))
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        } else {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 26, height: 26)
        }
    }
}
```

- [ ] **Step 4: Wire into episodesSection**

In `ShowDetailView.episodesSection(for:)`, replace:

```swift
                LazyVStack(spacing: 10) {
                    ForEach(show.sortedEpisodes) { episode in
                        FeedEpisodeRowView(episode: episode, itunesID: show.itunesID)
                    }
                }
```

with:

```swift
                LazyVStack(spacing: 8) {
                    if let latest = show.sortedEpisodes.first {
                        FeedEpisodeRowView(
                            episode: latest,
                            itunesID: show.itunesID,
                            isFeatured: true,
                            featuredTint: heroTint
                        )
                    }
                    ForEach(Array(show.sortedEpisodes.dropFirst())) { episode in
                        ExpandableEpisodeRow(episode: episode, itunesID: show.itunesID)
                    }
                }
```

- [ ] **Step 5: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 6: Commit**

```bash
git add ChapterPod/Views/Dashboard/FeedEpisodeRowView.swift ChapterPod/Views/Dashboard/ShowDetailView.swift
git commit -m "Feature the latest episode and collapse older rows"
```

---

### Task 4: Sidebar polish

**Files:**
- Modify: `ChapterPod/Views/Dashboard/DashboardView.swift` (`ShowRowView` only)

**Interfaces:**
- Consumes: `ArtworkColorExtractor.uiTint(for:)`, `DocumentTint` (Phase 1).
- Produces: visual only.

- [ ] **Step 1: Latest-date subtitle and tinted badge**

Replace the `ShowRowView` struct body-level members as follows. Add properties:

```swift
    @Environment(\.colorScheme) private var colorScheme
    @State private var badgeTint: DocumentTint?
```

Replace the artist-name `Text` block:

```swift
                if !show.artistName.isEmpty {
                    Text(show.artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
```

with:

```swift
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
```

Change the badge's background from `.background(Color.accentColor, in: Capsule())` to:

```swift
                    .background(badgeTint?.resolved(for: colorScheme) ?? Color.accentColor, in: Capsule())
```

Add at the end of the `HStack`'s modifier chain (after `.padding(.vertical, 4)`):

```swift
        .task(id: show.artworkData?.count ?? -1) {
            badgeTint = await Self.tint(for: show.artworkData)
        }
```

Add these members to `ShowRowView`:

```swift
    /// "Artist · 3 days ago" caption; either part may be missing.
    private var subtitle: String {
        var parts: [String] = []
        if !show.artistName.isEmpty { parts.append(show.artistName) }
        if let date = show.latestEpisode?.releaseDate {
            parts.append(date.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    @concurrent
    private nonisolated static func tint(for data: Data?) async -> DocumentTint? {
        ArtworkColorExtractor.uiTint(for: data)
    }
```

Note: `Show.latestEpisode` already exists (used by `ShowDetailView.statTiles`). If the compiler disagrees, check `Show.swift` for the correct property name and report NEEDS_CONTEXT if absent.

- [ ] **Step 2: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/Dashboard/DashboardView.swift
git commit -m "Add latest-episode dates and tinted badges to the shows sidebar"
```

---

### Task 5: Full verification

**Files:** none; verification only.

- [ ] **Step 1: Full unit test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -5`
Expected: TEST SUCCEEDED.

- [ ] **Step 2: Both platform builds**

Run both build commands. Expected: BUILD SUCCEEDED twice.

- [ ] **Step 3: Manual checklist for the user**

- Hero backdrop in light and dark on both platforms: legible title/chips over blurred artwork; feed-less and RSS-only shows fall back cleanly (no artwork → flat tint gradient).
- Cadence tile reads correctly for a weekly show, hides gracefully (falls back to Latest) for shows with under 3 dated episodes.
- Featured card: gradient + New badge only when the latest episode is under 7 days old; all chips work.
- Compact rows expand/collapse smoothly; every action (download, copies, notes) reachable after one tap; show notes render.
- Sidebar: dates read correctly, unseen badges pick up per-show artwork color, reorder/delete/drop-import all still work.
