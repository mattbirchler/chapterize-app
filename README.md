<p align="center">
  <img src="fastlane/creative-assets/header-21x9.png" alt="Chapterize on iPhone, iPad and Mac" width="100%">
</p>

<h1 align="center">Chapterize</h1>

<p align="center">
  <b>Add chapters to podcast episodes on iPhone, iPad and Mac.</b><br>
  Free on the App Store, or as a direct download for the Mac. No subscription, no in-app purchase, no analytics.
</p>

<p align="center">
  <a href="https://birchtree.productions/apps/chapterpod/">Website</a> ·
  <a href="https://github.com/mattbirchler/chapterize-app/releases/latest/download/Chapterize.dmg">Download for Mac</a> ·
  <a href="https://github.com/mattbirchler/chapterize">Command line tool</a> ·
  <a href="LICENSE">MIT License</a>
</p>

---

Hello! This is the full source code for Chapterize, my app for adding chapters to podcast episodes. It runs on iPhone, iPad and Mac, and as of version 3.0 it's totally free. No in-app purchase, no subscription, and no analytics (I don't know how you use it, and I'd like to keep it that way).

## What it does

I think chapters are one of the best things you can add to a podcast. Listeners get a list they can tap to jump around an episode, and most good podcast apps show each chapter's artwork and link too. The annoying part is getting them into the file in the first place. Most tag editors have you typing in every timestamp by hand, which is…not fun.

So Chapterize does that one job, plus the handful of jobs that tend to come along with it.

1. **Open an episode.** Chapterize opens MP3, M4A, MP4, M4B, WAV and AIFF files. Anything that isn't an MP3 gets converted, and any chapters already in the file come along for the ride.
2. **Mark your chapters.** While the episode plays, press M on the Mac (or tap the add button on iPhone and iPad) to drop a chapter at the playhead. You can also paste in `12:34 - Title` lines from a YouTube description, import markers from Logic Pro, or have Apple's on-device model take a first pass based on the transcript. Every chapter can have a title, artwork and a link, and you can drag its marker along the waveform to nudge it around.
3. **Transcribe it.** Transcription runs entirely on your device with Apple's speech engine, so your audio never gets uploaded anywhere. The transcript follows along as the episode plays, you can search it, and you can start a chapter from any line. SRT and VTT files work for importing and exporting too.
4. **Export.** You get a regular old MP3 with the chapters baked into its ID3 tag, so it works in Apple Podcasts, Overcast, Pocket Casts and pretty much everything else. Chapterize also reads the file back after writing it and checks it against what you edited. If anything doesn't match, the export fails rather than handing you a broken file.

It also keeps tabs on your shows. You can see recent episodes, show notes and your Apple Podcasts ratings broken down by country, and play any episode right from the feed. Everything syncs over iCloud, and on the Mac it can clean up your audio with noise reduction, speech leveling and loudness normalization.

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

- Every chapter can have a title, artwork and a link, all saved as standard ID3 `CHAP` and `CTOC` frames.
- Add a chapter at the playhead, or drag markers along the waveform.
- Import chapters from YouTube-style text, or from cue markers in WAV and AIFF files.
- Draft chapters from the transcript with Apple's Foundation Models. There's no API key to set up, and the transcript only ever goes to Apple's own models.
- Undo works on every edit, and you get a review of everything going into the file before you export.
- Copy your chapter list as text for a YouTube description or show notes.

### Transcripts

- On-device transcription with Apple's `SpeechAnalyzer`, which can kick off automatically when a file finishes importing.
- SRT and VTT import and export.
- Tap a line to play from there, search the whole transcript, and start a chapter at any line.
- Export short video clips of transcript lines with karaoke-style captions.

### Shows

- Add a podcast by searching Apple Podcasts or pasting in an RSS feed.
- See recent episodes, show notes, links for all the big podcast apps, and ratings by country.
- Stream any episode right from the feed, chapters included.

### Everywhere

- iCloud sync through CloudKit for episodes (audio included), chapters, transcripts and shows.
- Siri, Shortcuts and Spotlight support through App Intents.
- On the Mac you get audio enhancement, every command in the menu bar, and single-key shortcuts like Space, M and J/K/L.
- On iPad you get chapters and the transcript side by side, an inspector, and hardware keyboard shortcuts.

## The command line tool

There's also a little CLI called [`chapterize`](https://github.com/mattbirchler/chapterize) that sends episodes straight into the Mac app. It works from a terminal, a shell script, or an AI agent (it's built with that last one in mind, so it has `--json` output and real exit codes).

```sh
brew install mattbirchler/tap/chapterize

chapterize episode.mp3                         # opens it in Chapterize
chapterize ep.mp3 -s ep.srt --show "Comfort Zone"
chapterize ep.mp3 --title "Ep 12" --chapters chapters.txt --wait --json
```

To be clear, the CLI lives in its own repo and you install it separately. What's in this repo is the app's half of the handoff. The two never actually talk to each other directly. They just pass files back and forth through a folder in the app group container that both of them can see.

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

The CLI builds each drop in `Staging/` and only renames it into `Inbox/` once every file is written. Renames are atomic, so the app never grabs a half-copied file.

Here's where the app side lives:

- `ChapterPod/Services/InboxService.swift` scans the inbox at launch, watches it while the app is running, and scans again whenever the app comes to the front. It decodes each drop's `manifest.json` into an `InboxManifest` (the audio and subtitle filenames, plus the optional show name, title and chapters file), imports it the same way a drag and drop would, and waits for any format conversion to finish before deleting the drop.
- `InboxShowMatcher.swift` matches `--show "Name"` against the shows in your library. If nothing matches, the name still gets applied as the episode's show label.
- `InboxReceipt.swift` writes `Outbox/<id>.json` after every drop, whether it worked or not. The receipt has the status, document ID, title, show, duration, chapter count, transcript line count and any warnings, and it's what `chapterize --wait` prints. The CLI depends on these keys, so add new ones all you want, but never rename the existing ones.
- The inbox is Mac only. Its entitlement is in `ChapterPod-macOS.entitlements`, and the tests are in `ChapterPodTests/InboxServiceTests.swift` and `InboxShowMatcherTests.swift`.

One gotcha: if you build the app under your own team, the app group ID changes and the released CLI won't be able to find your build's inbox. To pair them up, build the CLI from its repo with your group ID.

## Building

You'll need Xcode 27 and an Apple silicon Mac. The app itself runs on iOS 26, iPadOS 26 and macOS 26 or later. It compiles against the 27 SDKs and checks `#available` before touching anything newer than 26.

1. Clone the repo and open `ChapterPod.xcodeproj`. ChapterPod was the app's original name, and the project never got renamed.
2. On the Mac, you can optionally run `scripts/build_ffmpeg.sh` once. It downloads the FFmpeg source and builds static `ffmpeg` and `ffprobe` binaries (about 2.5 MB each) into `Vendor/ffmpeg/`. It takes a few minutes. If you skip it, the Mac app still builds just fine and Enhance Audio simply hides itself.
3. Set up signing for your own team. In each target's Signing & Capabilities, pick your team and change these:
   - The bundle identifier, `birchtree.ChapterPod`.
   - The iCloud container, `iCloud.birchtree.ChapterPod`. The app works fine without iCloud, sync just stays off.
   - On the Mac, the app group `ZPU7B69KH3.birchtree.ChapterPod`, and `InboxService.appGroupID` to match it.
4. Build and run the `ChapterPod` scheme on a simulator, a device, or My Mac.

Or from the command line:

```sh
xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' build
```

If Xcode 27 is still a beta on your Mac, stick `DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer` in front of that.

There's also a `ChapterizeDirect` scheme. It's the same app with [Sparkle](https://sparkle-project.org) added for updates, and it's what the Mac download on the releases page is built from. The App Store version comes from the `ChapterPod` scheme and has no updater in it. You don't need `ChapterizeDirect` unless you're working on the update flow.

### Tests

The unit tests in `ChapterPodTests/` are a mix of Swift Testing and XCTest. Run them on macOS or an iOS 27 simulator. On an iOS 26 simulator the test host crashes before a single test runs (fun!).

```sh
xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod \
  -destination 'platform=macOS' -only-testing:ChapterPodTests
```

`ChapterPodTests/Fixtures/` has a bunch of tiny MP3s with real ID3 tags from Final Cut Pro, ffmpeg, Voice Memos and other tools, and the tests import and re-export every one of them. If a file from some app won't import or export correctly, a fixture made from it is honestly the most useful bug report you could send me.

## How the code is organized

The Mac and iOS apps have their own interfaces, but they share one model and one set of services underneath.

| Path | Contents |
| --- | --- |
| `ChapterPod/iOSApp/` | iPhone and iPad interface, in SwiftUI |
| `ChapterPod/MacApp/` | Mac interface, in AppKit with some hosted SwiftUI |
| `ChapterPod/Views/` | Shared views, plus the older SwiftUI interface you can still switch to from the Mac's app menu |
| `ChapterPod/AppState.swift`, `DocumentState.swift` | App-wide state and per-episode state |
| `ChapterPod/Editing/` | `EpisodeEditor`, which every edit goes through so it can be undone |
| `ChapterPod/Services/` | Playback, conversion, transcription, feeds, AI chapters and the CLI inbox |
| `ChapterPod/Services/ID3/` | The app's own ID3 reader and writer. It reads v2.2 through v2.4 and writes v2.3. |
| `ChapterPod/Sync/` | iCloud sync, built on `CKSyncEngine` |
| `ChapterPod/Intents/` | App Intents for Siri, Shortcuts and Spotlight |
| `AudioLevelerCore/` | Local Swift package with the Mac audio enhancement pipeline |
| `scripts/` | FFmpeg build, App Store screenshot tools and test fixture generation |
| `fastlane/` | TestFlight and App Store automation, store text and screenshots |

If you want the deep dive, read [`CLAUDE.md`](CLAUDE.md). It was written for coding agents, but it works just as well for humans. It covers the architecture, why things are built the way they are, and a whole lot of bugs I've already found the hard way.

## License

Chapterize is released under the [MIT License](LICENSE). That said, a few things in here aren't covered by it:

- `scripts/build_ffmpeg.sh` builds FFmpeg from source under the LGPL v2.1. The script records the exact version and configure flags, and it fails if the result would be a GPL or non-free build. The binaries aren't checked in.
- MP3 encoding uses [FLAME](https://github.com/marcoarment/flame), a version of the LAME encoder tuned for podcasts, under the GNU Library General Public License. Its source is vendored in `FlameEncoder/`.
- `AudioLevelerCore/Sources/AudioLevelerCore/Resources/bd.rnnn` is a pretrained RNNoise model with its own license.
- The demo content in `ChapterPod/ScreenshotDemo/` (episode audio, artwork, chapter art and show data) comes from my podcasts *Comfort Zone* and *A Better Computer*, and it belongs to those shows. It's only here so the app's screenshot mode works, so please don't reuse it.
- The Chapterize name and icon belong to the App Store app. If you ship your own build, please give it its own name and icon.

Bug reports are always welcome. Have fun poking around!
