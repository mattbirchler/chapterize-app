# Auto-transcribe on import — design

## Goal

Add an opt-in setting that, when enabled, automatically starts on-device
transcription of a document as soon as its audio is imported and ready. The
setting is **off by default**. When off, behavior is exactly as today.

## User-facing behavior

- A new toggle in Settings, off by default. Label: **"Transcribe on import"**.
  Caption: **"Automatically start a transcript when you import an episode."**
  (No em dashes in any user-facing copy.)
- With the toggle on, importing an episode kicks off the same background
  transcription the manual button starts. The user sees the normal
  transcription progress UI. No new indicator is added.
- Free tier is respected: auto-transcribe consumes the 5 free transcriptions
  like a manual transcription does, and once they are exhausted it simply does
  nothing (no popup, no nag).

## Trigger point

Auto-transcribe is driven from `DocumentState`, at the moment a freshly
imported episode's audio becomes ready. There are two such moments and both
already exist:

1. **MP3 import** (no conversion): end of the non-conversion branch of
   `loadAudioFile(from:...)`, after the file is copied, the episode is read,
   the session is saved, and the waveform is prepared.
2. **Converted formats** (M4A/MP4/M4B/WAV/AIFF): end of
   `performBackgroundConversion(...)`, after conversion completes and the
   episode is re-read from the converted MP3.

Both paths end with an `episode` whose `sourceURL` is set (confirmed:
`ID3Service.readEpisode` assigns `sourceURL`). A single new private method,
`maybeStartAutoTranscription()`, is called at each point.

This layer is correct because `DocumentState` is the only object that knows
when background conversion actually finishes, and every import path
(drag/drop, Open File, Dashboard drop onto a show, CLI inbox) funnels through
`loadAudioFile`.

### Alternatives considered

- **Trigger from `AppState.addDocument`** — rejected: it returns before
  background conversion finishes, so non-MP3 imports would race or be missed.
- **Trigger from the view layer** (`.onChange` of `sourceURL`) — rejected:
  fragile, and would not cover CLI/background imports that occur without the
  editor visible.

## The gate

`maybeStartAutoTranscription()` starts a transcription only when **all** of the
following hold; otherwise it returns silently:

1. The setting `autoTranscribeOnImport` is on.
2. This particular load was not told to skip auto-transcribe (see CLI inbox
   below).
3. The episode has a non-nil `sourceURL`.
4. There are no subtitles yet (`generatedSubtitles.isEmpty`) and the
   transcription state is `.idle`. This guarantees auto-transcribe never
   clobbers an imported SRT/VTT or an in-progress/completed transcript.
5. `purchaseManager?.canTranscribe == true` (respects the free-tier limit,
   then stops silently).
6. The OS speech engine is available (`#available(iOS 26.0, macOS 26.0, *)`).
   Always true at the current 26.0 deployment target, kept for correctness.

When all pass, it calls the existing `startBackgroundTranscription()`. No new
transcription machinery is introduced.

## Setting storage

- Stored under `@AppStorage("autoTranscribeOnImport")`, default `false`.
- `SettingsView` owns the toggle. `SettingsView` already serves both the macOS
  Settings window and the iOS Settings sheet, so a single addition covers both
  platforms.
- `DocumentState` reads the value via
  `UserDefaults.standard.bool(forKey: "autoTranscribeOnImport")`, matching the
  existing pattern where `performBackgroundConversion` reads `mp3Quality` from
  `UserDefaults.standard`.

## CLI inbox suppression

`InboxService` imports the audio first (`addDocument(from:allowAssociationPrompt:)`)
and then imports a sidecar SRT/VTT if the drop includes one
(`doc.importSRTFile(from:)`). A drop that already ships subtitles must not
waste a transcription.

To handle this cleanly rather than relying on start-then-cancel timing, a
suppression flag is threaded through the import entry points:

- `AppState.addDocument(from:show:allowAssociationPrompt:autoTranscribe:)`
  gains an `autoTranscribe: Bool = true` parameter, forwarded to
  `loadAudioFile`.
- `DocumentState.loadAudioFile(from:autoTranscribe:applyProfile:)` gains an
  `autoTranscribe: Bool = true` parameter. The value is retained for the
  duration of the load (including the async conversion path) so both ready
  points honor it.
- `InboxService` passes `autoTranscribe: drop.subtitleURL == nil`.

All other callers use the default (`true`) and therefore auto-transcribe
normally when the setting is on.

## Testability

Extract the yes/no decision into a small pure helper so the gating logic can be
unit-tested without invoking the speech engine. Shape:

```swift
enum AutoTranscribeDecision {
    static func shouldStart(
        settingEnabled: Bool,
        requested: Bool,
        hasSource: Bool,
        subtitlesEmpty: Bool,
        isIdle: Bool,
        canTranscribe: Bool
    ) -> Bool
}
```

`maybeStartAutoTranscription()` gathers the live values, calls
`AutoTranscribeDecision.shouldStart(...)` inside the `@available` guard, and
starts transcription when it returns `true`.

Tests (added to `ChapterPodTests/`):

- Returns `true` when every input is favorable.
- Returns `false` when the setting is off.
- Returns `false` when `requested` is false (CLI drop with sidecar SRT).
- Returns `false` when subtitles already exist / state not idle.
- Returns `false` when `canTranscribe` is false (free tier exhausted).
- Returns `false` when there is no source URL.

## Out of scope

- No change to the manual transcription button or its behavior.
- No new progress or status UI beyond the existing transcription UI.
- No warning/notification when free transcriptions run out (skip silently,
  per the agreed free-tier behavior).
- No auto-transcribe for the "New Document" empty state (no audio to transcribe).
