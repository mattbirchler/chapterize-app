<p align="center">
  <img src="fastlane/creative-assets/header-21x9.png" alt="Chapterize on iPhone, iPad and Mac" width="100%">
</p>

<h1 align="center">Chapterize</h1>

<p align="center">
  <b>Podcast chapters, transcripts and show tools for iPhone, iPad and Mac.</b><br>
  Free on the App Store. No subscription, no in-app purchase, no analytics.
</p>

<p align="center">
  <a href="https://birchtree.productions/apps/chapterpod/">Website</a> ·
  <a href="https://github.com/mattbirchler/chapterize">Command line tool</a> ·
  <a href="LICENSE">MIT License</a>
</p>

---

## What it does

Chapters make a long episode easy to get around. Every good podcast app shows them as a list your listeners can tap, often with artwork and links. But adding them usually means fiddly tag editors, or retyping timestamps from a notes file. Chapterize is the editor built for that one job, plus the things around it that podcasters end up needing.

1. **Open your episode.** Drop in an MP3, M4A, MP4, M4B, WAV or AIFF. Anything that isn't MP3 is converted for you, and chapters already in the file come along.
2. **Mark the chapters.** Listen and add a chapter at the playhead with one key or tap. Or paste YouTube-style `12:34 - Title` lines, bring in markers from Logic Pro, or have Apple's on-device model draft them from the transcript. Give each one a title, artwork and a link, and drag markers along the waveform to fine-tune them.
3. **Transcribe it.** Chapterize transcribes on device with Apple's speech engine, so your audio never leaves your Mac or iPhone. Read along as it plays, search it, and start a chapter at any line. Import or export SRT and VTT files as well.
4. **Export.** You get back a standard MP3 with the chapters written into its ID3 tag, which works in Apple Podcasts, Overcast, Pocket Casts and the rest. Chapterize reads the file back after writing it, so a bad export never reaches you.

Around that, it keeps track of your **shows** (recent episodes, show notes and Apple Podcasts ratings by country, with any episode playable straight from the feed). It **syncs** everything through iCloud, and on the Mac it can **clean up your audio** with noise reduction, speech leveling and loudness normalization.

## Screenshots

### Mac

<table>
  <tr>
    <td><img src="fastlane/screenshots/final/mac/01_chapters.png" alt="Chapter list beside the transcript on the Mac"></td>
    <td><img src="fastlane/screenshots/final/mac/02_transcript.png" alt="Transcript view on the Mac"></td>
  </tr>
  <tr>
    <td><img src="fastlane/screenshots/final/mac/03_magic.png" alt="AI chapter drafting on the Mac"></td>
    <td><img src="fastlane/screenshots/final/mac/04_enhance.png" alt="Audio enhancement on the Mac"></td>
  </tr>
  <tr>
    <td><img src="fastlane/screenshots/final/mac/05_shows.png" alt="Show page with episodes and ratings on the Mac"></td>
    <td><img src="fastlane/screenshots/final/mac/06_export.png" alt="Export review on the Mac"></td>
  </tr>
</table>

### iPhone

<table>
  <tr>
    <td><img src="fastlane/screenshots/final/iphone/01_chapters.png" alt="Chapters on iPhone"></td>
    <td><img src="fastlane/screenshots/final/iphone/02_transcript.png" alt="Transcript on iPhone"></td>
    <td><img src="fastlane/screenshots/final/iphone/03_magic.png" alt="AI chapters on iPhone"></td>
    <td><img src="fastlane/screenshots/final/iphone/04_shows.png" alt="Shows on iPhone"></td>
  </tr>
</table>

### iPad

<table>
  <tr>
    <td><img src="fastlane/screenshots/final/ipad/01_chapters.png" alt="Chapters and transcript side by side on iPad"></td>
    <td><img src="fastlane/screenshots/final/ipad/04_shows.png" alt="Shows on iPad"></td>
    <td><img src="fastlane/screenshots/final/ipad/05_export.png" alt="Export on iPad"></td>
  </tr>
</table>

## Features

**Chapters**
- Titles, artwork and links for every chapter, written as standard ID3 `CHAP` and `CTOC` frames
- Add a chapter at the playhead, or drag chapter markers along the waveform
- Import from YouTube-style text, or from cue markers in WAV and AIFF files
- Draft chapters from the transcript with Apple's Foundation Models (no API key, and nothing leaves Apple's platforms)
- Undo for every edit, and a review of everything going into the file before export
- Copy the chapter list as text for YouTube descriptions and show notes

**Transcripts**
- On-device transcription with Apple's `SpeechAnalyzer`, optionally as soon as a file is imported
- SRT and VTT import and export
- Tap a line to play from it, search the transcript, start a chapter at any line
- Export short video clips of transcript lines with karaoke-style captions

**Shows**
- Add a podcast by searching Apple Podcasts or pasting an RSS feed
- Recent episodes, show notes, links for the major podcast apps, and ratings by country
- Stream any episode straight from the feed, chapters included

**Everywhere**
- iCloud sync of episodes (audio included), chapters, transcripts and shows through CloudKit
- Siri, Shortcuts and Spotlight through App Intents
- Mac: audio enhancement, a full menu bar, and single-key shortcuts (Space, M, J/K/L)
- iPad: chapters and transcript side by side, an inspector, and hardware keyboard shortcuts

## The command line tool

Chapterize has a companion CLI, **[`chapterize`](https://github.com/mattbirchler/chapterize)**, for getting episodes into the Mac app from a terminal, a script or an AI agent:

```sh
brew install mattbirchler/tap/chapterize

chapterize episode.mp3                         # opens it in Chapterize
chapterize ep.mp3 -s ep.srt --show "Comfort Zone"
chapterize ep.mp3 --title "Ep 12" --chapters chapters.txt --wait --json
```

The CLI lives in **its own repository** and is installed separately. This repo contains the **app side of the handoff**, and the two only talk through files:

```
 chapterize (CLI)                              Chapterize.app (this repo)
 ─────────────────                             ──────────────────────────
 copies audio, subtitles, chapters
 into  <app group>/Staging/<id>/
 writes manifest.json last
 renames the folder to Inbox/<id>/   ───────▶  InboxService sees the new drop
                                               imports it as a new episode
                                               (title, show, chapters, subtitles)
                                               deletes the drop
 chapterize --wait reads the receipt ◀───────  writes Outbox/<id>.json
```

- **The inbox** is a folder in the app group container shared by the app and the CLI. A drop only appears in `Inbox/` once it is complete, because the CLI assembles it in `Staging/` and renames it in. So the app never sees a half-copied file.
- **`ChapterPod/Services/InboxService.swift`** scans the inbox at launch, watches it while the app runs and rescans when the app comes forward. It decodes each drop's `manifest.json` (`InboxManifest`: the audio and subtitle filenames, and the optional show name, title and chapters file) and imports it through the same path as a drag-and-drop. It waits for any format conversion to finish before deleting the drop.
- **`InboxShowMatcher.swift`** matches `--show "Name"` to a show in your library. A name that matches nothing is still applied as the episode's show label.
- **`InboxReceipt.swift`** writes `Outbox/<id>.json` after every drop, whether it imported or failed. It records the status, the document id, title, show, duration, chapter count, transcript lines and any warnings. That receipt is what `chapterize --wait` reports. **Its keys are a contract with the CLI: add new ones, never rename.**
- Inbox support is Mac only, and its entitlement is in `ChapterPod-macOS.entitlements`. Tests are in `ChapterPodTests/InboxServiceTests.swift` and `InboxShowMatcherTests.swift`.

If you build the app under your own team, the app group ID changes, and the released CLI won't find your build's inbox. To pair the two, build the CLI from its repo with the same group ID.

## Building

**Requirements:** Xcode 27, and an Apple silicon Mac. The app runs on iOS 26, iPadOS 26 and macOS 26 or later. It compiles against the 27 SDKs and gates the newer APIs with `#available`.

1. Clone the repo and open `ChapterPod.xcodeproj`. (The project still uses the app's original name, **ChapterPod**. Chapterize is the name it ships under.)
2. **Mac, optional:** run `scripts/build_ffmpeg.sh` once. It downloads the FFmpeg source and builds small static `ffmpeg` and `ffprobe` binaries into `Vendor/ffmpeg/`, which takes a few minutes. Without them the Mac app still builds, and Enhance Audio hides itself.
3. **Signing:** the project is set up for the original developer's team. In each target's Signing & Capabilities, choose your team and change:
   - the bundle identifier (`birchtree.ChapterPod`)
   - the iCloud container (`iCloud.birchtree.ChapterPod`). Without iCloud the app works, and sync just stays off.
   - on the Mac, the app group (`ZPU7B69KH3.birchtree.ChapterPod`), plus `InboxService.appGroupID` to match
4. Build and run the `ChapterPod` scheme on a simulator, a device or My Mac.

From the command line:

```sh
xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' build
```

If Xcode 27 is installed as a beta, prefix the command with `DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer`.

### Tests

The unit tests are in `ChapterPodTests/`, a mix of Swift Testing and XCTest. Run them on **macOS or an iOS 27 simulator**. On an iOS 26 simulator the test host crashes before any test runs.

```sh
xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' -only-testing:ChapterPodTests
```

`ChapterPodTests/Fixtures/` holds small MP3s carrying real-world ID3 tags from Final Cut Pro, ffmpeg, Voice Memos and others, and every one is imported and re-exported in the tests. If a file from some tool doesn't import or export correctly, a fixture for it is the most useful bug report there is.

## How the code is organized

The two interfaces share one model and one set of services:

| Path | What's there |
| --- | --- |
| `ChapterPod/iOSApp/` | The iPhone and iPad interface (SwiftUI) |
| `ChapterPod/MacApp/` | The Mac interface (AppKit, with some hosted SwiftUI) |
| `ChapterPod/Views/` | The classic SwiftUI interface (still reachable on the Mac from the app menu) and shared views |
| `ChapterPod/AppState.swift`, `DocumentState.swift` | App-wide state and per-episode state |
| `ChapterPod/Editing/` | `EpisodeEditor`, the undoable editing layer both interfaces use |
| `ChapterPod/Services/` | Playback, conversion, transcription, feeds, AI chapters, the CLI inbox |
| `ChapterPod/Services/ID3/` | The app's own ID3v2 reader and writer (v2.2 to v2.4 in, v2.3 out) |
| `ChapterPod/Sync/` | iCloud sync on `CKSyncEngine` |
| `ChapterPod/Intents/` | App Intents for Siri, Shortcuts and Spotlight |
| `AudioLevelerCore/` | Local Swift package that runs the Mac audio enhancement pipeline |
| `scripts/` | The FFmpeg build, App Store screenshot tooling, test fixture generation |
| `fastlane/` | TestFlight and App Store automation, store text and screenshots |
| `docs/superpowers/` | Design notes and plans for past features |

For the full tour, read [`CLAUDE.md`](CLAUDE.md). It was written as context for coding agents, and it is just as useful to people: architecture, the reasons behind decisions, and the traps already found.

## License

Chapterize is released under the [MIT License](LICENSE). Some parts of this repo are not covered by it:

- **FFmpeg** is built from source by `scripts/build_ffmpeg.sh` under the **LGPL v2.1**. The script records the exact version and configuration, and it refuses to produce a GPL or non-free build. The binaries are not checked in.
- **SwiftLAME**, and the LAME encoder it wraps, come in through Swift Package Manager under their own licenses.
- **`AudioLevelerCore/Sources/AudioLevelerCore/Resources/bd.rnnn`** is a pretrained RNNoise model, distributed under its own license.
- **The screenshot demo content** in `ChapterPod/ScreenshotDemo/` (episode audio, artwork, chapter art and show data from *Comfort Zone* and *A Better Computer*) belongs to those shows. It is here only so the app's screenshot mode works, and may not be reused.
- **The Chapterize name and app icon** identify the App Store app. If you ship your own build, please give it a different name and icon.
