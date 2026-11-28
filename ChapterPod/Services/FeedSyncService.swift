//
//  FeedSyncService.swift
//  ChapterPod
//
//  Merges iTunes-lookup and RSS episode data into normalized rows and upserts
//  them into a show's cached episodes non-destructively (add/update in place;
//  delete only when a full fetch confirms an episode is gone). Ported from
//  Podcast Dashboard's EpisodeSyncService, with SwiftData replaced by value
//  types.
//

import Foundation

/// A normalized episode row produced by merging iTunes + RSS sources.
struct MergedEpisode {
    var guid: String? = nil
    var trackId: Int = 0
    var trackName: String
    var episodeDescription: String? = nil
    var rssDescription: String? = nil
    var releaseDate: Date? = nil
    var episodeURL: String? = nil
    var artworkURL: String? = nil
    var duration: Int? = nil
    var episodeNumber: Int? = nil
    var chaptersURL: String? = nil
}

enum FeedSyncService {

    nonisolated static func normalizedTitle(_ title: String) -> String {
        title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Merge

    /// Merge iTunes episodes with RSS episodes:
    /// - iTunes rows are enriched with the RSS description + guid when a title matches.
    /// - RSS-only episodes (title absent from iTunes, typically the newest ones) are
    ///   appended with `trackId == 0`.
    /// `fallbackArtworkURL` is used for RSS-only rows that carry no `<itunes:image>`.
    nonisolated static func merge(
        itunes: [EpisodeData],
        rss: [RSSFeedParser.RSSEpisode],
        fallbackArtworkURL: String? = nil
    ) -> [MergedEpisode] {
        var rssByTitle: [String: RSSFeedParser.RSSEpisode] = [:]
        for r in rss { rssByTitle[normalizedTitle(r.title)] = r }
        let itunesTitles = Set(itunes.map { normalizedTitle($0.trackName) })

        var result: [MergedEpisode] = []

        for ep in itunes {
            let match = rssByTitle[normalizedTitle(ep.trackName)]
            let enclosure = match.flatMap { $0.enclosureURL.isEmpty ? nil : $0.enclosureURL }
            result.append(MergedEpisode(
                guid: ep.guid ?? match?.guid.nonEmpty,
                trackId: ep.trackId,
                trackName: ep.trackName,
                episodeDescription: ep.episodeDescription,
                rssDescription: ep.rssDescription ?? match?.description,
                releaseDate: ep.releaseDate,
                episodeURL: ep.episodeURL ?? enclosure,
                artworkURL: ep.artworkURL,
                duration: ep.duration,
                episodeNumber: ep.episodeNumber,
                // Only RSS carries podcast:chapters; the iTunes lookup has no
                // equivalent field, so it always comes from the matched item.
                chaptersURL: match?.chaptersURL.nonEmpty
            ))
        }

        for r in rss where !itunesTitles.contains(normalizedTitle(r.title)) {
            result.append(MergedEpisode(
                guid: r.guid.nonEmpty,
                trackId: 0,
                trackName: r.title,
                episodeDescription: nil,
                rssDescription: r.description,
                releaseDate: parseRSSDate(r.pubDate),
                episodeURL: r.enclosureURL.nonEmpty,
                artworkURL: r.imageURL.nonEmpty ?? fallbackArtworkURL,
                duration: parseRSSDuration(r.duration),
                episodeNumber: nil,
                chaptersURL: r.chaptersURL.nonEmpty
            ))
        }

        return result
    }

    // MARK: - Upsert

    struct FeedUpsertResult {
        var episodes: [FeedEpisode]
        var insertedCount: Int
    }

    /// Diff merged rows against cached episodes. Identity match order:
    /// guid → non-zero trackId → normalized title; each existing episode
    /// matches at most once and keeps its `id`. Existing episodes absent from
    /// `merged` are dropped only when `fullSuccess` is true (a partial fetch
    /// must not delete anything).
    nonisolated static func upsert(
        existing: [FeedEpisode],
        merged: [MergedEpisode],
        fullSuccess: Bool
    ) -> FeedUpsertResult {
        var remaining = existing
        var episodes: [FeedEpisode] = []
        var insertedCount = 0

        for m in merged {
            if let index = matchIndex(for: m, in: remaining) {
                var episode = remaining.remove(at: index)
                episode.title = m.trackName
                // Backfill trackId once Apple indexes an RSS-only episode;
                // never clobber a real id with 0.
                if m.trackId != 0 { episode.trackId = m.trackId }
                if let g = m.guid, !g.isEmpty { episode.guid = g }
                if let description = m.episodeDescription { episode.episodeDescription = description }
                if let rss = m.rssDescription { episode.rssDescription = rss }
                if let date = m.releaseDate { episode.releaseDate = date }
                if let art = m.artworkURL { episode.artworkURL = art }
                if let duration = m.duration { episode.durationMillis = duration }
                if let url = m.episodeURL { episode.episodeURL = url }
                if let chapters = m.chaptersURL { episode.chaptersURL = chapters }
                episodes.append(episode)
            } else {
                episodes.append(FeedEpisode(
                    guid: m.guid,
                    trackId: m.trackId,
                    title: m.trackName,
                    episodeDescription: m.episodeDescription,
                    rssDescription: m.rssDescription,
                    releaseDate: m.releaseDate,
                    durationMillis: m.duration,
                    artworkURL: m.artworkURL,
                    episodeURL: m.episodeURL,
                    chaptersURL: m.chaptersURL
                ))
                insertedCount += 1
            }
        }

        if !fullSuccess {
            episodes.append(contentsOf: remaining)
        }

        return FeedUpsertResult(episodes: episodes, insertedCount: insertedCount)
    }

    nonisolated private static func matchIndex(for m: MergedEpisode, in eps: [FeedEpisode]) -> Int? {
        if let g = m.guid, !g.isEmpty,
           let i = eps.firstIndex(where: { $0.guid == g }) {
            return i
        }
        if m.trackId != 0,
           let i = eps.firstIndex(where: { $0.trackId == m.trackId }) {
            return i
        }
        let key = normalizedTitle(m.trackName)
        return eps.firstIndex(where: { normalizedTitle($0.title) == key })
    }

    // MARK: - RSS field parsing

    nonisolated static func parseRSSDate(_ dateString: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: dateString)
    }

    nonisolated static func parseRSSDuration(_ duration: String) -> Int? {
        guard !duration.isEmpty else { return nil }
        let parts = duration.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 1: return parts[0] * 1000                                     // seconds
        case 2: return (parts[0] * 60 + parts[1]) * 1000                   // mm:ss
        case 3: return (parts[0] * 3600 + parts[1] * 60 + parts[2]) * 1000 // hh:mm:ss
        default: return nil
        }
    }
}

private extension String {
    /// nil when empty/whitespace, otherwise self. Turns "" sentinels into optionals.
    nonisolated var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : self
    }
}
