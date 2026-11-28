//
//  NowPlayingCard.swift
//  ChapterPod
//

import SwiftUI

/// Floating glass player card pinned above the bottom of the editor: transport,
/// waveform scrubber, playback speed, add-chapter, and a chapter jump menu.
/// Shares its controls with FeedPlayerCard (see PlayerComponents.swift); what
/// is unique here is the waveform and add-chapter-at-playhead.
struct NowPlayingCard: View {
    /// Set by the editor when the window is short. The stacked card then folds
    /// speed and add-chapter into the transport row and drops the artwork (the
    /// header right above already shows it), giving a row back to the chapters.
    var isCondensed = false

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var appState: AppState
    @AppStorage("chapterOffset") private var chapterOffset: Int = 0
    @Environment(\.documentTint) private var documentTint

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var cardWidth: CGFloat = 0

    private var chapters: [Chapter] {
        appState.currentEpisode?.chapters ?? []
    }

    private var useCompactLayout: Bool {
        #if os(iOS)
        return PlayerCardLayout.stacks(width: cardWidth, isCompactWidth: horizontalSizeClass == .compact)
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 8) {
            if useCompactLayout && isCondensed {
                scrubberRow
                HStack(spacing: 8) {
                    PlaybackSpeedMenu()
                    PlayerTransportCluster(chapters: chapters, isTouchLayout: true)
                    addChapterButton
                }
            } else if useCompactLayout {
                // Transport gets a row to itself so each button can take an
                // even, comfortably tappable share of the width.
                scrubberRow
                HStack(spacing: 16) {
                    artworkThumb
                    Spacer()
                    PlaybackSpeedMenu()
                    addChapterButton
                }
                PlayerTransportCluster(chapters: chapters, isTouchLayout: true)
            } else {
                HStack(spacing: 16) {
                    artworkThumb
                    PlayerTransportCluster(chapters: chapters)
                    scrubberRow
                    PlaybackSpeedMenu()
                    addChapterButton
                }
            }

            ChapterJumpMenu(chapters: chapters)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            cardWidth = newWidth
        }
    }

    // MARK: - Pieces

    private var scrubberRow: some View {
        PlayerScrubberRow(levels: appState.waveformLevels, chapters: chapters)
    }

    private var addChapterButton: some View {
        Button {
            let offsetTime = max(0, audioPlayer.currentTime - Double(chapterOffset))
            appState.pendingChapterTime = offsetTime
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
                .foregroundStyle(documentTint)
        }
        .buttonStyle(.plain)
        .help("Add chapter at current time")
    }

    @ViewBuilder
    private var artworkThumb: some View {
        if let data = appState.currentEpisode?.artwork {
            PlayerArtworkThumb(artwork: data)
                .equatable()
        }
    }
}

#Preview {
    NowPlayingCard()
        .environmentObject(AudioPlayerService())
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
        .padding()
}
