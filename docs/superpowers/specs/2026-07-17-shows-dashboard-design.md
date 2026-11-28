# Shows and Dashboard

**Date:** 2026-07-17
**Status:** Approved

## Goal

Port the shows concept from the Podcast Dashboard project into ChapterPod:
feed-backed Shows added via Apple Podcasts or RSS URL, an associate-with-show
step when importing an episode, and a Dashboard mode for viewing show
information alongside the existing editor (now "Studio" mode, still the
default).

## Decisions (from brainstorming)

- **Shows replace Show Profiles.** One system: existing profiles migrate into
  feed-less Shows; the Show Profiles UI and service are removed.
- **Import asks unless the filename matches.** A show's match pattern hitting
  the filename associates silently (today's behavior). Otherwise an Associate
  Show sheet appears, with a Keep Unassociated option.
- **Both platforms.** The Dashboard works on iOS and macOS.
- **Persistence stays JSON.** No SwiftData. Ported services are converted to
  plain Codable models stored in Application Support, matching ChapterPod's
  existing session/profile persistence style.

## Modes

- New `AppMode` enum: `.studio` (icon `waveform`) and `.dashboard` (icon
  `rectangle.grid.2x2`), persisted via `@AppStorage("appMode")`,
  **default `.studio`**.
- `ContentView` becomes a mode switch: Studio mode is today's
  `NavigationSplitView` (documents sidebar + editor); Dashboard mode is a new
  `NavigationSplitView` (shows sidebar + show detail).
- A `ModeSwitcher` control (two segments with icons, ported style) sits at the
  top of both sidebars on both platforms.

## Show model and store

`Show` (struct, Codable, Identifiable) replaces `ShowProfile`:

- `id: UUID`
- `podcastId: String?` - iTunes collection ID, or `"rss:<feedURL>"` for
  RSS-added shows, `nil` for migrated/feed-less shows
- `title: String`, `artistName: String`
- `feedURL: String?`, `artworkURL: String?`
- `artworkData: Data?` - downloaded and resized (max 1400x1400 JPEG, same as
  episode art), used for association and offline display
- `showDescription: String?`, `genre: String?`
- `applePodcastsURL: String?`, `spotifyURL: String?`,
  `youtubeChannelURL: String?`, `castroURL: String?`
- `matchPattern: String` - kept from profiles; case-insensitive substring
  match against imported filenames
- `dateAdded: Date`, `lastRefreshed: Date?`, `sortOrder: Int`
- `unseenEpisodeCount: Int`
- `episodes: [FeedEpisode]` - cached feed episodes

`FeedEpisode` (struct, Codable, Identifiable): `guid: String?`,
`trackId: Int?`, `title: String`, `episodeDescription: String?`,
`releaseDate: Date?`, `duration: TimeInterval?`, `artworkURL: String?`.

`ShowStore` (`@MainActor`, `ObservableObject`):

- `@Published var shows: [Show]` sorted by `sortOrder`.
- Persists to `Application Support/ChapterPod/Shows/shows.json` (single file,
  artwork inline, same pattern as profiles.json).
- One-time migration: if shows.json does not exist and the legacy
  `Application Support/ShowProfiles/profiles.json` does, each profile becomes
  a feed-less Show (title = name, matchPattern, artworkData = artwork); the
  legacy file is left in place (harmless, no longer read).
- CRUD: add, update, delete, move (reorder), plus
  `matchShow(forFilename:) -> Show?` replicating today's first-match-wins
  substring logic.
- Owned by `AppState` (replacing `showProfiles` / `ShowProfileService`) and
  injected where views need it via the existing `AppState` environment
  object.

## Feed services (ported from Podcast Dashboard)

- `iTunesAPIService` (actor): `extractPodcastId(from:)` regex parsing of
  Apple Podcasts URLs/IDs; `fetchPodcastById(_:limit:)` via
  `itunes.apple.com/lookup` returning show metadata + episode list. Ported
  nearly verbatim (it is plain Foundation).
- `RSSService` (actor) + `RSSFeedParser` (XMLParser delegate): fetches and
  parses feed channel metadata + episodes, including channel-level
  `itunes:image`/author for RSS-only adds. Ported nearly verbatim.
- `FeedSyncService` (enum, pure functions, replaces SwiftData-coupled
  `EpisodeSyncService`): `merge(itunes:rss:fallbackArtworkURL:)` combines the
  two episode lists by guid (RSS descriptions win; iTunes fills trackId), and
  `upsert(existing:merged:) -> [FeedEpisode]` non-destructively merges into
  the cached list, reporting how many episodes are new. Unit tested.
- `ShowRefreshService` (`@MainActor` enum): refreshes one show (iTunes + RSS
  for Apple-added shows, RSS-only for feed-added; feed-less shows are
  skipped), updates the Show's metadata and cached episodes, downloads
  artwork data when the artwork URL changes. Throttles: opening a show
  refreshes if older than 10 minutes; entering Dashboard refreshes all
  (skipping the open show) if older than 15 minutes; manual refresh always
  fetches. New episodes from background refresh increment
  `unseenEpisodeCount`, shown as a badge on sidebar rows and cleared when the
  show is opened.

## Dashboard UI

- **Shows sidebar**: artwork rows (40pt thumbnail, title, artist, unseen
  badge), selection, drag-to-reorder, delete via context menu (with
  confirmation) and swipe on iOS. Add Show button at the bottom and in the
  toolbar, Refresh All in the toolbar.
- **Add Show sheet**: segmented Apple Podcasts / RSS Feed source, required
  URL field, optional Spotify/YouTube/Castro link fields, loading state,
  duplicate detection, friendly errors. On success the new show is selected.
- **Show detail** (`ShowDetailView`): hero header with artwork, title,
  artist, artwork-tinted gradient background (ported
  `ArtworkColorExtractor`), app link chips, stat tiles (episode count,
  latest episode date, last refreshed), and a Recent Episodes list (title,
  date, duration, description snippet). A small edit control exposes the
  show's match pattern (TextField) so import matching stays configurable.
  Feed-less (migrated) shows render header + match pattern only, with a hint
  that re-adding via feed unlocks episode info.
- **App link chips**: Overcast (`overcast.fm/itunes<id>`) and Pocket Casts
  (`pca.st/itunes/<id>`) derived from the iTunes ID (hidden for RSS-only and
  feed-less shows), Apple Podcasts (stored URL), and add-or-open chips for
  Spotify, YouTube, and Castro (manual URLs, editable via alert).
- **Drop to import**: dropping an audio file onto a show row or the show
  detail imports it as a new Studio document pre-associated with that show,
  switches to Studio mode, and selects the new document (macOS and iPad
  drag-and-drop).

## Import association

- `DocumentState` gains `showID: UUID?`, persisted in `session.json`.
- `AppState.addDocument(from:)` flow:
  1. If a Show's `matchPattern` matches the filename: associate silently
     (set `showID`, showName = show title, artwork from `artworkData` if the
     file has none). Same as today's profile behavior.
  2. Otherwise, if at least one Show exists: after the file loads, present
     the **Associate Show sheet** (ported design: show rows with artwork +
     Keep Unassociated). Choosing a show applies the same association;
     skipping leaves the document unassociated. Driven by a published
     `pendingAssociationDocumentID` on `AppState`, presented from Studio
     mode's view layer.
  3. No shows at all: no sheet, nothing changes from today.
- Explicit-show imports (drop onto a show in the Dashboard) skip matching
  and the sheet.
- CLI inbox imports (macOS) use silent matching only, never the sheet.
- The episode artwork context menu's "Save Show Profile" action becomes
  "Save as Show": creates a feed-less Show from the current episode's
  show name/artwork with a match pattern field, replacing the old profile
  save sheet.

## Settings and cleanup

- The Show Profiles section in Settings is removed; shows are managed in the
  Dashboard. (Chapter offset, MP3 quality, purchase, About are unchanged.)
- `ShowProfile`, `ShowProfileService`, `ShowProfilesView`,
  `ShowProfileRowView` are deleted once migration and the new flow land.
- Analytics: new `addShow` action fired when a show is added.
- Shows and the Dashboard are ungated (free-tier limits still apply only to
  exports and transcriptions).

## Error handling

- Add Show: invalid URL, no results, unreachable feed, and duplicate show
  each produce a clear alert; the sheet stays open for correction.
- Refresh: iTunes failure surfaces an alert only for manual refresh;
  background refresh failures are silent. RSS failure on an Apple-added show
  degrades to Apple data with a "feed unreachable" note in the detail view.
- Artwork download failure leaves `artworkData` nil; UI falls back to the
  URL via AsyncImage, then to a placeholder.

## Testing

- Unit tests (swift-testing, following existing test style):
  - `RSSFeedParser`: channel metadata + episodes from a fixture XML string,
    including CDATA and `itunes:` tags.
  - `iTunesAPIService.extractPodcastId`: URL forms and bare IDs.
  - `FeedSyncService`: merge by guid, RSS description preference, upsert
    non-destructiveness and new-episode counting.
  - `ShowStore`: profile migration, first-match-wins filename matching,
    reorder persistence.
- Build verification for macOS and iOS from the command line; interactive
  testing by the user in Xcode.

## Not changing

- The Studio editor, Now Playing card, transcript, and export features.
- ID3 read/write behavior.
- Session/tab persistence beyond the added `showID` field.
- Purchases and gating.
