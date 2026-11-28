//
//  ShowRatingService.swift
//  ChapterPod
//
//  Apple publishes no API for podcast ratings: the iTunes lookup endpoint the
//  rest of the app uses returns none. The show's public Apple Podcasts page
//  does embed a schema.org `aggregateRating` block for SEO, which is the most
//  stable target available, so this reads that. It is unofficial and can break
//  at any time, so every failure path resolves to "no rating" and the caller
//  simply hides the tile.
//

import Foundation

struct ShowRating: Equatable {
    let average: Double
    let count: Int
}

/// One storefront's rating, for the per-country breakdown.
struct StorefrontRating: Codable, Equatable, Identifiable {
    /// Two-letter storefront code, e.g. "us".
    let storefront: String
    let average: Double
    let count: Int

    var id: String { storefront }

    /// Localized country name for display, falling back to the raw code.
    var countryName: String {
        Locale.current.localizedString(forRegionCode: storefront) ?? storefront.uppercased()
    }
}

enum ShowRatingService {

    /// The Apple Podcasts page is ~650KB, versus a few KB for the lookup JSON,
    /// and ratings barely move. One fetch per show per day is plenty, and this
    /// gate applies to manual refreshes too.
    static let refreshInterval: TimeInterval = 24 * 60 * 60

    // MARK: - Cache gating

    static func needsRefresh(fetchedAt: Date?, now: Date = Date()) -> Bool {
        guard let fetchedAt else { return true }
        return now.timeIntervalSince(fetchedAt) >= refreshInterval
    }

    /// Returns an updated copy of the show, or nil when nothing should change:
    /// no Apple ID, a cached rating that is still fresh, or a failed fetch.
    static func refreshIfNeeded(_ show: Show, now: Date = Date()) async -> Show? {
        guard let itunesID = show.itunesID else { return nil }
        guard needsRefresh(fetchedAt: show.ratingFetchedAt, now: now) else { return nil }
        guard let rating = await fetchRating(itunesID: itunesID) else { return nil }

        var updated = show
        updated.ratingAverage = rating.average
        updated.ratingCount = rating.count
        updated.ratingFetchedAt = now
        return updated
    }

    // MARK: - Storefront breakdown

    /// Storefronts swept for the worldwide breakdown. Apple has ~175, and each
    /// one costs a full page download, so this is the set that realistically
    /// holds podcast ratings rather than an exhaustive list.
    static let breakdownStorefronts = [
        "us", "gb", "ca", "au", "ie", "nz", "de", "fr", "nl", "se",
        "no", "dk", "fi", "es", "it", "ch", "at", "be", "pl", "pt",
        "br", "mx", "jp", "in", "za", "sg", "hk", "ph"
    ]

    /// How many pages are in flight at once. Each is ~600KB, so this keeps a
    /// full sweep from saturating a slow connection.
    private static let sweepConcurrency = 6

    /// Combines per-storefront ratings into a single worldwide figure,
    /// weighting each store's average by how many ratings it has. Pure, so the
    /// arithmetic is unit-tested. Returns nil when no store has any ratings.
    ///
    /// This is an approximation: Apple publishes each average already rounded
    /// to one decimal, so the combined figure inherits that rounding.
    nonisolated static func combined(_ ratings: [StorefrontRating]) -> ShowRating? {
        let rated = ratings.filter { $0.count > 0 }
        guard !rated.isEmpty else { return nil }

        let totalCount = rated.reduce(0) { $0 + $1.count }
        guard totalCount > 0 else { return nil }

        let weightedSum = rated.reduce(0.0) { $0 + $1.average * Double($1.count) }
        return ShowRating(average: weightedSum / Double(totalCount), count: totalCount)
    }

    /// Fetches every storefront in `breakdownStorefronts`, dropping the ones
    /// with no ratings. Only ever called from the breakdown UI.
    nonisolated static func fetchStorefrontRatings(itunesID: String) async -> [StorefrontRating] {
        var results: [StorefrontRating] = []

        await withTaskGroup(of: StorefrontRating?.self) { group in
            var pending = breakdownStorefronts.makeIterator()
            var inFlight = 0

            func addNext() {
                guard let store = pending.next() else { return }
                inFlight += 1
                group.addTask {
                    guard let rating = await fetchRating(itunesID: itunesID, storefront: store),
                          rating.count > 0
                    else { return nil }
                    return StorefrontRating(
                        storefront: store,
                        average: rating.average,
                        count: rating.count
                    )
                }
            }

            for _ in 0..<sweepConcurrency { addNext() }

            while inFlight > 0 {
                guard let result = await group.next() else { break }
                inFlight -= 1
                if let result { results.append(result) }
                addNext()
            }
        }

        return results.sorted { $0.count > $1.count }
    }

    /// Returns an updated show with a fresh breakdown, or nil when nothing
    /// should change (no Apple ID, cache still fresh, or the sweep found
    /// nothing).
    static func refreshStorefrontRatingsIfNeeded(_ show: Show, now: Date = Date()) async -> Show? {
        guard let itunesID = show.itunesID else { return nil }
        guard needsRefresh(fetchedAt: show.storefrontRatingsFetchedAt, now: now) else { return nil }

        let ratings = await fetchStorefrontRatings(itunesID: itunesID)
        guard !ratings.isEmpty else { return nil }

        var updated = show
        updated.storefrontRatings = ratings
        updated.storefrontRatingsFetchedAt = now
        return updated
    }

    // MARK: - Fetching

    /// Ratings are per storefront, so this asks the user's own store first
    /// (matching what Apple's app shows them) and falls back to the US store,
    /// which is where a show is most likely to have ratings at all.
    nonisolated static func fetchRating(itunesID: String) async -> ShowRating? {
        let region = Locale.current.region?.identifier.lowercased() ?? "us"
        if let rating = await fetchRating(itunesID: itunesID, storefront: region) {
            return rating
        }
        guard region != "us" else { return nil }
        return await fetchRating(itunesID: itunesID, storefront: "us")
    }

    /// Runs off the main actor: a full sweep parses ~600KB of HTML per
    /// storefront, which would visibly stall the UI on the main thread.
    @concurrent
    nonisolated static func fetchRating(itunesID: String, storefront: String) async -> ShowRating? {
        // The ID-only URL 301-redirects to the slug URL; URLSession follows it.
        guard let url = URL(string: "https://podcasts.apple.com/\(storefront)/podcast/id\(itunesID)") else {
            return nil
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let html = String(data: data, encoding: .utf8) else { return nil }
            return parseRating(fromHTML: html)
        } catch {
            return nil
        }
    }

    // MARK: - Parsing

    /// Pulls `aggregateRating` out of the page's JSON-LD. Pure and network
    /// free so it can be tested against a fixture.
    nonisolated static func parseRating(fromHTML html: String) -> ShowRating? {
        for block in jsonLDBlocks(in: html) {
            guard let data = block.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let aggregate = root["aggregateRating"] as? [String: Any],
                  let value = aggregate["ratingValue"] as? NSNumber,
                  let count = aggregate["reviewCount"] as? NSNumber
            else { continue }

            return ShowRating(average: value.doubleValue, count: count.intValue)
        }
        return nil
    }

    nonisolated private static func jsonLDBlocks(in html: String) -> [String] {
        let pattern = #"<script[^>]*type="application/ld\+json"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }

        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let captured = Range(match.range(at: 1), in: html) else { return nil }
            return String(html[captured])
        }
    }
}
