//
//  TranscriptChapterView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/13/26.
//

import SwiftUI

/// A view that displays the podcast transcript and allows adding chapters from subtitle timestamps
struct TranscriptChapterView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService

    /// Whether the view auto-centers the current segment during playback.
    /// User scrolling pauses following; the Resume pill or a seek re-engages it.
    @State private var isFollowing = true

    @State private var currentlyPlayingIndex: Int?
    /// subtitle id -> every chapter that belongs on that line. An array, not a
    /// single chapter: two chapters can easily land between the same pair of
    /// subtitle boundaries (a segment is only a few seconds long), and keying
    /// one chapter per subtitle silently dropped all but the last one, so a
    /// chapter the user had just added or re-timed vanished from the transcript
    /// the moment the edit saved.
    @State private var chapterMapping: [UUID: [Chapter]] = [:]

    @State private var showClipExport = false

    // Search state
    @State private var showSearch = false
    @State private var searchText = ""
    @State private var searchResultIndices: [Int] = []
    @State private var currentSearchResultIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        Group {
            if appState.generatedSubtitles.isEmpty {
                emptyState
            } else {
                transcriptList
            }
        }
        .sheet(isPresented: $showClipExport) {
            TranscriptClipExportView(allSubtitles: appState.generatedSubtitles)
                .environmentObject(appState)
        }
        .onAppear {
            rebuildChapterMapping()
            updateCurrentSubtitle()
        }
        .onChange(of: appState.currentEpisode?.chapters) { _, _ in
            rebuildChapterMapping()
        }
        // The clock, not the player: this view's body must not rebuild on
        // every tick, only when the playing line actually changes.
        .onReceive(audioPlayer.clock.$time) { _ in
            updateCurrentSubtitle()
        }
        .onChange(of: searchText) { _, _ in
            performSearch()
        }
        .keyboardShortcut("f", modifiers: .command)
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "text.quote")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)

            Text("No Transcript Available")
                .font(.headline)
                .foregroundStyle(.secondary)

            if #available(iOS 26.0, macOS 26.0, *) {
                Text("Generate a transcript using the subtitle button in the toolbar to enable chapter marking from text.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            } else {
                Text("Transcript generation requires iOS 26 or macOS 26.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Transcript List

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
                            chaptersAtTimestamp: chapterMapping[subtitle.id] ?? [],
                            onTap: {
                                audioPlayer.seekAndPlay(to: subtitle.startTime)
                                isFollowing = true
                            },
                            onAddChapter: {
                                appState.pendingChapterTime = subtitle.startTime
                            },
                            onChapterDropped: { chapterId in
                                moveChapter(chapterId, toSubtitle: subtitle)
                            }
                        )
                        .equatable()
                        .id(subtitle.id)
                    }
                }
                .frame(maxWidth: Self.readerMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .onScrollPhaseChange { _, newPhase in
                // Only user-driven phases pause following; programmatic
                // scrolls report .animating and must not.
                if audioPlayer.isPlaying, (newPhase == .interacting || newPhase == .tracking) {
                    isFollowing = false
                }
            }
            .onChange(of: currentlyPlayingIndex) { _, newIndex in
                if isFollowing, !showSearch, let index = newIndex, index < subtitles.count {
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
            .overlay(alignment: .bottom) {
                if !isFollowing, !showSearch, currentlyPlayingIndex != nil {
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

    // MARK: - Header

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
            .disabled(appState.generatedSubtitles.isEmpty || appState.isConverting || appState.isAwaitingRemoteAudio)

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

    // MARK: - Search Bar

    @ViewBuilder
    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search transcript...", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                    .onSubmit {
                        goToNextSearchResult()
                    }

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.1))
            )

            if !searchResultIndices.isEmpty {
                Text("\(currentSearchResultIndex + 1)/\(searchResultIndices.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button {
                    goToPreviousSearchResult()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(searchResultIndices.isEmpty)

                Button {
                    goToNextSearchResult()
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(searchResultIndices.isEmpty)
            }

            Button {
                toggleSearch()
            } label: {
                Text("Done")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: - Search Helpers

    private func toggleSearch() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showSearch.toggle()
        }
        if showSearch {
            isSearchFocused = true
        } else {
            searchText = ""
            searchResultIndices = []
            currentSearchResultIndex = 0
        }
    }

    private func performSearch() {
        let subtitles = appState.generatedSubtitles

        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searchResultIndices = []
            currentSearchResultIndex = 0
            return
        }

        searchResultIndices = subtitles.enumerated().compactMap { index, subtitle in
            TranscriptSearch.matchRanges(in: subtitle.text, query: searchText).isEmpty ? nil : index
        }
        currentSearchResultIndex = 0
    }

    private func goToNextSearchResult() {
        guard !searchResultIndices.isEmpty else { return }
        currentSearchResultIndex = (currentSearchResultIndex + 1) % searchResultIndices.count
    }

    private func goToPreviousSearchResult() {
        guard !searchResultIndices.isEmpty else { return }
        currentSearchResultIndex = (currentSearchResultIndex - 1 + searchResultIndices.count) % searchResultIndices.count
    }

    private func scrollToCurrentSearchResult(proxy: ScrollViewProxy, subtitles: [Subtitle]) {
        guard !searchResultIndices.isEmpty,
              currentSearchResultIndex < searchResultIndices.count else { return }

        let subtitleIndex = searchResultIndices[currentSearchResultIndex]
        guard subtitleIndex < subtitles.count else { return }

        withAnimation(.easeInOut(duration: 0.3)) {
            proxy.scrollTo(subtitles[subtitleIndex].id, anchor: .center)
        }
    }

    // MARK: - Helpers

    /// Pre-compute which subtitle should show each chapter marker
    /// This runs once when chapters change, not on every render
    private func rebuildChapterMapping() {
        chapterMapping = Self.chapterMapping(
            for: appState.currentEpisode?.chapters ?? [],
            subtitles: appState.generatedSubtitles
        )
    }

    /// Which chapters belong on each subtitle line. Pure, so the collision
    /// behaviour is testable without a view.
    ///
    /// Every chapter that resolves to a line is kept. A chapter used to be
    /// stored one-per-subtitle, which meant two chapters inside the same
    /// segment gap overwrote each other and one of them simply stopped being
    /// drawn: the chapter was still in the episode, but the transcript said
    /// otherwise, which reads as "my chapter disappeared when it saved".
    static func chapterMapping(for chapters: [Chapter], subtitles: [Subtitle]) -> [UUID: [Chapter]] {
        guard !subtitles.isEmpty else { return [:] }

        var mapping: [UUID: [Chapter]] = [:]
        for chapter in chapters.sortedByStartTime() {
            // The first subtitle that starts at or after the chapter time. A
            // chapter past the end of the transcript has no line to sit on.
            guard let index = subtitles.firstIndex(where: { $0.startTime >= chapter.startTime }) else { continue }
            mapping[subtitles[index].id, default: []].append(chapter)
        }
        return mapping
    }

    /// Move a chapter to align with a specific subtitle's start time
    private func moveChapter(_ chapterId: UUID, toSubtitle subtitle: Subtitle) {
        guard var episode = appState.currentEpisode,
              let chapterIndex = episode.chapters.firstIndex(where: { $0.id == chapterId })
        else { return }

        var chapter = episode.chapters[chapterIndex]
        chapter.startTime = subtitle.startTime
        appState.updateChapter(chapter)
    }

    /// Update the currently playing subtitle using binary search
    /// Always highlights a subtitle so the user knows their position in the transcript
    private func updateCurrentSubtitle() {
        let currentTime = audioPlayer.currentTime
        let subtitles = appState.generatedSubtitles

        guard !subtitles.isEmpty else {
            currentlyPlayingIndex = nil
            return
        }

        // Binary search to find the last subtitle that has started (startTime <= currentTime)
        var low = 0
        var high = subtitles.count - 1
        var foundIndex: Int? = nil

        // If we're before the first subtitle, highlight nothing
        if currentTime < subtitles[0].startTime {
            if currentlyPlayingIndex != nil {
                currentlyPlayingIndex = nil
            }
            return
        }

        // Binary search for the last subtitle where startTime <= currentTime
        while low <= high {
            let mid = (low + high) / 2
            let subtitle = subtitles[mid]

            if subtitle.startTime <= currentTime {
                foundIndex = mid
                low = mid + 1  // Look for a later subtitle that also started
            } else {
                high = mid - 1
            }
        }

        if foundIndex != currentlyPlayingIndex {
            currentlyPlayingIndex = foundIndex
        }
    }
}

// MARK: - Transcript Row View

struct TranscriptRowView: View, Equatable {
    let subtitle: Subtitle
    let episodeArtwork: Data?
    let isCurrentlyPlaying: Bool
    let isCurrentSearchResult: Bool
    let searchText: String
    /// Usually none or one, but a short segment can hold several: all of them
    /// are drawn rather than only the last one wins.
    let chaptersAtTimestamp: [Chapter]
    let onTap: () -> Void
    let onAddChapter: () -> Void
    let onChapterDropped: (UUID) -> Void

    @Environment(\.documentTint) private var documentTint
    @State private var isTargeted = false
    @State private var isHovering = false

    static func == (lhs: TranscriptRowView, rhs: TranscriptRowView) -> Bool {
        lhs.subtitle.id == rhs.subtitle.id &&
        lhs.episodeArtwork == rhs.episodeArtwork &&
        lhs.isCurrentlyPlaying == rhs.isCurrentlyPlaying &&
        lhs.isCurrentSearchResult == rhs.isCurrentSearchResult &&
        lhs.searchText == rhs.searchText &&
        lhs.chaptersAtTimestamp == rhs.chaptersAtTimestamp
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chaptersAtTimestamp) { chapter in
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

    /// Trailing-aligned so the gutter contents share one right edge against
    /// the text margin, whatever the timestamp's width. On macOS, hovering
    /// swaps the add button into the timestamp's slot so it is always exactly
    /// where the eye already is; iOS has no hover, so the button stacks below
    /// the timestamp instead.
    private var gutter: some View {
        #if os(macOS)
        ZStack(alignment: .topTrailing) {
            timestampLabel
                .opacity(isHovering ? 0 : 1)
            addChapterButton(hitHeight: 18)
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
        }
        .animation(.easeInOut(duration: 0.12), value: isHovering)
        .frame(width: 52, alignment: .trailing)
        #else
        VStack(alignment: .trailing, spacing: 4) {
            timestampLabel
            addChapterButton(hitHeight: 32)
        }
        .frame(width: 52, alignment: .trailing)
        #endif
    }

    private var timestampLabel: some View {
        Text(TimeFormatter.string(from: subtitle.startTime))
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(isCurrentlyPlaying ? AnyShapeStyle(documentTint) : AnyShapeStyle(.tertiary))
    }

    private func addChapterButton(hitHeight: CGFloat) -> some View {
        Button {
            onAddChapter()
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.body)
                .foregroundStyle(documentTint)
                .frame(width: 36, height: hitHeight, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add chapter here")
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

// MARK: - Previews

#Preview("With Transcript") {
    TranscriptChapterView()
        .environmentObject({
            let state = AppState()
            state.currentEpisode = Episode(
                title: "Test Episode",
                chapters: [
                    Chapter(startTime: 0, title: "Introduction"),
                    Chapter(startTime: 120, title: "Main Topic")
                ]
            )
            return state
        }())
        .environmentObject(AudioPlayerService())
}

#Preview("Empty State") {
    TranscriptChapterView()
        .environmentObject(AppState())
        .environmentObject(AudioPlayerService())
}
