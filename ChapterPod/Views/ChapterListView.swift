//
//  ChapterListView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI

struct ChapterListView: View {
    @EnvironmentObject private var appState: AppState

    // Deliberately not @EnvironmentObject: the list only sends seek commands
    // to the player, and observing it would re-run this whole body (and every
    // visible row) on each 10Hz playback tick.
    @Environment(\.audioPlayerService) private var audioPlayer

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var editingChapter: Chapter?
    @State private var listWidth: CGFloat = 0

    /// The inline-editable row (artwork, play, time, title, link, delete)
    /// truncates its title below about this width.
    private static let inlineRowMinWidth: CGFloat = 400

    /// iPhone gets dense read-only rows with an edit sheet; wide layouts keep
    /// the inline-editable rows. "Wide" is the list's own width, not only the
    /// size class: half of a side-by-side editor, or a split view column on
    /// iPhone Duo's inner display, is regular width and still phone sized.
    private var useCompactRows: Bool {
        #if os(iOS)
        if horizontalSizeClass == .compact { return true }
        return listWidth > 0 && listWidth < Self.inlineRowMinWidth
        #else
        return false
        #endif
    }

    var body: some View {
        if let episode = appState.currentEpisode {
            if episode.chapters.isEmpty {
                emptyState
            } else {
                chapterList(for: episode)
            }
        }
    }

    private func chapterList(for episode: Episode) -> some View {
        List {
            ForEach(episode.chapters) { chapter in
                if useCompactRows {
                    CompactChapterRow(
                        chapter: chapter,
                        onSeek: { time in
                            audioPlayer?.seekAndPlay(to: time)
                        },
                        onEdit: {
                            editingChapter = chapter
                        }
                    )
                } else {
                    ChapterRowView(
                        chapter: chapter,
                        onEdit: { edit in
                            appState.updateChapter(id: chapter.id, edit)
                        },
                        onDelete: {
                            appState.deleteChapter(chapter)
                        },
                        onImageDrop: { imageData in
                            appState.setChapterImage(chapter, imageData: imageData)
                        },
                        onSeek: { time in
                            audioPlayer?.seekAndPlay(to: time)
                        }
                    )
                }
            }
            .onDelete { offsets in
                appState.deleteChapters(at: offsets)
            }
        }
        .listStyle(.plain)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            listWidth = newWidth
        }
        .sheet(item: $editingChapter) { chapter in
            ChapterEditSheet(chapter: chapter)
                .environmentObject(appState)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()

            Image(systemName: "list.bullet.indent")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text("No Chapters")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            Text("Add a chapter manually below, paste chapters from text, or add one from a transcript.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview {
    ChapterListView()
        .environmentObject({
            let state = AppState()
            state.currentEpisode = Episode(
                title: "Test Episode",
                chapters: [
                    Chapter(startTime: 0, title: "#NewYearNewUs"),
                    Chapter(startTime: 125, title: "New feedback form"),
                    Chapter(startTime: 212, title: "A brief statement about booties"),
                    Chapter(startTime: 348, title: "The 2026 predictions episode!"),
                    Chapter(startTime: 452, title: "2025 Pro")
                ]
            )
            return state
        }())
        .environment(\.audioPlayerService, AudioPlayerService())
}
