//
//  ShowRatingServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@Suite("Show rating parsing and cache gating")
struct ShowRatingServiceTests {

    /// Trimmed from a real podcasts.apple.com response.
    private func html(aggregateRating: String?) -> String {
        let rating = aggregateRating.map { ",\"aggregateRating\":\($0)" } ?? ""
        return """
        <html><head>
        <script type="application/ld+json">
        {"@context":"https://schema.org","@type":"PodcastSeries","name":"Comfort Zone"\(rating)}
        </script>
        </head><body>nothing to see</body></html>
        """
    }

    @Test("Extracts the average and count from a JSON-LD aggregateRating")
    func parsesAggregateRating() {
        let page = html(aggregateRating: """
        {"@type":"AggregateRating","ratingValue":4.3,"reviewCount":29}
        """)

        let rating = ShowRatingService.parseRating(fromHTML: page)
        #expect(rating?.average == 4.3)
        #expect(rating?.count == 29)
    }

    @Test("Handles an integer rating value")
    func parsesIntegerRatingValue() {
        let page = html(aggregateRating: """
        {"@type":"AggregateRating","ratingValue":5,"reviewCount":4}
        """)

        let rating = ShowRatingService.parseRating(fromHTML: page)
        #expect(rating?.average == 5.0)
        #expect(rating?.count == 4)
    }

    @Test("Returns nil when the page carries no rating")
    func noRatingReturnsNil() {
        #expect(ShowRatingService.parseRating(fromHTML: html(aggregateRating: nil)) == nil)
    }

    @Test("Returns nil for malformed JSON rather than throwing")
    func malformedJSONReturnsNil() {
        let page = """
        <script type="application/ld+json">{"@type":"PodcastSeries","aggregate</script>
        """
        #expect(ShowRatingService.parseRating(fromHTML: page) == nil)
    }

    @Test("Returns nil when there is no JSON-LD at all")
    func noJSONLDReturnsNil() {
        #expect(ShowRatingService.parseRating(fromHTML: "<html><body>hi</body></html>") == nil)
    }

    @Test("A never-fetched rating needs a refresh")
    func neverFetchedNeedsRefresh() {
        #expect(ShowRatingService.needsRefresh(fetchedAt: nil) == true)
    }

    @Test("A rating fetched 23 hours ago is still fresh")
    func recentFetchIsFresh() {
        let now = Date()
        let fetched = now.addingTimeInterval(-23 * 60 * 60)
        #expect(ShowRatingService.needsRefresh(fetchedAt: fetched, now: now) == false)
    }

    @Test("A rating fetched 25 hours ago is stale")
    func oldFetchIsStale() {
        let now = Date()
        let fetched = now.addingTimeInterval(-25 * 60 * 60)
        #expect(ShowRatingService.needsRefresh(fetchedAt: fetched, now: now) == true)
    }

    @Test("Shows without an Apple ID are skipped entirely")
    func rssShowIsSkipped() async {
        var show = Show(title: "Cozy Zone")
        show.podcastId = "rss:https://feeds.libsyn.com/591390/rss"

        #expect(await ShowRatingService.refreshIfNeeded(show) == nil)
    }

    @Test("Feed-less shows are skipped entirely")
    func feedlessShowIsSkipped() async {
        let show = Show(title: "Migrated Show")
        #expect(await ShowRatingService.refreshIfNeeded(show) == nil)
    }

    // MARK: - Worldwide aggregate

    @Test("Combines storefronts by weighting each average by its rating count")
    func combinesWeightedByCount() {
        // Real Comfort Zone numbers: 4.3x29 + 5.0x6 + 3.4x7 = 178.5 over 42.
        let ratings = [
            StorefrontRating(storefront: "us", average: 4.3, count: 29),
            StorefrontRating(storefront: "gb", average: 5.0, count: 6),
            StorefrontRating(storefront: "de", average: 3.4, count: 7)
        ]

        let combined = ShowRatingService.combined(ratings)
        #expect(combined?.count == 42)
        #expect(abs((combined?.average ?? 0) - 4.25) < 0.005)
    }

    @Test("A single storefront combines to itself")
    func singleStorefront() {
        let combined = ShowRatingService.combined([
            StorefrontRating(storefront: "us", average: 4.3, count: 29)
        ])
        #expect(combined?.average == 4.3)
        #expect(combined?.count == 29)
    }

    @Test("Storefronts with no ratings are ignored, not averaged in as zero")
    func zeroCountStorefrontsIgnored() {
        let combined = ShowRatingService.combined([
            StorefrontRating(storefront: "us", average: 5.0, count: 10),
            StorefrontRating(storefront: "jp", average: 0, count: 0)
        ])
        #expect(combined?.average == 5.0)
        #expect(combined?.count == 10)
    }

    @Test("An empty or entirely unrated breakdown has no combined score")
    func emptyBreakdownReturnsNil() {
        #expect(ShowRatingService.combined([]) == nil)
        #expect(ShowRatingService.combined([
            StorefrontRating(storefront: "jp", average: 0, count: 0)
        ]) == nil)
    }

    @Test("The storefront sweep list is unique and lowercase")
    func storefrontListIsSane() {
        let stores = ShowRatingService.breakdownStorefronts
        #expect(!stores.isEmpty)
        #expect(Set(stores).count == stores.count)
        #expect(stores.allSatisfy { $0 == $0.lowercased() && $0.count == 2 })
    }

    @Test("A fresh breakdown cache does not trigger a sweep")
    func freshBreakdownCacheIsSkipped() async {
        var show = Show(title: "Comfort Zone")
        show.podcastId = "1749879483"
        show.storefrontRatings = [StorefrontRating(storefront: "us", average: 4.3, count: 29)]
        show.storefrontRatingsFetchedAt = Date()

        #expect(await ShowRatingService.refreshStorefrontRatingsIfNeeded(show) == nil)
    }

    @Test("Shows without an Apple ID never sweep storefronts")
    func rssShowNeverSweeps() async {
        var show = Show(title: "Cozy Zone")
        show.podcastId = "rss:https://feeds.libsyn.com/591390/rss"

        #expect(await ShowRatingService.refreshStorefrontRatingsIfNeeded(show) == nil)
    }

    @Test("A freshly cached rating does not hit the network")
    func freshCacheIsSkipped() async {
        var show = Show(title: "Comfort Zone")
        show.podcastId = "1749879483"
        show.ratingAverage = 4.3
        show.ratingCount = 29
        show.ratingFetchedAt = Date()

        #expect(await ShowRatingService.refreshIfNeeded(show) == nil)
    }
}
