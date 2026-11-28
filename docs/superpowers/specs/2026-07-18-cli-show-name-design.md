# Pass a show name to the CLI — design

Spans two repos: the `chapterize` CLI (`~/Apps/chapterize`) and the ChapterPod
app (`~/Apps/ChapterPod`).

## Goal

Let users associate a CLI-loaded file with a show by name, intuitively and with
no show IDs:

    chapterize episode.mp3 --show "Cortex"

The name applies to every audio file in the invocation. On ingest the app
matches the name to an existing show (case-insensitive) and pre-associates the
document; if nothing matches, it still labels the episode with the typed name.

## CLI side (chapterize repo)

1. `ChapterizeCommand`: add `@Option(name: .customLong("show")) var show: String?`
   (no short flag; `-s` is already `--subtitles`). Not restricted to a single
   file. Pass it to `InputValidator.plans(...)`.
2. `DropPlan` gains `showName: String?`. `InputValidator.plans` gains a
   `showName: String?` parameter, trims it (all-whitespace becomes nil), and
   sets it on every returned plan.
3. `InboxManifest` (ChapterizeKit): add `public let showName: String?` with an
   init default of `nil`. schemaVersion stays 1 (additive optional field).
4. `Stager.stage`: pass `plan.showName` into the manifest.
5. Summary output (human + JSON): when a show name is present, note it, e.g.
   `Loaded episode.mp3 for Cortex`.

## App side (ChapterPod repo)

1. `InboxService.InboxManifest`: add `let showName: String?` (optional, so older
   drops without the field still decode).
2. New pure helper `InboxShowMatcher` (its own file), unit-testable:
   - `normalizedName(_ raw: String?) -> String?` — trims; nil if empty.
   - `match(name raw: String?, in shows: [Show]) -> Show?` — first show whose
     title, trimmed, case-insensitively equals the normalized name; nil if no
     name or no match.
3. `InboxService.ingestPendingDrops`: for each drop,
   - `matchedShow = InboxShowMatcher.match(name: manifest.showName, in: appState.showStore.shows)`
   - `addDocument(from:show: matchedShow, allowAssociationPrompt: false, autoTranscribe:)`
     — a matched show pre-associates name + artwork exactly as today's
     `addDocument(from:show:)` does.
   - After the load/convert wait, if `matchedShow == nil` and the name
     normalizes to non-empty, set the episode's `showName` to that name and
     persist (label only, no show created), mirroring `AppState.associate`
     minus the `showID`. Add a small `DocumentState.applyImportedShowName(_:)`
     for this so `InboxService` does not mutate `episode` directly.
   - Subtitle import and folder cleanup are unchanged.

## Testing

- CLI: `ManifestTests` (encode/decode round-trips `showName`, and decoding a
  manifest without the key yields nil), `InputValidatorTests` (name threaded to
  all plans; whitespace trimmed to nil), `StagerTests` (staged manifest carries
  the name).
- App: `InboxServiceTests` — decode a manifest JSON with and without `showName`
  (backward compat); `InboxShowMatcher` tests (exact match, case-insensitive,
  trimmed, no-match returns nil, nil/empty name returns nil).

## Compatibility / non-goals

- Fully backward and forward compatible (optional manifest field, schema v1).
- No show IDs, no fuzzy matching, no auto-creating shows.
