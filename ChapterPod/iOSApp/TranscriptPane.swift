//
//  TranscriptPane.swift
//  ChapterPod
//
//  The transcript, grouped under the chapters it belongs to. Tap a line to
//  play from it; swipe it (or touch and hold) to start a chapter there.
//  The playing line is tinted and kept in view until you scroll away.
//

#if os(iOS)
import Combine
import SwiftUI

struct TranscriptPane: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    let onAddChapter: (TimeInterval) -> Void
    let onGenerate: () -> Void
    let onImport: () -> Void
    let onExportClip: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @State private var currentIndex: Int?
    @State private var isFollowing = true
    @State private var showingSearch = false
    @State private var searchText = ""
    @State private var matchIndex = 0
    @FocusState private var searchFocused: Bool

    private var subtitles: [Subtitle] { document.generatedSubtitles }
    private var isThisDocumentLoaded: Bool { audioPlayer.source == .document(document.id) }

    private var isTranscribing: Bool {
        if case .transcribing = document.transcriptionState { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if subtitles.isEmpty {
                emptyState
            } else {
                header
                Divider()
                transcriptList
            }
        }
    }

    // MARK: - Header and search

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text("\(subtitles.count) lines")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onExportClip()
                } label: {
                    Label("Clip", systemImage: "film")
                }
                .disabled(document.isConverting || document.isAwaitingRemoteAudio)
                Button {
                    showingSearch.toggle()
                    searchFocused = showingSearch
                    if !showingSearch { searchText = "" }
                } label: {
                    Label("Find", systemImage: showingSearch ? "xmark.circle" : "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            if showingSearch {
                HStack(spacing: 8) {
                    TextField("Find in transcript", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { step(1) }
                    Text(matches.isEmpty ? (searchText.isEmpty ? "" : "None") : "\(matchIndex + 1) of \(matches.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button { step(-1) } label: { Image(systemName: "chevron.up") }
                        .disabled(matches.isEmpty)
                        .accessibilityLabel("Previous match")
                    Button { step(1) } label: { Image(systemName: "chevron.down") }
                        .disabled(matches.isEmpty)
                        .accessibilityLabel("Next match")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var matches: [Int] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return subtitles.indices.filter { subtitles[$0].text.localizedCaseInsensitiveContains(query) }
    }

    @State private var scrollTarget: UUID?

    private func step(_ delta: Int) {
        let matches = self.matches
        guard !matches.isEmpty else { return }
        matchIndex = (matchIndex + delta + matches.count) % matches.count
        isFollowing = false
        scrollTarget = subtitles[matches[matchIndex]].id
    }

    // MARK: - List

    private var transcriptList: some View {
        let mapping = TranscriptChapterView.chapterMapping(for: document.episode?.chapters ?? [], subtitles: subtitles)
        let matchSet = Set(matches)
        let focusedMatch = matches.indices.contains(matchIndex) ? matches[matchIndex] : nil
        return ScrollViewReader { proxy in
            List {
                ForEach(Array(subtitles.enumerated()), id: \.element.id) { index, subtitle in
                    TranscriptLine(
                        subtitle: subtitle,
                        chapters: mapping[subtitle.id] ?? [],
                        isCurrent: index == currentIndex,
                        isMatch: matchSet.contains(index),
                        isFocusedMatch: index == focusedMatch
                    )
                    .equatable()
                    .contentShape(Rectangle())
                    .onTapGesture { play(from: subtitle.startTime) }
                    .modifier(ChapterDropTarget { chapterID in
                        editor.setStart(chapterID, subtitle.startTime)
                    })
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Chapter", systemImage: "plus") { onAddChapter(subtitle.startTime) }
                            .tint(.accentColor)
                    }
                    .contextMenu {
                        Button("Add Chapter Here", systemImage: "plus") { onAddChapter(subtitle.startTime) }
                        Button("Play from Here", systemImage: "play") { play(from: subtitle.startTime) }
                        Button("Copy Line", systemImage: "doc.on.doc") { UIPasteboard.general.string = subtitle.text }
                    }
                    .accessibilityAction(named: "Add chapter here") { onAddChapter(subtitle.startTime) }
                    .id(subtitle.id)
                }
            }
            .listStyle(.plain)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { isFollowing = false }
            }
            .overlay(alignment: .bottom) {
                if !isFollowing && audioPlayer.isPlaying && isThisDocumentLoaded {
                    Button {
                        isFollowing = true
                        if let index = currentIndex { withAnimation { proxy.scrollTo(subtitles[index].id, anchor: .center) } }
                    } label: {
                        Label("Follow Playback", systemImage: "arrow.down.to.line")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.bottom, 10)
                }
            }
            .onChange(of: scrollTarget) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
                scrollTarget = nil
            }
            .onChange(of: currentIndex) { _, index in
                guard isFollowing, audioPlayer.isPlaying, let index, subtitles.indices.contains(index) else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(subtitles[index].id, anchor: .center) }
            }
            .onChange(of: searchText) { _, _ in
                matchIndex = 0
                if let first = matches.first {
                    isFollowing = false
                    withAnimation { proxy.scrollTo(subtitles[first].id, anchor: .center) }
                }
            }
            .onAppear {
                updateCurrent(audioPlayer.currentTime)
                if let index = currentIndex { proxy.scrollTo(subtitles[index].id, anchor: .center) }
            }
        }
        .onReceive(audioPlayer.clock.$time) { time in
            updateCurrent(time)
        }
    }

    private func updateCurrent(_ time: TimeInterval) {
        guard isThisDocumentLoaded, !subtitles.isEmpty else {
            if currentIndex != nil { currentIndex = nil }
            return
        }
        // Binary search for the last line that has started.
        var low = 0, high = subtitles.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if subtitles[mid].startTime <= time + 0.05 { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        if found != currentIndex { currentIndex = found }
    }

    private func play(from time: TimeInterval) {
        guard let url = document.episode?.sourceURL else { return }
        audioPlayer.loadIfNeeded(from: url, source: .document(document.id))
        audioPlayer.seekAndPlay(to: time)
        isFollowing = true
    }

    // MARK: - Empty state

    @ViewBuilder
    private var emptyState: some View {
        if isTranscribing {
            VStack(spacing: 14) {
                ProgressView(value: document.transcriptionProgress)
                    .frame(maxWidth: 260)
                Text("Transcribing on this device\u{2026} \(Int(document.transcriptionProgress * 100))%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) { document.cancelTranscription() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else {
            ContentUnavailableView {
                Label("No Transcript", systemImage: "captions.bubble")
            } description: {
                Text("A transcript lets you find a moment by reading, start chapters from any line, and generate chapters with AI. It is made on this device and takes a few minutes.")
            } actions: {
                Button("Generate Transcript", action: onGenerate)
                    .buttonStyle(.borderedProminent)
                    .disabled(document.isConverting || document.isAwaitingRemoteAudio)
                Button("Import SRT or VTT\u{2026}", action: onImport)
            }
        }
    }
}

/// Lets a dragged chapter header land on a transcript line, which becomes
/// the chapter's new start. A rule across the top shows where it will go.
private struct ChapterDropTarget: ViewModifier {
    let onDrop: (UUID) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if isTargeted {
                    Capsule().fill(Color.accentColor).frame(height: 3)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                onDrop(id)
                return true
            } isTargeted: { isTargeted = $0 }
    }
}

/// One transcript line, with a header above it for any chapter that starts
/// on it.
struct TranscriptLine: View, Equatable {
    let subtitle: Subtitle
    let chapters: [Chapter]
    let isCurrent: Bool
    let isMatch: Bool
    let isFocusedMatch: Bool

    static func == (lhs: TranscriptLine, rhs: TranscriptLine) -> Bool {
        lhs.subtitle.id == rhs.subtitle.id && lhs.subtitle.text == rhs.subtitle.text
            && lhs.chapters.map(\.id) == rhs.chapters.map(\.id) && lhs.chapters.map(\.title) == rhs.chapters.map(\.title)
            && lhs.isCurrent == rhs.isCurrent && lhs.isMatch == rhs.isMatch && lhs.isFocusedMatch == rhs.isFocusedMatch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(chapters) { chapter in
                HStack(spacing: 8) {
                    Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(MacTime.format(chapter.startTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1)
                }
                .padding(.top, 10)
                .contentShape(Rectangle())
                // Touch and hold, then drag to another line to move the chapter.
                .draggable(chapter.id.uuidString) {
                    Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                .accessibilityAddTraits(.isHeader)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(TimeFormatter.string(from: subtitle.startTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
                Text(subtitle.text)
                    .font(.body)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.85)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var background: Color {
        if isFocusedMatch { return Color.orange.opacity(0.35) }
        if isMatch { return Color.orange.opacity(0.15) }
        if isCurrent { return Color.accentColor.opacity(0.14) }
        return .clear
    }
}
#endif
