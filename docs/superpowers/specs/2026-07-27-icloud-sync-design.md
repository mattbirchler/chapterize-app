# iCloud Sync Design

**Date:** 2026-07-27
**Status:** Approved by Matt (brainstorming session)

## Goal

A user loads an episode on their Mac, walks around town adding chapters on their
iPhone, comes back to the Mac, and the chapters are there ready to export. Shows
and studio episodes sync between devices via iCloud, on by default, with no
setup and no babysitting.

## Decisions made during brainstorming

| Question | Decision |
|---|---|
| Audio file transfer | Fully automatic: upload on import, auto-download on other devices |
| Conflict policy | Merge chapter lists (union); newest-wins per field elsewhere |
| Deletion | Delete everywhere (existing confirmation dialogs are the guard) |
| Playback position | Syncs (throttled), most recently listened device wins |
| User control | One "iCloud Sync" toggle in Settings, on by default; app settings stay per-device |
| Free-tier counters | Shared across devices via iCloud key-value store, higher count wins |
| Architecture | CloudKit private database driven by CKSyncEngine |

## Architecture

A new `CloudSyncService` wraps `CKSyncEngine` (available well within the
iOS 26 / macOS 26 targets) against the app's CloudKit **private database** in a
single custom zone. Storage counts against the user's iCloud quota; there is no
server cost to us. CKSyncEngine provides offline queueing, retry, batching, and
silent-push delivery, so online devices converge within seconds and offline
edits queue cleanly.

Free-tier counters (`exportCount`, `transcriptionCount`) move to
`NSUbiquitousKeyValueStore`, merged by taking the maximum of local and cloud
values, so the free tier is 5 exports / 5 transcriptions per user, not per
device.

### Record types

**`Show`** — record name is the show's existing `Show.id` UUID.

Synced fields: `title`, `artistName`, `podcastId`, `feedURL`,
`applePodcastsURL`, `spotifyURL`, `youtubeChannelURL`, `castroURL`,
`dateAdded`, `sortOrder`. Artwork syncs as a CKAsset **only for feed-less
shows** (migrated ShowProfiles and "Save as Show" creations, `podcastId ==
nil`); feed-backed shows re-download artwork on each device.

Not synced (per-device caches, rebuilt from the feed): `episodes`,
`unseenEpisodeCount`, `lastRefreshed`, all rating fields
(`ratingAverage`, `ratingCount`, `ratingFetchedAt`, `storefrontRatings`,
`storefrontRatingsFetchedAt`), `showDescription`, `genre`, `artworkURL`.

**`Episode`** — record name is a new stable `episodeID` (see identity refactor
below). Fields: `episodeTitle`, `showName`, `showID` (plain UUID field, soft
reference; deleting a show does not delete its episodes), `originalFileName`,
`artwork` (CKAsset, max 1400px JPEG), `subtitles` (CKAsset, subtitles.json
contents), `playbackPosition`, `positionModifiedAt`, `createdAt`.

A save only sets the fields the change actually touched, so a position tick
sends two scalars and a title edit cannot overwrite a transcript another
device just uploaded.

**`EpisodeAudio`**: record name `audio-<episodeID>`. Fields: `audio` (CKAsset,
the working MP3) and `episode` (a cascade-delete reference). The MP3 is
deliberately not a field on the Episode record: CKSyncEngine hands fetched
records over complete with their assets, so audio living there would make every
other device re-download ~90MB whenever a title edit or a position tick touched
the episode. The asset is write-once (`current.mp3` never changes after
import/conversion; exports write chapters to a separate output file), so each
episode uploads its audio exactly once. Audio and metadata records can arrive
in either order, so audio that outruns its Episode record is staged into the
working directory that episode will use.

**`Chapter`** — one record per chapter, record name is the chapter's `Chapter.id`
UUID, parented to its Episode record with a cascade-delete reference. Fields:
`startTime`, `title`, `linkURL`, `image` (CKAsset, max 512px JPEG).

Chapter-per-record is the load-bearing structural choice: chapters added on two
offline devices are two new records (union), an edit to one chapter is
newest-wins for that record only, and a delete removes exactly that chapter.
The approved merge policy falls out of CloudKit's default behavior instead of
being hand-written diff logic.

Not synced at all: `waveform.json` (regenerated locally, cheap),
`tabs.json` (tab order and selection are per-device), `export.mp4` /
`clip_export.mp4` (transient outputs), app settings.

## Sync flows

### Import → upload

When an import (and conversion, if any) completes, the app mints the
`episodeID`, saves locally exactly as today, then marks the episode record
(with audio + subtitles assets) and one chapter record per chapter as pending.
Upload runs in the background with per-episode progress. The user edits
immediately; nothing waits on sync.

### Arrival on another device

On silent push, the device fetches new records, creates the working directory
and sidebar entry, and auto-downloads the audio asset (its own record). While audio is in
flight, the row shows a download indicator and the editor shows
chapters/metadata/subtitles immediately; playback, transcription, and export
unlock when audio lands (same "busy" UX pattern as the conversion banner). The
waveform regenerates locally.

### Ongoing edits

Every mutation that currently calls `saveSession()` also marks the
corresponding record dirty; CKSyncEngine batches and sends. Chapter
add/edit/delete maps to record create/modify/delete. Playback position syncs on
pause, on app background, and at most every 30 seconds during playback,
carrying `positionModifiedAt` so the most recently listened device wins
independent of other fields.

### Conflicts

On a CloudKit conflict (`serverRecordChanged`), re-fetch the server record,
re-apply only the fields this device actually changed, retry. Combined with
chapter-per-record this yields: chapter lists union, field edits newest-wins,
nothing silently dropped. Delete beats concurrent edit: if one device deletes
an episode while another edits it offline, the delete wins (explicit user
intent over a background save).

### Deletes

Closing a document (behind today's existing confirmation) deletes the Episode
record; chapters cascade; other devices remove the episode and its working
directory. Show deletion propagates the same way.

### First-sync merge

Two devices that both had the same show before sync have different UUIDs for
it. On first sync, shows dedupe by feed identity (`podcastId`): same feed →
one record, keeping the earlier `dateAdded` and unioning manual platform URLs
(non-nil wins; if both set, newest wins). Feed-less shows (no `podcastId`)
dedupe by exact title match. Episodes get no dedupe: the same file imported
separately on two devices stays two episodes.

## Edge cases

- **No iCloud account / iCloud Drive off:** fully local operation as today; a
  quiet "iCloud: not signed in" note in Settings. Signing in later uploads the
  local library.
- **Account switch:** local data kept; the new account's library merges via the
  first-sync path.
- **Quota exceeded:** the realistic failure (115MB episodes vs a free 5GB
  plan). Episode stays fully usable locally; its row shows "waiting for iCloud
  storage" and Settings explains. Retry on next launch and on account/quota
  change notifications.
- **Transient network errors:** invisible; the engine retries. Sync state
  never blocks editing, playback, or export.
- **Toggle off:** engine stops; local data kept; cloud data left in place.
  Toggle on: resync and merge. No "erase iCloud data" button in v1.
- **ScreenshotDemo mode:** sync disabled entirely.

## User-visible surface

Deliberately minimal:

- Per-episode upload/download progress in the sidebar row.
- "Waiting for iCloud storage" state on affected rows plus an explanation in
  Settings.
- Settings: the iCloud Sync toggle (default on) and account status line.
- No global sync spinners.

## Supporting refactors

1. **Split session.json's hot path.** The 5-second playback timer currently
   rewrites the entire session file, including base64 episode artwork and every
   chapter image. Playback position moves to its own tiny `position.json`;
   episode artwork and chapter images move from base64-in-JSON to plain files
   in the working directory. Session saves become small and sync dirtying
   becomes precise.
2. **Stable episode identity.** A document's UUID currently identifies the
   sidebar tab (loading a new file into a tab reuses the ID). Every episode
   gets an `episodeID` minted at import, which becomes the document identity
   and working-directory name; loading a new file into an existing tab creates
   a fresh identity in place, preserving sidebar position. Existing working
   directories keep their UUID as their `episodeID` on migration.
3. **Show ordering:** keep dense `sortOrder` ints; a reorder saves all show
   records (tiny), concurrent reorders resolve newest-wins, normalize on load.

## Capabilities / entitlements

Both platforms gain the iCloud capability with a CloudKit container
(`iCloud.birchtree.ChapterPod`), the CloudKit entitlement, and remote
notifications (background mode on iOS) for silent pushes. Added to
`ChapterPod.entitlements` and `ChapterPod-macOS.entitlements`.

## Testing

- **Unit (swift-testing, like existing services):** model ↔ CKRecord mapping
  round-trips; conflict resolution (re-apply-changed-fields); show
  dedupe-by-feed; counter max-merge; session split/migration.
- **Integration seams:** `CloudSyncService` fronts CKSyncEngine behind a
  protocol; `DocumentState`/`ShowStore` integration is tested with a spy sink,
  the same pattern as `Analytics`/`AnalyticsSink`.
- **Manual two-device script (Mac + iPhone), written as part of the work:**
  handoff (import on Mac → edit on iPhone → export on Mac), offline edits on
  both sides then reconnect, delete-vs-edit race, quota-full behavior, fresh
  device sign-in restore.

## Out of scope (v1)

- Syncing app settings/preferences.
- "Erase iCloud data" control.
- Episode dedupe on first sync.
- Selective sync (per-show or metadata-only modes).
- Any sharing/collaboration features (private database only).
