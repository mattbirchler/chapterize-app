# Show Ratings on the Dashboard

**Date:** 2026-07-22
**Status:** Approved

## Problem

The Shows page has three stat tiles (Episodes, Latest, Refreshed). A show's
Apple Podcasts rating would be a useful fourth, but Apple publishes no
documented API for podcast ratings.

## Feasibility (verified 2026-07-22)

- The iTunes lookup API the app already uses returns **no** rating fields for
  podcasts. Its only rating-shaped field is `contentAdvisoryRating`
  (Clean/Explicit). `averageUserRating` exists for apps, not podcasts.
- The Apple Podcasts **web page** embeds a schema.org `aggregateRating` block
  in a `<script type="application/ld+json">` tag:
  `{"ratingValue": 4.3, "reviewCount": 29}`.
- The ID-only URL `https://podcasts.apple.com/<store>/podcast/id<collectionId>`
  301-redirects to the slug URL, so the stored `podcastId` is enough.
  URLSession follows redirects by default; no custom User-Agent is needed.
- Ratings are per storefront: Comfort Zone is 4.3 (29 ratings) in `us` and
  5.0 (6 ratings) in `gb`.
- A bad ID returns a clean 404.

## Approach

Scrape the JSON-LD block. It is the most stable target available: a public
schema.org contract Apple maintains for SEO, rather than their internal
serialized state blob. This is unofficial and may break, so every failure
path resolves to "no rating" and the tile simply disappears.

## Decisions

| Decision | Choice | Rationale |
| --- | --- | --- |
| Shows with no Apple ID | Hide the tile | RSS-added and feed-less shows have nothing to fetch. No dash, no placeholder. |
| Refresh frequency | At most once per 24h | The page is ~650KB versus a few KB for the lookup JSON. Ratings move slowly. |
| Manual refresh | Also gated by 24h | Explicitly requested: the rating must not re-fetch every time the user hits refresh. |
| Fetch trigger | Opening a show detail | Not the Dashboard background refresh-all, which would multiply the payload across every show. |
| Storefront | Device region, falling back to `us` | Matches what Apple's own app shows the user. The `us` retry covers regions with no ratings. |

## Architecture

### Model (`Show`)

Three optional cached fields, so existing `shows.json` decodes unchanged:

```swift
var ratingAverage: Double? = nil
var ratingCount: Int? = nil
var ratingFetchedAt: Date? = nil
```

### `ShowRatingService`

```swift
struct ShowRating: Equatable { let average: Double; let count: Int }

enum ShowRatingService {
    static let refreshInterval: TimeInterval = 24 * 60 * 60
    static func needsRefresh(fetchedAt: Date?, now: Date = Date()) -> Bool
    static func parseRating(fromHTML html: String) -> ShowRating?   // pure, tested
    static func fetchRating(itunesID: String, storefront: String) async -> ShowRating?
    static func refreshIfNeeded(_ show: Show) async -> Show?        // nil when nothing changed
}
```

`parseRating` is pure and network-free, so parsing is unit-tested against a
fixture. `refreshIfNeeded` returns nil when the show has no Apple ID, when the
cache is fresh, or when the fetch fails, meaning the caller writes nothing.

`ratingFetchedAt` is stamped on a **successful** fetch only. A failed fetch
leaves it nil so the next open retries, rather than caching a failure for a
day.

### View

`ShowDetailView.statTiles` appends a fourth tile when `ratingAverage != nil`:
value `String(format: "%.1f", average)`, caption `"29 ratings"` (singular for
1). The rating refresh runs from the existing `refresh(force:)` path, gated
independently of the feed's 10-minute throttle.

## Per-country breakdown (added after review)

Ratings differ per storefront, so the tile is tappable and opens
`ShowRatingBreakdownView`: every country with ratings, plus a worldwide figure.

Measured on Comfort Zone across 20 storefronts: 13 have ratings, and the
worldwide figure is 4.45 across 64 ratings versus 4.3 across 29 in the US
alone.

`ShowRatingService.combined` weights each store's average by its rating count
(`Σ(avg × count) / Σcount`). It is pure and unit-tested. The result is an
approximation, since Apple publishes each store's average already rounded to
one decimal.

**Why it is on demand only.** Range requests are not reliably honoured (one
early probe returned 206, repeat probes returned the full 200 response), so
each storefront costs a full ~600KB page. A 28-store sweep is therefore ~17MB,
which must never run in the background or on cellular unprompted. It runs when
the user opens the breakdown, cached with its own 24 hour stamp.

The per-store fetch is `@concurrent nonisolated`: a sweep parses ~600KB of HTML
per store, which would visibly stall the UI on the main actor. Six requests are
in flight at a time.

### Rejected: the customerreviews RSS endpoint

`itunes.apple.com/<store>/rss/customerreviews/id=<id>/json` does work for
podcasts and is dramatically lighter: 29KB for 17 storefronts versus ~11MB.
It is not used, because it returns only **written** reviews, not star-only
ratings. For Comfort Zone it reports 9 US reviews averaging 3.78, where Apple
displays 4.3 across 29 ratings. It would be the right source for review text,
which is explicitly out of scope.

## Testing

`ShowRatingServiceTests` (swift-testing):

- `parseRating` extracts 4.3 / 29 from a JSON-LD fixture.
- `parseRating` returns nil for HTML with no `aggregateRating`.
- `parseRating` returns nil for malformed JSON.
- `parseRating` handles an integer `ratingValue` (5, not 5.0).
- `needsRefresh` is true for nil, false at 23h, true at 25h.
- `refreshIfNeeded` returns nil for an RSS-only show (no network attempted).
- `refreshIfNeeded` returns nil when the cache is fresh.
