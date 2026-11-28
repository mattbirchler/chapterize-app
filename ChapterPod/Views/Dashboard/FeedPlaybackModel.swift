//
//  FeedPlaybackModel.swift
//  ChapterPod
//
//  What Shows is currently streaming. Owned by ContentView so it survives
//  switching between shows, and cleared when the user leaves for Studio: the
//  editor and the Dashboard share one AudioPlayerService, so exactly one of
//  them holds it at a time.
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class FeedPlaybackModel: ObservableObject {
    /// The episode loaded into the shared player, nil when Shows is not playing.
    @Published private(set) var episode: FeedEpisode?
    @Published private(set) var showTitle: String = ""
    /// Artwork bytes for the card and the lock screen. Starts as the show's
    /// cached art and upgrades to episode art when the feed has its own.
    @Published private(set) var artwork: Data?
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var isLoadingChapters = false

    private var chapterTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    /// True when `episode` is the episode the player is actually holding.
    func isCurrent(_ candidate: FeedEpisode) -> Bool {
        episode?.id == candidate.id
    }

    // MARK: - Transport

    /// Start `episode`, or toggle play/pause when it is already loaded.
    func playOrToggle(_ episode: FeedEpisode, from show: Show, using player: AudioPlayerService) {
        if isCurrent(episode), player.source == .feedEpisode(episode.id) {
            player.togglePlayPause()
            return
        }
        start(episode, from: show, using: player)
    }

    private func start(_ episode: FeedEpisode, from show: Show, using player: AudioPlayerService) {
        guard let urlString = episode.episodeURL, let url = URL(string: urlString) else { return }

        chapterTask?.cancel()
        artworkTask?.cancel()

        self.episode = episode
        showTitle = show.title
        artwork = show.artworkData
        chapters = []

        player.loadAudio(from: url, source: .feedEpisode(episode.id))
        player.setTrackInfo(
            title: episode.title,
            showName: show.title,
            artwork: artwork,
            releaseDate: episode.releaseDate
        )
        player.play()

        loadChapters(for: episode, player: player)
        loadEpisodeArtwork(for: episode, player: player)
    }

    /// Hand the player back. Called when Shows loses it: leaving for Studio, or
    /// the user closing the card.
    func stop(using player: AudioPlayerService) {
        chapterTask?.cancel()
        artworkTask?.cancel()
        chapterTask = nil
        artworkTask = nil

        if case .feedEpisode = player.source {
            player.stop()
        }

        episode = nil
        showTitle = ""
        artwork = nil
        chapters = []
        isLoadingChapters = false
    }

    // MARK: - Chapters

    private func loadChapters(for episode: FeedEpisode, player: AudioPlayerService) {
        isLoadingChapters = true
        chapterTask = Task { [weak self] in
            let fetched = await RemoteChapterService.chapters(for: episode)
            guard !Task.isCancelled else { return }
            guard let self, self.episode?.id == episode.id else { return }
            self.chapters = fetched
            self.isLoadingChapters = false
            if player.source == .feedEpisode(episode.id) {
                player.updateChapters(fetched)
            }
        }
    }

    // MARK: - Artwork

    private func loadEpisodeArtwork(for episode: FeedEpisode, player: AudioPlayerService) {
        guard let urlString = episode.artworkURL, let url = URL(string: urlString) else { return }
        artworkTask = Task { [weak self] in
            guard let data = try? await URLSession.shared.data(from: url).0 else { return }
            guard !Task.isCancelled else { return }
            guard let self, self.episode?.id == episode.id else { return }
            self.artwork = data
            guard player.source == .feedEpisode(episode.id) else { return }
            player.setTrackInfo(
                title: episode.title,
                showName: self.showTitle,
                artwork: data,
                releaseDate: episode.releaseDate,
                chapters: self.chapters
            )
        }
    }
}
