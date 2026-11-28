//
//  FeedPlayerCard.swift
//  ChapterPod
//
//  The Studio player card, minus the parts that only make sense with a file
//  you are editing. Streamed episodes have no waveform (that needs a local
//  decode) and nothing to add a chapter to, so this card carries transport,
//  a progress scrubber with chapter markers, speed, and a chapter jump menu.
//

import SwiftUI

struct FeedPlayerCard: View {
    @ObservedObject var playback: FeedPlaybackModel
    @EnvironmentObject private var audioPlayer: AudioPlayerService

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var cardWidth: CGFloat = 0

    private var useCompactLayout: Bool {
        #if os(iOS)
        return PlayerCardLayout.stacks(width: cardWidth, isCompactWidth: horizontalSizeClass == .compact)
        #else
        return false
        #endif
    }

    var body: some View {
        if let episode = playback.episode {
            VStack(spacing: 8) {
                if useCompactLayout {
                    // Speed and close ride along with the title so transport
                    // gets a full-width row of comfortably sized targets.
                    titleRow(episode: episode)
                    scrubberRow
                    // Space is safe to claim here: Studio and Shows never have
                    // a card mounted at the same time.
                    PlayerTransportCluster(chapters: playback.chapters, isTouchLayout: true)
                } else {
                    HStack(spacing: 16) {
                        artworkThumb
                        PlayerTransportCluster(chapters: playback.chapters)
                        VStack(alignment: .leading, spacing: 2) {
                            titleRow(episode: episode)
                            scrubberRow
                        }
                        PlaybackSpeedMenu()
                        closeButton
                    }
                }

                chapterStatus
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
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Pieces

    private func titleRow(episode: FeedEpisode) -> some View {
        HStack(spacing: 6) {
            if useCompactLayout {
                artworkThumb
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(episode.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if !playback.showTitle.isEmpty {
                    Text(playback.showTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)

            if useCompactLayout {
                PlaybackSpeedMenu()
                closeButton
            }
        }
    }

    private var scrubberRow: some View {
        PlayerScrubberRow(levels: nil, chapters: playback.chapters)
    }

    @ViewBuilder
    private var artworkThumb: some View {
        if let data = playback.artwork {
            PlayerArtworkThumb(artwork: data)
                .equatable()
        }
    }

    private var closeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                playback.stop(using: audioPlayer)
            }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Stop playback")
    }

    /// The chapter menu when we found chapters, a quiet note while we are
    /// looking, and nothing at all when the episode simply has none.
    @ViewBuilder
    private var chapterStatus: some View {
        if !playback.chapters.isEmpty {
            ChapterJumpMenu(chapters: playback.chapters)
        } else if playback.isLoadingChapters {
            Text("Looking for chapters")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
