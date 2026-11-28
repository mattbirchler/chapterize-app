//
//  FeedSyncServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct FeedSyncServiceTests {

    private func rssEpisode(
        title: String,
        description: String = "",
        guid: String = "",
        pubDate: String = "",
        enclosureURL: String = "",
        duration: String = "",
        imageURL: String = "",
        chaptersURL: String = ""
    ) -> RSSFeedParser.RSSEpisode {
        RSSFeedParser.RSSEpisode(
            title: title,
            description: description,
            guid: guid,
            pubDate: pubDate,
            enclosureURL: enclosureURL,
            duration: duration,
            imageURL: imageURL,
            chaptersURL: chaptersURL
        )
    }

    private func itunesEpisode(trackId: Int, title: String, description: String? = nil) -> EpisodeData {
        EpisodeData(
            trackId: trackId,
            trackName: title,
            episodeDescription: description,
            releaseDate: nil,
            episodeURL: nil,
            artworkURL: nil,
            duration: nil,
            episodeNumber: nil,
            guid: nil
        )
    }

    // MARK: - merge

    @Test func mergeEnrichesITunesRowWithRSSData() {
        let merged = FeedSyncService.merge(
            itunes: [itunesEpisode(trackId: 42, title: "Hello World", description: "apple notes")],
            rss: [rssEpisode(title: "Hello World", description: "rss notes", guid: "g-1")],
            fallbackArtworkURL: nil
        )
        #expect(merged.count == 1)
        #expect(merged[0].guid == "g-1")
        #expect(merged[0].rssDescription == "rss notes")
        #expect(merged[0].trackId == 42)
    }

    @Test func mergeAppendsRSSOnlyEpisodesWithFallbackArtwork() {
        let merged = FeedSyncService.merge(
            itunes: [itunesEpisode(trackId: 42, title: "Old Episode")],
            rss: [
                rssEpisode(title: "Old Episode"),
                rssEpisode(title: "Brand New", pubDate: "Tue, 14 Jul 2026 10:00:00 +0000", duration: "45:00")
            ],
            fallbackArtworkURL: "https://example.com/show.jpg"
        )
        #expect(merged.count == 2)
        let new = merged[1]
        #expect(new.trackId == 0)
        #expect(new.trackName == "Brand New")
        #expect(new.artworkURL == "https://example.com/show.jpg")
        #expect(new.releaseDate != nil)
        #expect(new.duration == 2_700_000)
    }

    @Test func parsesRSSDurations() {
        #expect(FeedSyncService.parseRSSDuration("1:02:03") == 3_723_000)
        #expect(FeedSyncService.parseRSSDuration("45:00") == 2_700_000)
        #expect(FeedSyncService.parseRSSDuration("90") == 90_000)
        #expect(FeedSyncService.parseRSSDuration("") == nil)
    }

    // MARK: - upsert

    @Test func upsertPreservesExistingIDOnGuidMatch() {
        let existing = [FeedEpisode(guid: "g-1", title: "Old Title")]
        let merged = [MergedEpisode(guid: "g-1", trackId: 7, trackName: "New Title")]
        let result = FeedSyncService.upsert(existing: existing, merged: merged, fullSuccess: true)
        #expect(result.episodes.count == 1)
        #expect(result.episodes[0].id == existing[0].id)
        #expect(result.episodes[0].title == "New Title")
        #expect(result.episodes[0].trackId == 7)
        #expect(result.insertedCount == 0)
    }

    @Test func upsertCountsInsertsAndRespectsFullSuccess() {
        let existing = [FeedEpisode(guid: "gone", title: "Removed From Feed")]
        let merged = [MergedEpisode(guid: "new", trackId: 0, trackName: "Fresh")]

        let partial = FeedSyncService.upsert(existing: existing, merged: merged, fullSuccess: false)
        #expect(partial.insertedCount == 1)
        #expect(partial.episodes.count == 2)

        let full = FeedSyncService.upsert(existing: existing, merged: merged, fullSuccess: true)
        #expect(full.episodes.count == 1)
        #expect(full.episodes[0].title == "Fresh")
    }

    @Test func upsertNeverClobbersTrackIdWithZero() {
        let existing = [FeedEpisode(guid: "g-1", trackId: 42, title: "Indexed")]
        let merged = [MergedEpisode(guid: "g-1", trackId: 0, trackName: "Indexed")]
        let result = FeedSyncService.upsert(existing: existing, merged: merged, fullSuccess: true)
        #expect(result.episodes[0].trackId == 42)
    }

    @Test func upsertKeepsBothDescriptions() {
        let existing: [FeedEpisode] = []
        let merged = [MergedEpisode(
            guid: "g-1", trackId: 1, trackName: "Ep",
            episodeDescription: "apple", rssDescription: "<p>rss</p>",
            episodeURL: "https://example.com/ep.mp3"
        )]
        let result = FeedSyncService.upsert(existing: existing, merged: merged, fullSuccess: true)
        #expect(result.episodes[0].episodeDescription == "apple")
        #expect(result.episodes[0].rssDescription == "<p>rss</p>")
        #expect(result.episodes[0].bestDescription == "<p>rss</p>")
        #expect(result.episodes[0].episodeURL == "https://example.com/ep.mp3")
    }

    // MARK: - podcast:chapters

    @Test func mergeCarriesChaptersURLFromMatchedRSSItem() {
        let merged = FeedSyncService.merge(
            itunes: [itunesEpisode(trackId: 42, title: "Hello World")],
            rss: [rssEpisode(title: "Hello World", chaptersURL: "https://example.com/ch.json")],
            fallbackArtworkURL: nil
        )
        #expect(merged[0].chaptersURL == "https://example.com/ch.json")
    }

    @Test func mergeCarriesChaptersURLForRSSOnlyEpisodes() {
        let merged = FeedSyncService.merge(
            itunes: [],
            rss: [rssEpisode(title: "Brand New", chaptersURL: "https://example.com/ch.json")],
            fallbackArtworkURL: nil
        )
        #expect(merged[0].chaptersURL == "https://example.com/ch.json")
    }

    @Test func mergeLeavesChaptersURLNilWhenFeedHasNone() {
        let merged = FeedSyncService.merge(
            itunes: [itunesEpisode(trackId: 42, title: "Hello World")],
            rss: [rssEpisode(title: "Hello World")],
            fallbackArtworkURL: nil
        )
        #expect(merged[0].chaptersURL == nil)
    }

    @Test func upsertStoresAndUpdatesChaptersURL() {
        let fresh = FeedSyncService.upsert(
            existing: [],
            merged: [MergedEpisode(guid: "g-1", trackName: "Ep", chaptersURL: "https://example.com/ch.json")],
            fullSuccess: true
        )
        #expect(fresh.episodes[0].chaptersURL == "https://example.com/ch.json")

        let moved = FeedSyncService.upsert(
            existing: fresh.episodes,
            merged: [MergedEpisode(guid: "g-1", trackName: "Ep", chaptersURL: "https://example.com/moved.json")],
            fullSuccess: true
        )
        #expect(moved.episodes[0].chaptersURL == "https://example.com/moved.json")
    }

    /// A refresh that drops the chapters element (or a partial fetch) must not
    /// wipe a URL we already have.
    @Test func upsertKeepsKnownChaptersURLWhenRefreshOmitsIt() {
        let existing = [FeedEpisode(guid: "g-1", title: "Ep", chaptersURL: "https://example.com/ch.json")]
        let result = FeedSyncService.upsert(
            existing: existing,
            merged: [MergedEpisode(guid: "g-1", trackName: "Ep")],
            fullSuccess: true
        )
        #expect(result.episodes[0].chaptersURL == "https://example.com/ch.json")
    }
}
