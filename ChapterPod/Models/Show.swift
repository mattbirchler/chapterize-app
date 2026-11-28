//
//  Show.swift
//  ChapterPod
//

import Foundation

/// A podcast the user works on. Replaces the old ShowProfile with feed-backed
/// metadata and a cached episode list for the Dashboard.
struct Show: Codable, Identifiable, Equatable {
    var id = UUID()
    /// iTunes collection ID, "rss:<feedURL>" for RSS-added shows, nil for
    /// migrated or manually created shows with no feed.
    var podcastId: String? = nil
    var title: String
    var artistName: String = ""
    var feedURL: String? = nil
    var artworkURL: String? = nil
    /// Downloaded artwork, resized to max 1400x1400 JPEG. Used when
    /// associating imports and as the offline artwork source.
    var artworkData: Data? = nil
    var showDescription: String? = nil
    var genre: String? = nil
    var applePodcastsURL: String? = nil
    var spotifyURL: String? = nil
    var youtubeChannelURL: String? = nil
    var castroURL: String? = nil
    /// User-chosen accent override as "#RRGGBB" sRGB hex. Nil means automatic:
    /// the UI derives its tint from the artwork as it always has.
    var accentColorHex: String? = nil
    var dateAdded = Date()
    var lastRefreshed: Date? = nil
    var sortOrder: Int = 0
    var unseenEpisodeCount: Int = 0
    var episodes: [FeedEpisode] = []

    // MARK: - Apple Podcasts rating (cached)

    /// Average star rating from the show's Apple Podcasts page, nil when the
    /// show has no Apple ID or the rating has never been fetched.
    var ratingAverage: Double? = nil
    var ratingCount: Int? = nil
    /// Stamped only on a successful fetch, so a failure retries next time
    /// rather than caching "no rating" for a day.
    var ratingFetchedAt: Date? = nil

    /// Per-storefront ratings, populated only when the user opens the
    /// breakdown: sweeping every store costs one page download each, so it is
    /// never done automatically. Cached with its own 24 hour stamp.
    var storefrontRatings: [StorefrontRating]? = nil
    var storefrontRatingsFetchedAt: Date? = nil

    var hasFeed: Bool { podcastId != nil }
    var isRSSOnly: Bool { podcastId?.hasPrefix("rss:") ?? false }
    /// Numeric iTunes ID for Overcast/Pocket Casts deep links.
    var itunesID: String? {
        guard let podcastId, !podcastId.hasPrefix("rss:") else { return nil }
        return podcastId
    }
    var sortedEpisodes: [FeedEpisode] {
        episodes.sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
    }
    var latestEpisode: FeedEpisode? { sortedEpisodes.first }
}

extension Show {
    /// True when any field that syncs to CloudKit differs. Cache fields
    /// (episodes, ratings, unseen counts, lastRefreshed) are ignored.
    static func syncedFieldsDiffer(_ a: Show, _ b: Show) -> Bool {
        if a.title != b.title || a.artistName != b.artistName { return true }
        if a.podcastId != b.podcastId || a.feedURL != b.feedURL { return true }
        if a.applePodcastsURL != b.applePodcastsURL { return true }
        if a.spotifyURL != b.spotifyURL || a.youtubeChannelURL != b.youtubeChannelURL
            || a.castroURL != b.castroURL { return true }
        if a.accentColorHex != b.accentColorHex { return true }
        if a.dateAdded != b.dateAdded || a.sortOrder != b.sortOrder { return true }
        if a.podcastId == nil, a.artworkData != b.artworkData { return true }
        return false
    }
}

/// One episode from the show's public feed (iTunes lookup + RSS, merged).
struct FeedEpisode: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Stable feed identity for non-destructive refresh.
    var guid: String? = nil
    /// iTunes track ID; 0 for RSS-only episodes Apple hasn't indexed.
    var trackId: Int = 0
    var title: String
    /// Plain description from the iTunes lookup.
    var episodeDescription: String? = nil
    /// Raw HTML show notes from the RSS feed (for notes display and copying).
    var rssDescription: String? = nil
    var releaseDate: Date? = nil
    var durationMillis: Int? = nil
    var artworkURL: String? = nil
    /// Direct audio URL (iTunes episodeUrl or the RSS enclosure).
    var episodeURL: String? = nil
    /// Podcasting 2.0 `<podcast:chapters>` JSON URL, when the feed publishes
    /// one. Preferred over reading ID3 chapters off the remote MP3.
    var chaptersURL: String? = nil

    /// Best available description text, preferring the richer RSS notes.
    var bestDescription: String? { rssDescription ?? episodeDescription }
}
