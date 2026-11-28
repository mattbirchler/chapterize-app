# Audio Enhancement (Leveling + Noise Reduction) - Design Spec

**Date:** 2026-07-28
**Status:** Approved direction from Matt, pre-implementation
**Origin:** Port of the Audio Leveler app's engine (github.com/mattbirchler/audio-leveler) into ChapterPod.

## What and why

One-click "Enhance Audio" for an imported episode: remove room noise
(RNNoise via ffmpeg's `arnndn`), level the speech (`speechnorm`), and
normalize to podcast loudness (two-pass `loudnorm`, -16 LUFS integrated,
-1.5 dBTP true peak, LRA 11). The enhanced audio **replaces the episode's
working copy** (`current.mp3`) and **propagates through iCloud sync**, so an
episode imported and enhanced on the Mac can be finished and exported from
an iPhone or iPad with the enhanced audio.

## Decisions made with Matt

1. **Vendor the engine.** Copy the needed AudioLevelerCore sources into this
   repo as a local Swift package. No cross-repo path dependency.
2. **macOS-only feature** (like the CLI inbox). ffmpeg runs as a subprocess,
   which iOS cannot do. iOS/iPadOS receive enhanced audio via sync and can
   export it; they just can't run the enhancement.
3. **Replace-in-place + sync.** Enhancement replaces `current.mp3`. The
   EpisodeAudio record's write-once policy is extended with an
   `audioRevision` counter so a replacement re-uploads and other devices
   adopt it. Concurrent enhancement on two devices resolves last-writer-wins
   via the existing conflict path; acceptable for this feature.
4. **No monetization gating.** Enhancement is free to run; the existing
   free-tier export limit is the gate that matters.
5. **ffmpeg from Homebrew for now** (bundle-first lookup already built in,
   so shipping a bundled LGPL ffmpeg later requires no code change). The
   feature hides when ffmpeg is not installed.
6. **One-level undo.** The pre-enhancement file is kept as a backup in the
   working directory; "Revert Enhanced Audio" swaps it back (also a synced
   replacement). The backup does not sync.

## Pipeline (identical parameters to Audio Leveler)

`arnndn` (bundled `bd.rnnn` RNNoise speech model) -> `speechnorm=e=6.25:r=0.0001:l=1`
-> two-pass `loudnorm=I=-16:TP=-1.5:LRA=11` with measured values and
`linear=true`. Analysis pass and process pass run the identical chain.
Output: 24-bit WAV at source sample rate, then re-encoded to MP3 with the
app's existing SwiftLAME path at the user's `mp3Quality` setting.

## Sync design

- New CKRecord field `audioRevision` (Int) on `EpisodeAudio`. Absent = 0.
- Local revision persisted per document in `session.json` (v2 optional
  field, default 0).
- Enhance/revert: bump local revision, clear the catalog's
  `audioUploaded` flag for that record, enqueue the save. The record name
  stays `audio-<episodeID>`, so it's an update of the existing record.
- Fetch: a record with revision greater than the local one replaces
  `current.mp3` even though the file exists (today's code drops it);
  waveform cache invalidated, duration re-read, player stopped if it holds
  that file.
- **CloudKit production schema must be deployed manually before this ships
  in a TestFlight build** (new field on EpisodeAudio).

## Known constraints honored

- The audio player must be stopped before the file is swapped (AVPlayer
  holds it open and `loadIfNeeded` won't notice a same-URL change).
- `waveform.json` has no invalidation; it is deleted explicitly on swap.
- Output is written to a temp file and swapped atomically; a failed
  enhancement leaves `current.mp3` untouched.
- The iOS build must keep compiling: vendored package sources are wrapped
  in `#if os(macOS)`; app-side feature code likewise.
- No em dashes in any user-facing copy.

## Out of scope

- Bundling a static LGPL ffmpeg (later; locator is already bundle-first).
- Leveling lossless imports before their initial MP3 encode (best-quality
  path; a later refinement).
- Settings for targets/intensity; monetization gating; iOS processing.
