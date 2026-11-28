<p align="center">
  <img src="fastlane/creative-assets/header-21x9.png" alt="Chapterize on iPhone, iPad and Mac" width="100%">
</p>

<h1 align="center">Chapterize</h1>

<p align="center">
  <b>Add chapters to podcast episodes on iPhone, iPad and Mac.</b><br>
  Free on the App Store. No subscription, no in-app purchase, no analytics.
</p>

<p align="center">
  <a href="https://birchtree.productions/apps/chapterpod/">Website</a> ·
  <a href="https://github.com/mattbirchler/chapterize">Command line tool</a> ·
  <a href="LICENSE">MIT License</a>
</p>

---

## What it does

Podcast apps show chapters as a list listeners can tap to skip around an episode, and many show each chapter's artwork and link too. Getting chapters into the file is the annoying part. Most tag editors make you type every timestamp by hand. Chapterize does that one job and the handful of jobs that come with it.

1. **Open an episode.** Chapterize opens MP3, M4A, MP4, M4B, WAV and AIFF. It converts anything that isn't MP3 and keeps any chapters already in the file.
2. **Mark the chapters.** While the episode plays, press M on the Mac or tap the add button on iPhone and iPad to drop a chapter at the playhead. You can also paste `12:34 - Title` lines from a YouTube description, import markers from Logic Pro, or let Apple's on-device model draft a first pass from the transcript. Each chapter gets a title, artwork and a link, and you drag its marker on the waveform to move it.
3. **Transcribe it.** Apple's speech engine runs on your device, so the audio never gets uploaded. The transcript scrolls along with playback, you can search it, and any line can start a new chapter. SRT and VTT files import and export too.
4. **Export.** You get a regular MP3 with the chapters in its ID3 tag, which Apple Podcasts, Overcast, Pocket Casts and the rest all read. After writing the file, Chapterize reads it back and compares it to what you edited. If anything differs, the export fails instead of handing you a broken file.

It also tracks your shows. You get recent episodes, show notes and Apple Podcasts ratings by country, and you can play any episode straight from the feed. Everything syncs through iCloud. On the Mac it can also clean up audio with noise reduction, speech leveling and loudness normalization.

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

### Chapters

- Titles, artwork and links on every chapter, saved as standard ID3 `CHAP` and `CTOC` frames
- Add a chapter at the playhead, or drag markers along the waveform
- Import chapters from YouTube-style text or from cue markers in WAV and AIFF files
- Draft chapters from the transcript with Apple's Foundation Models. There's no API key, and the transcript only goes to Apple's own models.
- Undo every edit, and review everything going into the file before export
- Copy the chapter list as text for a YouTube description or show notes

### Transcripts

- On-device transcription with Apple's `SpeechAnalyzer`, which can start on its own when a file finishes importing
- SRT and VTT import and export
- Tap a line to play from it, search the whole transcript, and start a chapter at any line
- Export short video clips of transcript lines with karaoke-style captions

### Shows

- Add a podcast by searching Apple Podcasts or pasting an RSS feed
- See recent episodes, show notes, links for the major podcast apps, and ratings by country
- Stream any episode from the feed, with its chapters

### On every device

- iCloud sync through CloudKit for episodes, their audio, chapters, transcripts and shows
- Siri, Shortcuts and Spotlight support through App Intents
- On the Mac, audio enhancement, every command in the menu bar, and single-key shortcuts like Space, M and J/K/L
- On iPad, chapters and transcript side by side, an inspector, and hardware keyboard shortcuts

## The command line tool

[`chapterize`](https://github.com/mattbirchler/chapterize) is a small CLI that sends episodes to the Mac app. Use it from a terminal, a shell script or an AI agent.

```sh
brew install mattbirchler/tap/chapterize

chapterize episode.mp3                         # opens it in Chapterize
chapterize ep.mp3 -s ep.srt --show "Comfort Zone"
chapterize ep.mp3 --title "Ep 12" --chapters chapters.txt --wait --json
```

The CLI has its own repository and installs separately. This repo holds the app's half of the handoff. The two never call each other. They pass files through a folder in the app group container that both can reach.

```
 chapterize (CLI)                              Chapterize.app (this repo)
 ─────────────────                             ──────────────────────────
 copies audio, subtitles, chapters
 into  <app group>/Staging/<id>/
 writes manifest.json last
 renames the folder to Inbox/<id>/   ───────▶  InboxService sees the new drop
                                               imports it as a new episode
                                               with title, show, chapters, subtitles
                                               deletes the drop
 chapterize --wait reads the receipt ◀───────  writes Outbox/<id>.json
```

The CLI builds each drop in `Staging/` and renames it into `Inbox/` once every file is written. A rename is atomic, so the app never picks up a half-copied file.

- `ChapterPod/Services/InboxService.swift` scans the inbox at launch, watches it while the app runs, and scans again whenever the app comes to the front. It decodes each drop's `manifest.json` into an `InboxManifest` with the audio and subtitle filenames and the optional show name, title and chapters file. It then imports the drop the same way a drag and drop would, and waits for any format conversion to finish before deleting it.
- `InboxShowMatcher.swift` matches `--show "Name"` against the shows in your library. If nothing matches, the name still goes on the episode as its show label.
- `InboxReceipt.swift` writes `Outbox/<id>.json` after every drop, whether the import worked or not. The receipt holds the status, document id, title, show, duration, chapter count, transcript line count and any warnings, and `chapterize --wait` prints it. The CLI depends on these keys, so add new ones but never rename existing ones.
- The inbox only exists on the Mac. Its entitlement is in `ChapterPod-macOS.entitlements`, and its tests are `ChapterPodTests/InboxServiceTests.swift` and `InboxShowMatcherTests.swift`.

If you build the app under your own team, the app group ID changes and the released CLI can't find your build's inbox. Build the CLI from its repo with your group ID to pair them.

## Building

You need Xcode 27 and an Apple silicon Mac. The app runs on iOS 26, iPadOS 26 and macOS 26 or later. It compiles against the 27 SDKs and checks `#available` before using anything newer than 26.

1. Clone the repo and open `ChapterPod.xcodeproj`. ChapterPod was the app's first name, and the project still uses it.
2. On the Mac, optionally run `scripts/build_ffmpeg.sh` once. It downloads the FFmpeg source and builds static `ffmpeg` and `ffprobe` binaries of about 2.5 MB each into `Vendor/ffmpeg/`. That takes a few minutes. Without them the Mac app still builds, and Enhance Audio hides itself.
3. Set up signing for your own team. In each target's Signing & Capabilities, pick your team and change these:
   - The bundle identifier, `birchtree.ChapterPod`.
   - The iCloud container, `iCloud.birchtree.ChapterPod`. The app runs fine without iCloud. Sync just stays off.
   - On the Mac, the app group `ZPU7B69KH3.birchtree.ChapterPod`, and `InboxService.appGroupID` to match it.
4. Build and run the `ChapterPod` scheme on a simulator, a device or My Mac.

To build from the command line:

```sh
xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' build
```

If Xcode 27 is still a beta on your Mac, put `DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer` in front of the command.

### Tests

The unit tests in `ChapterPodTests/` use both Swift Testing and XCTest. Run them on macOS or an iOS 27 simulator. On an iOS 26 simulator the test host crashes before the first test.

```sh
xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' -only-testing:ChapterPodTests
```

`ChapterPodTests/Fixtures/` has small MP3s with real ID3 tags from Final Cut Pro, ffmpeg, Voice Memos and other tools. The tests import and re-export every one. If a file from some app won't import or export correctly, a fixture made from it is the most useful bug report you can send.

## How the code is organized

The Mac and iOS apps have separate interfaces on top of one shared model and one set of services.

| Path | Contents |
| --- | --- |
| `ChapterPod/iOSApp/` | iPhone and iPad interface, in SwiftUI |
| `ChapterPod/MacApp/` | Mac interface, in AppKit with some hosted SwiftUI |
| `ChapterPod/Views/` | Shared views, and the older SwiftUI interface you can still switch to from the Mac's app menu |
| `ChapterPod/AppState.swift`, `DocumentState.swift` | App-wide state and per-episode state |
| `ChapterPod/Editing/` | `EpisodeEditor`, which every edit goes through so it can be undone |
| `ChapterPod/Services/` | Playback, conversion, transcription, feeds, AI chapters and the CLI inbox |
| `ChapterPod/Services/ID3/` | The app's own ID3 reader and writer. It reads v2.2 through v2.4 and writes v2.3. |
| `ChapterPod/Sync/` | iCloud sync, built on `CKSyncEngine` |
| `ChapterPod/Intents/` | App Intents for Siri, Shortcuts and Spotlight |
| `AudioLevelerCore/` | Local Swift package with the Mac audio enhancement pipeline |
| `scripts/` | FFmpeg build, App Store screenshot tools and test fixture generation |
| `fastlane/` | TestFlight and App Store automation, store text and screenshots |
| `docs/superpowers/` | Design notes and plans for past features |

[`CLAUDE.md`](CLAUDE.md) goes much deeper. It was written for coding agents, but people can read it too. It covers the architecture, why things are built the way they are, and the bugs already found the hard way.

## License

Chapterize is released under the [MIT License](LICENSE). A few things in this repo aren't covered by it.

- `scripts/build_ffmpeg.sh` builds FFmpeg from source under the LGPL v2.1. The script records the exact version and configure flags, and it fails if the result is a GPL or non-free build. The binaries aren't checked in.
- SwiftLAME and the LAME encoder it wraps come in through Swift Package Manager under their own licenses.
- `AudioLevelerCore/Sources/AudioLevelerCore/Resources/bd.rnnn` is a pretrained RNNoise model with its own license.
- The demo content in `ChapterPod/ScreenshotDemo/` belongs to the podcasts *Comfort Zone* and *A Better Computer*. That covers the episode audio, artwork, chapter art and show data. It's here so the app's screenshot mode works, and you may not reuse it.
- The Chapterize name and icon belong to the App Store app. If you ship your own build, give it a different name and icon.
