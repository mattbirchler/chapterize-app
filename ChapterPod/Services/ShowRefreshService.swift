//
//  ShowRefreshService.swift
//  ChapterPod
//
//  Non-destructive refresh of a single show's feed data: iTunes + RSS for
//  Apple-added shows, RSS-only for feed-added ones, no-op for feed-less
//  (migrated) shows. Mirrors Podcast Dashboard's PodcastRefreshService with
//  the SwiftData apply step replaced by FeedSyncService.upsert.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ShowRefreshOutcome {
    var show: Show
    var insertedCount: Int = 0
    var feedUnreachable: Bool = false
    /// A total failure (iTunes lookup) that should surface an error to the user.
    var fatalError: String? = nil
}

@MainActor
enum ShowRefreshService {

    static func refresh(_ show: Show) async -> ShowRefreshOutcome {
        guard let podcastId = show.podcastId else {
            return ShowRefreshOutcome(show: show)
        }
        if podcastId.hasPrefix("rss:") {
            return await refreshFeedOnly(show)
        }
        return await refreshApple(show, podcastId: podcastId)
    }

    private static func refreshApple(_ show: Show, podcastId: String) async -> ShowRefreshOutcome {
        let podcastData: PodcastData
        let itunesEpisodes: [EpisodeData]
        do {
            (podcastData, itunesEpisodes) = try await iTunesAPIService.shared.fetchPodcastById(podcastId)
        } catch {
            return ShowRefreshOutcome(show: show, fatalError: error.localizedDescription)
        }

        let feedURL = podcastData.feedURL.isEmpty ? (show.feedURL ?? "") : podcastData.feedURL
        var rssEpisodes: [RSSFeedParser.RSSEpisode] = []
        var rssSucceeded = false
        if !feedURL.isEmpty {
            do {
                rssEpisodes = try await RSSService.shared.fetchRSSEpisodes(feedURL: feedURL)
                rssSucceeded = true
            } catch {
                // RSS failure keeps Apple data; surfaced via feedUnreachable below.
            }
        }

        let merged = FeedSyncService.merge(
            itunes: itunesEpisodes,
            rss: rssEpisodes,
            fallbackArtworkURL: podcastData.artworkURL
        )

        var updated = show
        let previousArtworkURL = updated.artworkURL
        updated.title = podcastData.title
        updated.artistName = podcastData.artistName
        updated.feedURL = podcastData.feedURL.isEmpty ? updated.feedURL : podcastData.feedURL
        updated.artworkURL = podcastData.artworkURL
        updated.genre = podcastData.genre
        updated.applePodcastsURL = podcastData.applePodcastsURL ?? updated.applePodcastsURL
        if let description = podcastData.podcastDescription {
            updated.showDescription = description
        }

        let result = FeedSyncService.upsert(existing: updated.episodes, merged: merged, fullSuccess: rssSucceeded)
        updated.episodes = result.episodes
        updated.lastRefreshed = Date()

        await refreshArtworkIfNeeded(&updated, previousArtworkURL: previousArtworkURL)

        return ShowRefreshOutcome(
            show: updated,
            insertedCount: result.insertedCount,
            feedUnreachable: !feedURL.isEmpty && !rssSucceeded
        )
    }

    private static func refreshFeedOnly(_ show: Show) async -> ShowRefreshOutcome {
        guard let feedURL = show.feedURL, !feedURL.isEmpty else {
            return ShowRefreshOutcome(show: show)
        }
        do {
            let (channel, rssEpisodes) = try await RSSService.shared.fetchFeed(feedURL: feedURL)
            let merged = FeedSyncService.merge(
                itunes: [],
                rss: rssEpisodes,
                fallbackArtworkURL: channel.imageURL.isEmpty ? nil : channel.imageURL
            )

            var updated = show
            let previousArtworkURL = updated.artworkURL
            if !channel.title.isEmpty { updated.title = channel.title }
            if !channel.author.isEmpty { updated.artistName = channel.author }
            if !channel.imageURL.isEmpty { updated.artworkURL = channel.imageURL }
            if !channel.description.isEmpty { updated.showDescription = channel.description }

            let result = FeedSyncService.upsert(existing: updated.episodes, merged: merged, fullSuccess: true)
            updated.episodes = result.episodes
            updated.lastRefreshed = Date()

            await refreshArtworkIfNeeded(&updated, previousArtworkURL: previousArtworkURL)

            return ShowRefreshOutcome(show: updated, insertedCount: result.insertedCount)
        } catch {
            return ShowRefreshOutcome(show: show, feedUnreachable: true)
        }
    }

    private static func refreshArtworkIfNeeded(_ show: inout Show, previousArtworkURL: String?) async {
        guard let artworkURL = show.artworkURL, !artworkURL.isEmpty,
              show.artworkData == nil || artworkURL != previousArtworkURL else { return }
        if let data = await downloadArtwork(from: artworkURL) {
            show.artworkData = data
        }
    }

    // MARK: - Artwork

    /// Downloads artwork and resizes it to max 1400x1400 JPEG (matching the
    /// episode art pipeline). The decode/encode is CPU-bound, so it runs on
    /// the concurrent pool, not the main actor.
    @concurrent
    nonisolated static func downloadArtwork(from urlString: String) async -> Data? {
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return resizeToJPEG(data, maxPixelSize: 1400)
    }

    nonisolated private static func resizeToJPEG(_ data: Data, maxPixelSize: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
