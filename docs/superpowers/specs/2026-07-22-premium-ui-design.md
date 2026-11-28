# Premium UI: Artwork Tint, Transcript Reader, Dashboard Deluxe

**Date:** 2026-07-22
**Status:** Approved direction via mockups (tint: full ambient; transcript: calm
reader; dashboard: featured latest episode). Chapter list layout is explicitly
out of scope and stays as-is.

## Goal

Make Chapterize feel premium instead of stock-SwiftUI by (1) letting each
episode's artwork color theme the editor, (2) turning the transcript from a
table of boxed rows into a comfortable reader, and (3) upgrading the show
Dashboard with an artwork-backed hero and a featured latest episode. Light and
dark mode are both first-class: every treatment is built on semantic
colors/materials with per-scheme tint levels, and every screen is verified in
both appearances.

## Non-goals

- No changes to the chapter list's structure or interactions (`ChapterListView`
  / `ChapterRowView` keep their layout; they only inherit the document tint
  through the environment accent).
- No changes to export flows, ID3 writing, purchases, settings, onboarding, or
  the CLI inbox.
- No new persisted data formats (tints are derived at runtime, never stored).

## Part 1: Artwork-tinted identity (foundation)

### Tint extraction

- Extend `ArtworkColorExtractor` with `uiTint(for:)`: takes the existing
  dominant color and clamps it in HSB space so it is safe to drive UI:
  minimum saturation (so near-gray artwork still yields a usable hue),
  brightness clamped into a mid band, with separate derived variants for
  light and dark scheme usage (light mode uses a darker variant for contrast
  on white; dark mode uses a brighter variant; both share one saturation
  band).
  Pure function, unit tested.
- `DocumentState` gains a non-persisted `@Published var artworkTint: Color?`,
  recomputed off-main whenever episode artwork changes (including session
  restore and show association). Nil when there is no artwork; all consumers
  fall back to `Color.accentColor`.

### Where the tint appears (Studio)

- **Ambient background:** the whole editor content area gets a faint
  tint gradient (strongest at the top, fading down). Dark mode blends the tint
  into the dark background; light mode uses a much lighter wash. The documents
  sidebar is not tinted.
- **Header hero:** `EpisodeHeaderView` gets a stronger wash behind it, and the
  artwork gets a tinted shadow (mirroring `ShowDetailView`'s hero treatment).
- **Environment accent:** the editor root applies `.tint(documentTint)` so
  every accent-colored control (play buttons, add-chapter buttons, transcript
  chapter pills, toggles) picks up the document color with zero per-view work.
- **Waveform scrubber:** played-portion bars use the tint. Chapter boundary
  markers deliberately stay neutral (primary at 35 percent opacity): a tinted
  marker would disappear against the tinted played region.
- **NowPlayingCard:** gains the episode artwork thumbnail and, in compact
  layouts, stays as-is otherwise. Card chrome migrates from hand-rolled
  material+stroke+shadow to `glassEffect` for consistency with the dashboard
  chips.
- Each document carries its own tint; switching tabs re-themes the editor.
- Sheets presented from the editor (export, settings, purchase) inherit the
  tint through the environment. Accepted behavior.

## Part 2: Transcript as a calm reader

Replaces the boxed-row table in `TranscriptChapterView` / `TranscriptRowView`.

### Layout

- One continuous text column, centered, max width ~68ch, comfortable line
  height. No per-row background boxes.
- Timestamps move to a leading gutter (monospaced caption, tertiary). The
  add-chapter button lives in the gutter: hover-revealed on macOS, always
  visible on iOS.
- Both platforms unify on `ScrollView` + `LazyVStack` (the macOS `List` path
  goes away; rows are now lightweight so the original reason to keep `List`
  no longer applies, and one code path replaces two).

### Playback follow

- Current segment renders primary; all other text steps back to secondary.
  Transition animates gently.
- Auto-centering scroll continues as today, but user scrolling pauses
  following; a floating glass "Resume following" pill appears and tapping it
  (or seeking) re-engages follow. This fixes today's behavior where the view
  fights manual scrolling during playback.

### Chapters in the transcript

- Chapter markers become section headers: small artwork chip (chapter image,
  else episode artwork), title, start time, and a tinted gradient rule.
  Headers remain draggable onto any paragraph to re-time the chapter
  (same `draggable`/`dropDestination` mechanics as today). Not sticky.

### Search

- Matched substrings are highlighted inside the text via `AttributedString`
  (tinted background on the match), replacing the yellow/orange row washes.
  The current match gets a stronger highlight; row-level outline goes away.
- The find bar becomes a floating glass bar (`glassEffect`) with the same
  controls (field, count, prev/next, Done). Command+F behavior unchanged.
- The transcript header (segment count, Export Clip, search) keeps its
  controls but gets visually quieter to match the reader.

### Unchanged

Tap-to-seek, per-segment add-chapter, clip export entry point, SRT/VTT
import/export, and transcription flow all behave exactly as today.

## Part 3: Dashboard deluxe

### Hero (`ShowDetailView`)

- The flat linear gradient is replaced by the show's artwork itself: scaled up,
  blurred (~30pt), saturation-boosted, behind a scheme-appropriate veil
  gradient that fades into the page background. Existing tint extraction keeps
  working for accents; artwork stays the visual source of truth.
- Stat tiles move to `glassEffect`. The rating tile value gains a star glyph.
- New cadence tile: replaces the "Latest" date tile's role with more useful
  info. A small `ReleaseCadence` helper (unit tested) computes the median gap
  of the most recent ~10 episodes and the most common weekday, rendering e.g.
  "Weekly · Fridays", "Every 2 weeks", or "Irregular", plus a mini bar
  sparkline of recent gaps. Falls back to the latest-episode date when there
  are too few dated episodes (< 3).

### Episode list

- **Featured latest episode:** the newest episode renders as a large card with
  a tint-derived gradient background, full action chips, and the notes
  expansion, exactly as `FeedEpisodeRowView` behaves today. A "New" badge
  shows when its release date is within the last 7 days.
- **Older episodes** collapse to compact one-line rows: artwork thumbnail,
  title, date · duration, chevron. Tapping expands the row inline into the
  full card (chips + notes) and tapping again collapses it. All existing
  actions (download, copy URL/embed/MP3, notes as HTML/Markdown) are reachable
  after one tap; nothing is removed.

### Sidebar

- Show rows gain the latest episode date as a caption subtitle.
- The unseen-count badge is tinted with that show's artwork tint (white text,
  using the clamped UI tint so contrast holds in both schemes).

### Unchanged

Add/connect feed flows, `ShowInfoPopover`, rating breakdown, refresh throttles,
drop-to-import, and reordering all stay as they are.

## Cross-cutting polish

- `glassEffect` becomes the one material language for floating chrome:
  NowPlayingCard, transcript find bar and follow pill, stat tiles.
- `.contentTransition(.numericText())` on time readouts (player current/
  remaining time) so digits roll instead of flickering.
- No em dashes in any new user-facing copy.
- ScreenshotDemo mode keeps working; new visuals should make screenshots
  better, not break the pipeline.

## Architecture notes

- New pure helpers, each small and unit tested:
  - `ArtworkColorExtractor.uiTint(for:)` (HSB clamp + light/dark variants)
  - `ReleaseCadence` (median-gap cadence + weekday + sparkline values)
  - Transcript search highlighting (`AttributedString` builder)
- `DocumentState.artworkTint` is the only state addition; everything else is
  view-layer restyling.
- No new dependencies.

## Testing

- Unit tests for the three helpers above (swift-testing, in `ChapterPodTests`).
- Existing tests must keep passing (`-only-testing:ChapterPodTests`; the UI
  test `testExample` failure is pre-existing).
- `xcodebuild` builds for both iOS and macOS after each phase.
- Manual verification checklist per phase: light and dark mode on macOS and
  iOS, no-artwork fallback, garish-artwork legibility, long-transcript
  scrolling performance.

## Build order

1. **Tint foundation** (Part 1 + glass/motion polish): establishes the color
   system the other parts consume.
2. **Transcript reader** (Part 2).
3. **Dashboard deluxe** (Part 3).

Each phase ships independently and leaves the app fully working.
