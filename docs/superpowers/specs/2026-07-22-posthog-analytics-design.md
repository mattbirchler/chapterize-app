# PostHog Analytics

**Date:** 2026-07-22
**Status:** Approved

## Problem

Chapterize logs eight actions to a personal Vercel endpoint
(`AnalyticsService`). That endpoint counts events, but it has no concept of a
person, so it cannot answer the question that actually matters: of the people
using Chapterize, what share use the subtitles feature and what share never
touch it?

PostHog (already in use across other Birchtree apps) answers person-level
questions directly. The `posthog-ios` package is linked to the app target.

## Goals

- Replace `AnalyticsService` entirely. The Vercel endpoint goes away.
- Count app launches.
- Count episode exports.
- Measure subtitle adoption as a share of users, and separate "the app
  transcribed it for me" from "I brought my own SRT".
- Keep the five other tracked actions (video export, clip export, magic
  chapters, add show, purchase).

## Non-Goals

- Cross-device identity. A person on both a Mac and an iPad counts twice.
- Feature flags, surveys, session replay, A/B testing.
- Retroactive migration of Vercel data.

## Decisions

| Decision | Choice | Rationale |
| --- | --- | --- |
| Identity | PostHog's anonymous per-install ID | No accounts, no PII, nothing to build. Cost: per-device counting and reinstalls reset. |
| Opt-out | Settings toggle, default on | User control, and a clean App Store privacy label story. |
| Build gating | All builds send; every event tagged `build_type` | Lets integration be verified from a dev run. ScreenshotDemo runs send nothing. |
| Other five actions | Ported as-is | Same "is anyone using this?" question as subtitles. |
| Subtitle taxonomy | Three events, one shared person flag | Adoption is a single number; generate vs import stays visible. |

## Architecture

### Files

| File | Change |
| --- | --- |
| `ChapterPod/Services/AnalyticsService.swift` | Deleted |
| `ChapterPod/Services/Analytics.swift` | New: event model, sink protocol, PostHog sink, facade |
| `ChapterPod/ChapterPodApp.swift` | Configure at launch, capture `app_launched` |
| `ChapterPod/DocumentState.swift` | Port 3 call sites, add `source` to `importSRTFile` |
| `ChapterPod/AppState.swift` | Forward `source` through `importSRTFile` |
| `ChapterPod/Views/EpisodeEditorView.swift` | Port 1 call site, pass import source |
| `ChapterPod/Views/SRTDownloadButton.swift` | Port 1 call site |
| `ChapterPod/Views/Dashboard/AddShowSheet.swift` | Port 1 call site |
| `ChapterPod/Services/PurchaseManager.swift` | Port 1 call site |
| `ChapterPod/Services/InboxService.swift` | Pass `.cli` import source |
| `ChapterPod/Views/SettingsView.swift` | Opt-out toggle |
| `ChapterPodTests/AnalyticsTests.swift` | New |

### Components

**`AnalyticsEvent`** is a plain value type with four members: `name`,
`properties`, `personProperties`, `personPropertiesSetOnce`. Events are built
by static factory methods (`.episodeExported(chapterCount:hasArtwork:)`,
`.transcriptImported(source:format:)`). It references no PostHog type, so its
naming and property rules are testable without the SDK or a network.

**`AnalyticsSink`** is a one-method protocol (`capture(_ event:)`).
`PostHogSink` forwards to `PostHogSDK.shared`; tests use a spy that records
events in an array.

**`Analytics`** is the facade every call site uses:

```swift
enum Analytics {
    static func configure()
    static func capture(_ event: AnalyticsEvent)
    static func setEnabled(_ enabled: Bool)
}
```

Call sites keep the one-line shape they have today:
`Analytics.capture(.episodeExported(chapterCount: 12, hasArtwork: true))`.

### Configuration

Configured in `ChapterPodApp.init()`, and skipped outright when
`ScreenshotDemo.isActive`.

| Setting | Value | Why |
| --- | --- | --- |
| `personProfiles` | `.always` | Defaults to `.identifiedOnly`, which silently discards person properties for anonymous users. Without this the subtitle flag never lands. |
| `captureApplicationLifecycleEvents` | `false` | Its `Application Opened` fires on every `didBecomeActive`, so it counts app switches, not launches. `app_launched` is the honest count. |
| `captureScreenViews` | `false` | Not meaningful in a two-pane editor. |
| `sessionReplay` | left off | iOS-only in the SDK and already defaults to off. Setting it explicitly does not compile for macOS. A privacy liability in an app holding unreleased audio. |
| `optOut` | from `analyticsEnabled` default | Respects the toggle before the first event. |

Host: `https://us.i.posthog.com`. Project token lives in a constant in
`Analytics.swift` (a PostHog project token is a public write-only key; it ships
in the client by design).

Super properties, registered once at configure time and attached to every
event: `platform` (`macos` / `ios` / `ipados`), `app_version`, `os_version`,
`build_type` (`debug` / `release`).

## Events

| Event | Properties | Person properties |
| --- | --- | --- |
| `app_launched` | none | none |
| `episode_exported` | `chapter_count`, `has_artwork` | none |
| `video_exported` | `resolution`, `content_mode` | none |
| `clip_exported` | `segment_count` | none |
| `transcript_generated` | `segment_count`, `duration_bucket` | `$set used_subtitles`, `$set_once first_subtitle_at` |
| `transcript_imported` | `source`, `format` | same as above |
| `transcript_exported` | `format` | same as above |
| `magic_chapters_generated` | `chapter_count` | none |
| `show_added` | `source` (`apple` / `rss`) | none |
| `purchase_completed` | `product_id` | none |

`duration_bucket` buckets episode length rather than sending a raw number:
`under_15m`, `15_30m`, `30_60m`, `60_120m`, `over_120m`.

`transcript_imported.source` is one of `drop` (the SRT drop chip), `toolbar`
(the file importer), or `cli` (a `chapterize` CLI inbox drop). This requires
adding a `source` parameter to `DocumentState.importSRTFile(from:)` and its
`AppState` forwarder.

### Answering the original question

Subtitle adoption is one insight: unique users where person property
`used_subtitles = true`, over total users. Because it is a person property and
not an event, any other chart can be broken down by it, e.g. whether subtitle
users export more episodes or buy the unlock more often.

## Privacy

- No PII. No filenames, episode titles, show names, or transcript text is ever
  sent. Properties are counts, enums, and buckets only.
- Anonymous ID is PostHog's own, generated on device.
- The opt-out toggle sits in Settings under About, labelled "Share anonymous
  usage data", defaulting to on, and calls `optIn()` / `optOut()`.

## Error Handling

Analytics is fire-and-forget and must never surface an error or block the UI.
`Analytics.capture` is a no-op when the SDK is not configured (ScreenshotDemo
runs, or a failed setup), matching the current service's behavior.

## Testing

`AnalyticsTests` (swift-testing) against the spy sink:

- Event names are snake_case and match the table above.
- `episodeExported` carries `chapter_count`.
- All three transcript events set `used_subtitles` and `first_subtitle_at`.
- Non-transcript events set no person properties.
- `duration_bucket` boundaries map correctly.

Manual verification: run a debug build, confirm events land in the PostHog
project (523730) with `build_type = debug`, and confirm the Settings toggle
stops them.
