//
//  ShowFeedService.swift
//  ChapterPod
//
//  Shared fetch pipeline for creating a Show from an Apple Podcasts URL/ID
//  or an RSS feed URL. Used by both the Add Show sheet and the Connect Feed
//  flow for feed-less (migrated) shows.
//

import Foundation

@MainActor
enum ShowFeedService {

    enum Source {
        case applePodcasts
        case rssFeed
    }

    /// Synthetic podcastId for shows added directly from an RSS feed.
    static func rssPodcastId(for feedURL: String) -> String { "rss:" + feedURL }

    /// Fetches feed data and returns a fully populated new Show (fresh
    /// identity; callers merge it into an existing show if needed). Throws
    /// `iTunesAPIError` for Apple lookups and any network/parse error for RSS.
    static func fetchShow(source: Source, input: String) async throws -> Show {
        switch source {
        case .applePodcasts:
            return try await fetchFromApple(input)
        case .rssFeed:
            return try await fetchFromRSS(input)
        }
    }

    /// Merges fetched feed data into an existing show, keeping its identity
    /// and user settings: id, sort order, date added, and any platform links
    /// already set.
    static func connect(fetched: Show, into existing: Show) -> Show {
        var merged = fetched
        merged.id = existing.id
        merged.sortOrder = existing.sortOrder
        merged.dateAdded = existing.dateAdded
        merged.unseenEpisodeCount = 0
        if merged.artworkData == nil { merged.artworkData = existing.artworkData }
        merged.spotifyURL = existing.spotifyURL ?? merged.spotifyURL
        merged.youtubeChannelURL = existing.youtubeChannelURL ?? merged.youtubeChannelURL
        merged.castroURL = existing.castroURL ?? merged.castroURL
        return merged
    }

    private static func fetchFromApple(_ input: String) async throws -> Show {
        let (podcastData, itunesEpisodes) = try await iTunesAPIService.shared.fetchPodcast(from: input)

        // Fetch RSS for descriptions and any episodes Apple hasn't indexed yet.
        var rssEpisodes: [RSSFeedParser.RSSEpisode] = []
        var rssSucceeded = false
        if !podcastData.feedURL.isEmpty {
            do {
                rssEpisodes = try await RSSService.shared.fetchRSSEpisodes(feedURL: podcastData.feedURL)
                rssSucceeded = true
            } catch {
                // Continue with Apple data only.
            }
        }

        let merged = FeedSyncService.merge(
            itunes: itunesEpisodes,
            rss: rssEpisodes,
            fallbackArtworkURL: podcastData.artworkURL
        )
        let result = FeedSyncService.upsert(existing: [], merged: merged, fullSuccess: rssSucceeded)

        var show = Show(title: podcastData.title)
        show.podcastId = podcastData.podcastId
        show.artistName = podcastData.artistName
        show.feedURL = podcastData.feedURL.isEmpty ? nil : podcastData.feedURL
        show.artworkURL = podcastData.artworkURL
        show.genre = podcastData.genre
        show.applePodcastsURL = podcastData.applePodcastsURL
        show.showDescription = podcastData.podcastDescription
        show.lastRefreshed = Date()
        show.episodes = result.episodes

        if let artworkURL = show.artworkURL {
            show.artworkData = await ShowRefreshService.downloadArtwork(from: artworkURL)
        }
        return show
    }

    private static func fetchFromRSS(_ feedURL: String) async throws -> Show {
        let (channel, rssEpisodes) = try await RSSService.shared.fetchFeed(feedURL: feedURL)
        let merged = FeedSyncService.merge(
            itunes: [],
            rss: rssEpisodes,
            fallbackArtworkURL: channel.imageURL.isEmpty ? nil : channel.imageURL
        )
        let result = FeedSyncService.upsert(existing: [], merged: merged, fullSuccess: true)

        var show = Show(title: channel.title.isEmpty ? feedURL : channel.title)
        show.podcastId = rssPodcastId(for: feedURL)
        show.artistName = channel.author
        show.feedURL = feedURL
        show.artworkURL = channel.imageURL.isEmpty ? nil : channel.imageURL
        show.showDescription = channel.description.isEmpty ? nil : channel.description
        show.lastRefreshed = Date()
        show.episodes = result.episodes

        if let artworkURL = show.artworkURL {
            show.artworkData = await ShowRefreshService.downloadArtwork(from: artworkURL)
        }
        return show
    }
}
