# Premium UI Phase 2: Transcript Reader Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the transcript from a table of boxed rows into a calm reader: continuous text column, gutter timestamps, playback dimming, chapter section headers, in-text search highlighting, and follow-pause with a "Resume following" pill.

**Architecture:** A pure `TranscriptSearch` helper (match ranges + `AttributedString` builder) carries the testable logic. `TranscriptChapterView` unifies both platforms on one `ScrollView` + `LazyVStack` path, and `TranscriptRowView` is rewritten as a reader row (gutter, dimming, chapter header). Follow state pauses on user scroll via `onScrollPhaseChange`. Spec: `docs/superpowers/specs/2026-07-22-premium-ui-design.md` (Part 2).

**Tech Stack:** SwiftUI (iOS 26 / macOS 26), swift-testing, no new dependencies. Phase 1's `\.documentTint` environment value is available in all editor views.

## Global Constraints

- Light AND dark mode first-class (all colors are semantic or `documentTint`-derived).
- Every current transcript capability is preserved: tap-to-seek, per-segment add-chapter, chapter drag to re-time, Command+F search with count/prev/next, Export Clip entry point, transcript progress view.
- No em dashes in any user-facing copy (new strings in this phase: "Resume following", "Add chapter here", "Untitled", "Search transcript", "Drag onto a line to move this chapter").
- Module name for tests is `Chapterize`. Commit messages: plain imperative sentence, no `feat:` prefixes.
- All commands run from `/Users/matt/Apps/ChapterPod`.
- Do not modify `ChapterListView`/`ChapterRowView` or any Dashboard file in this phase.

---

### Task 1: TranscriptSearch helper

**Files:**
- Create: `ChapterPod/Utilities/TranscriptSearch.swift`
- Create: `ChapterPodTests/TranscriptSearchTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces (Task 2 depends on these exact names): `TranscriptSearch.matchRanges(in text: String, query: String) -> [Range<String.Index>]` and `TranscriptSearch.highlighted(_ text: String, query: String, tint: Color, emphasized: Bool) -> AttributedString`.

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/TranscriptSearchTests.swift`:

```swift
//
//  TranscriptSearchTests.swift
//  ChapterPodTests
//

import Testing
import SwiftUI
@testable import Chapterize

struct TranscriptSearchTests {

    // MARK: - matchRanges

    @Test func emptyQueryHasNoMatches() {
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "").isEmpty)
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "   ").isEmpty)
    }

    @Test func matchesAreCaseInsensitive() {
        let ranges = TranscriptSearch.matchRanges(in: "Hello HELLO hello", query: "hello")
        #expect(ranges.count == 3)
    }

    @Test func noMatchReturnsEmpty() {
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "xyz").isEmpty)
    }

    @Test func queryIsTrimmedBeforeMatching() {
        let ranges = TranscriptSearch.matchRanges(in: "hello world", query: "  world ")
        #expect(ranges.count == 1)
    }

    @Test func adjacentMatchesDoNotOverlap() {
        let ranges = TranscriptSearch.matchRanges(in: "aaaa", query: "aa")
        #expect(ranges.count == 2)
    }

    // MARK: - highlighted

    @Test func highlightedMarksEveryMatch() {
        let attr = TranscriptSearch.highlighted("Hello hello world", query: "hello", tint: .blue, emphasized: false)
        let highlightedRuns = attr.runs.filter { $0.backgroundColor != nil }.count
        #expect(highlightedRuns == 2)
    }

    @Test func highlightedWithoutMatchesHasNoBackgrounds() {
        let attr = TranscriptSearch.highlighted("Hello world", query: "xyz", tint: .blue, emphasized: false)
        #expect(attr.runs.allSatisfy { $0.backgroundColor == nil })
    }

    @Test func highlightedPreservesFullText() {
        let attr = TranscriptSearch.highlighted("Hello hello world", query: "hello", tint: .blue, emphasized: true)
        #expect(String(attr.characters) == "Hello hello world")
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/TranscriptSearchTests 2>&1 | tail -8`
Expected: build FAILURE with "cannot find 'TranscriptSearch' in scope".

- [ ] **Step 3: Implement**

Create `ChapterPod/Utilities/TranscriptSearch.swift`:

```swift
//
//  TranscriptSearch.swift
//  ChapterPod
//

import SwiftUI

/// Pure helpers for in-text transcript search highlighting.
enum TranscriptSearch {
    /// Case-insensitive, diacritic-insensitive ranges of `query` within
    /// `text`. The query is whitespace-trimmed first; empty queries match
    /// nothing. Matches never overlap: the search resumes after each match.
    nonisolated static func matchRanges(in text: String, query: String) -> [Range<String.Index>] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(
                  of: trimmed,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<text.endIndex
              ) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    /// The text with every search match given a tinted background.
    /// `emphasized` (the row holding the current match) gets a stronger
    /// background and bold matches.
    nonisolated static func highlighted(_ text: String, query: String, tint: Color, emphasized: Bool) -> AttributedString {
        var attributed = AttributedString(text)
        for range in matchRanges(in: text, query: query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].backgroundColor = tint.opacity(emphasized ? 0.45 : 0.22)
            if emphasized {
                attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return attributed
    }
}
```

If the test's `run.backgroundColor` dynamic lookup is ambiguous, use `run[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self]` in the tests instead.

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/TranscriptSearchTests 2>&1 | tail -8`
Expected: TEST SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Utilities/TranscriptSearch.swift ChapterPodTests/TranscriptSearchTests.swift
git commit -m "Add TranscriptSearch in-text highlighting helper"
```

---

### Task 2: Reader layout rewrite

**Files:**
- Modify: `ChapterPod/Views/TranscriptChapterView.swift` (rewrites `transcriptList`, `transcriptHeader`, and the whole `TranscriptRowView` struct)

**Interfaces:**
- Consumes: `TranscriptSearch.highlighted` (Task 1), `\.documentTint` environment (Phase 1), `PlatformImage` (existing).
- Produces: `TranscriptRowView` with a changed memberwise init — `isSearchResult` is REMOVED and `episodeArtwork: Data?` is ADDED as the second parameter. Task 3 modifies `transcriptList` further; this task must leave it compiling and complete.

- [ ] **Step 1: Replace `transcriptList`**

In `ChapterPod/Views/TranscriptChapterView.swift`, replace the entire `transcriptList` computed property (both the `#if os(iOS)` ScrollView branch and the `#else` List branch collapse into ONE shared path; the platform split is deliberately removed because rows are now lightweight). Also add the `readerMaxWidth` constant:

```swift
    /// Reader column width: roughly 68 characters of body text.
    private static let readerMaxWidth: CGFloat = 680

    @ViewBuilder
    private var transcriptList: some View {
        let subtitles = appState.generatedSubtitles
        let episodeArtwork = appState.currentEpisode?.artwork

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(subtitles.enumerated()), id: \.element.id) { index, subtitle in
                        TranscriptRowView(
                            subtitle: subtitle,
                            episodeArtwork: episodeArtwork,
                            isCurrentlyPlaying: index == currentlyPlayingIndex,
                            isCurrentSearchResult: !searchResultIndices.isEmpty &&
                                currentSearchResultIndex < searchResultIndices.count &&
                                searchResultIndices[currentSearchResultIndex] == index,
                            searchText: searchText,
                            chapterAtTimestamp: chapterMapping[subtitle.id],
                            onTap: {
                                audioPlayer.seekAndPlay(to: subtitle.startTime)
                            },
                            onAddChapter: {
                                appState.pendingChapterTime = subtitle.startTime
                            },
                            onChapterDropped: { chapterId in
                                moveChapter(chapterId, toSubtitle: subtitle)
                            }
                        )
                        .id(subtitle.id)
                    }
                }
                .frame(maxWidth: Self.readerMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .onChange(of: currentlyPlayingIndex) { _, newIndex in
                if !showSearch, let index = newIndex, index < subtitles.count {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(subtitles[index].id, anchor: .center)
                    }
                }
            }
            .onChange(of: currentSearchResultIndex) { _, _ in
                scrollToCurrentSearchResult(proxy: proxy, subtitles: subtitles)
            }
            .onChange(of: searchResultIndices) { _, _ in
                scrollToCurrentSearchResult(proxy: proxy, subtitles: subtitles)
            }
            .safeAreaInset(edge: .top) {
                VStack(spacing: 0) {
                    transcriptHeader
                    if showSearch {
                        searchBar
                    }
                }
            }
        }
        .background(
            // Hidden button to capture Command+F
            Button("") {
                toggleSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .hidden()
        )
    }
```

- [ ] **Step 2: Quiet the header**

Replace `transcriptHeader` with:

```swift
    @ViewBuilder
    private var transcriptHeader: some View {
        HStack {
            Label("\(appState.generatedSubtitles.count) segments", systemImage: "text.alignleft")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            Spacer()

            Button {
                showClipExport = true
            } label: {
                Label("Export Clip", systemImage: "film.stack")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(appState.generatedSubtitles.isEmpty)

            Button {
                toggleSearch()
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Search transcript")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
    }
```

- [ ] **Step 3: Rewrite `TranscriptRowView`**

Replace the ENTIRE `TranscriptRowView` struct (from `struct TranscriptRowView: View, Equatable {` to its closing brace, including the old `chapterMarker`, `backgroundColor`, `strokeColor`, `strokeWidth` members, which all go away) with:

```swift
struct TranscriptRowView: View, Equatable {
    let subtitle: Subtitle
    let episodeArtwork: Data?
    let isCurrentlyPlaying: Bool
    let isCurrentSearchResult: Bool
    let searchText: String
    let chapterAtTimestamp: Chapter?
    let onTap: () -> Void
    let onAddChapter: () -> Void
    let onChapterDropped: (UUID) -> Void

    @Environment(\.documentTint) private var documentTint
    @State private var isTargeted = false
    @State private var isHovering = false

    /// On macOS the add-chapter button only appears on hover; iOS and iPadOS always show it.
    private var showsAddButton: Bool {
        #if os(macOS)
        return isHovering
        #else
        return true
        #endif
    }

    static func == (lhs: TranscriptRowView, rhs: TranscriptRowView) -> Bool {
        lhs.subtitle.id == rhs.subtitle.id &&
        lhs.episodeArtwork == rhs.episodeArtwork &&
        lhs.isCurrentlyPlaying == rhs.isCurrentlyPlaying &&
        lhs.isCurrentSearchResult == rhs.isCurrentSearchResult &&
        lhs.searchText == rhs.searchText &&
        lhs.chapterAtTimestamp?.id == rhs.chapterAtTimestamp?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let chapter = chapterAtTimestamp {
                chapterHeader(chapter: chapter)
            }

            HStack(alignment: .top, spacing: 12) {
                gutter

                Text(displayText)
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(isCurrentlyPlaying ? HierarchicalShapeStyle.primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
        }
        .contentShape(Rectangle())
        .background {
            if isTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .fill(documentTint.opacity(0.15))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isCurrentlyPlaying)
        #if os(macOS)
        .onHover { hovering in
            isHovering = hovering
        }
        #endif
        .onTapGesture {
            onTap()
        }
        .dropDestination(for: String.self) { items, location in
            guard let uuidString = items.first,
                  let chapterId = UUID(uuidString: uuidString) else { return false }
            onChapterDropped(chapterId)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    // MARK: - Pieces

    /// Subtitle text with in-text search match highlighting.
    private var displayText: AttributedString {
        guard !searchText.isEmpty else { return AttributedString(subtitle.text) }
        return TranscriptSearch.highlighted(
            subtitle.text,
            query: searchText,
            tint: documentTint,
            emphasized: isCurrentSearchResult
        )
    }

    private var gutter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TimeFormatter.string(from: subtitle.startTime))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(isCurrentlyPlaying ? AnyShapeStyle(documentTint) : AnyShapeStyle(.tertiary))

            Button {
                onAddChapter()
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.body)
                    .foregroundStyle(documentTint)
            }
            .buttonStyle(.plain)
            .opacity(showsAddButton ? 1 : 0)
            .allowsHitTesting(showsAddButton)
            .animation(.easeInOut(duration: 0.12), value: showsAddButton)
            .help("Add chapter here")
        }
        .frame(width: 52, alignment: .leading)
    }

    // MARK: - Chapter Header

    @ViewBuilder
    private func chapterHeader(chapter: Chapter) -> some View {
        HStack(spacing: 8) {
            chapterChip(chapter: chapter)

            Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            Text(TimeFormatter.string(from: chapter.startTime))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)

            Rectangle()
                .fill(LinearGradient(
                    colors: [documentTint.opacity(0.5), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                ))
                .frame(height: 1)
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
        .draggable(chapter.id.uuidString) {
            Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(documentTint))
        }
        .help("Drag onto a line to move this chapter")
    }

    @ViewBuilder
    private func chapterChip(chapter: Chapter) -> some View {
        let data = chapter.imageData ?? episodeArtwork
        if let data, let image = PlatformImage(data: data) {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(documentTint.opacity(0.2))
                .frame(width: 20, height: 20)
                .overlay {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(documentTint)
                }
        }
    }
}
```

If `HierarchicalShapeStyle.primary : .secondary` fails to type-check, use `AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)`.

- [ ] **Step 4: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Views/TranscriptChapterView.swift
git commit -m "Rewrite the transcript as a reader column"
```

---

### Task 3: Follow pause and Resume following pill

**Files:**
- Modify: `ChapterPod/Views/TranscriptChapterView.swift`

**Interfaces:**
- Consumes: Task 2's `transcriptList` structure, `\.documentTint`.
- Produces: behavior only.

- [ ] **Step 1: Add follow state and environment tint**

In `TranscriptChapterView`'s properties, add:

```swift
    @Environment(\.documentTint) private var documentTint

    /// Whether the view auto-centers the current segment during playback.
    /// User scrolling pauses following; the Resume pill or a seek re-engages it.
    @State private var isFollowing = true
```

- [ ] **Step 2: Gate the auto-scroll and detect user scrolling**

In `transcriptList`, change the playback `onChange` condition from `if !showSearch,` to `if isFollowing, !showSearch,`:

```swift
            .onChange(of: currentlyPlayingIndex) { _, newIndex in
                if isFollowing, !showSearch, let index = newIndex, index < subtitles.count {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(subtitles[index].id, anchor: .center)
                    }
                }
            }
```

On the `ScrollView` (directly after its closing brace, before `.onChange(of: currentlyPlayingIndex)`), add:

```swift
            .onScrollPhaseChange { _, newPhase in
                // Only user-driven phases pause following; programmatic
                // scrolls report .animating and must not.
                if newPhase == .interacting || newPhase == .tracking {
                    isFollowing = false
                }
            }
```

- [ ] **Step 3: Re-engage on seek and add the pill**

In the row's `onTap` closure inside `transcriptList`, add re-engagement:

```swift
                            onTap: {
                                audioPlayer.seekAndPlay(to: subtitle.startTime)
                                isFollowing = true
                            },
```

Inside the `ScrollViewReader` closure, after `.safeAreaInset(edge: .top) { ... }`, add:

```swift
            .overlay(alignment: .bottom) {
                if !isFollowing, currentlyPlayingIndex != nil {
                    Button {
                        isFollowing = true
                        if let index = currentlyPlayingIndex, index < subtitles.count {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                proxy.scrollTo(subtitles[index].id, anchor: .center)
                            }
                        }
                    } label: {
                        Label("Resume following", systemImage: "arrow.down.to.line")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive())
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isFollowing)
```

- [ ] **Step 4: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Views/TranscriptChapterView.swift
git commit -m "Pause transcript following on user scroll with a resume pill"
```

---

### Task 4: Glass find bar

**Files:**
- Modify: `ChapterPod/Views/TranscriptChapterView.swift` (`searchBar` only)

**Interfaces:**
- Consumes: Task 2's structure.
- Produces: visual only.

- [ ] **Step 1: Restyle the search bar**

In `searchBar`, change the four `.buttonStyle(.bordered)` occurrences (prev/next chevrons and Done) to `.buttonStyle(.borderless)`, and replace the two trailing modifiers:

```swift
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
```

with:

```swift
        .padding(10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
```

(The field's inner `RoundedRectangle` fill stays as is.)

- [ ] **Step 2: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/TranscriptChapterView.swift
git commit -m "Float the transcript find bar on glass"
```

---

### Task 5: Full verification

**Files:** none; verification only.

- [ ] **Step 1: Run the full unit test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -5`
Expected: TEST SUCCEEDED.

- [ ] **Step 2: Build both platforms**

Run both build commands from Task 4 Step 2. Expected: BUILD SUCCEEDED twice.

- [ ] **Step 3: Hand off for manual visual review**

Checklist for the user:
- Reader column in light and dark, macOS and iOS; long transcripts scroll smoothly.
- Playback: current line brightens, others settle; view follows; scrolling away stops following and shows the pill; pill and tap-to-seek resume.
- macOS specifically: verify scroll-wheel and trackpad scrolling pause following (onScrollPhaseChange phase reporting differs by input device).
- Chapter headers show chip + title + time; dragging a header onto a line re-times the chapter.
- Command+F: matches highlighted in text, current match stronger, count/prev/next/Done work; glass bar looks right in both appearances.
- Add-chapter gutter button: hover-revealed on macOS, always visible on iOS.
