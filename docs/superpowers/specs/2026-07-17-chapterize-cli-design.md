# Chapterize CLI design

Date: 2026-07-17
Status: Approved

## Goal

A standalone `chapterize` command-line tool that loads audio files (with
optional SRT/VTT subtitle files) into the Chapterize Mac app as new
documents, and can open the app. This lets users build automations such as:
transcribe an episode with quicksubs, then hand the audio and subtitles to
Chapterize in one step.

Chapter text import was considered and deliberately dropped from v1.

## Architecture

Two pieces, shipped in two places:

1. **`chapterize` CLI**: a Swift package in a new repo
   (`mattbirchler/chapterize`), mirroring the quicksubs pattern. Distributed
   as a notarized binary zip attached to GitHub releases, installed via a new
   `Formula/chapterize.rb` in `mattbirchler/homebrew-tap`.
2. **App-side inbox ingestion** (this repo): a new `InboxService` in the
   Chapterize app, macOS only (`#if os(macOS)`), that ingests documents the
   CLI stages.

The CLI never links against or embeds anything from the app. The contract
between the two is a folder of files plus a small JSON manifest (the
"handoff protocol" below).

## CLI interface

```
chapterize episode.mp3                  # load into app, then open app
chapterize ep.mp3 -s ep.srt             # load with explicit subtitle file
chapterize a.mp3 b.mp3                  # two documents, one command
chapterize ep.mp3 --no-open             # stage only, don't open the app
chapterize --open                       # just open the app, load nothing
```

- **Accepted audio**: mp3, m4a, mp4, m4b, wav, wave, aif, aiff. These are exactly the
  formats the app accepts; format conversion happens in-app after ingestion,
  the same as a drag-and-drop import.
- **Accepted subtitles**: srt, vtt.
- `-s`/`--subtitles` is valid only when exactly one audio file is given
  (usage error otherwise).
- **Sidecar auto-pairing**: for any audio file without an explicit `-s`, the
  CLI looks for a subtitle file with the same basename in the same directory
  (`ep.mp3` pairs with `ep.srt`, else `ep.vtt`). `--no-auto-subs` disables
  this.
- **Show metadata**: no flags needed. The app's existing Show Profile
  filename matching runs during ingestion because the original filename is
  preserved through the handoff.
- **Output conventions** (matching quicksubs): progress to stderr, results
  to stdout, `--json` for a machine-readable summary, `-q` for quiet.
- **Exit codes**: 0 success, 1 bad input or usage error, 2 handoff failure
  (for example, the app is not installed).
- **No purchase gating**: importing is free in the app, so the CLI is fully
  ungated.
- All user-facing CLI text (help, errors, JSON keys aside) avoids em dashes,
  per project writing rules.

## Handoff protocol

The CLI stages files in an app group container that both the unsandboxed CLI
and the sandboxed app can reach. This works even if the app has never been
launched (the CLI creates the directories) and regardless of sandboxing.

```
~/Library/Group Containers/ZPU7B69KH3.birchtree.ChapterPod/Inbox/
└── <UUID>/                 # one folder per document drop
    ├── episode.mp3         # copied, original filename preserved
    ├── episode.srt         # optional
    └── manifest.json       # written LAST; acts as the "drop complete" marker
```

`manifest.json` fields:

- `schemaVersion` (int, starts at 1)
- `audioFilename` (string)
- `subtitleFilename` (string or null)
- `sourcePath` (string; original path of the audio file, for display)
- `cliVersion` (string)
- `createdAt` (ISO 8601 string)

Writing the manifest last guarantees the app never ingests a half-copied
drop. In addition, because a directory watcher on `Inbox/` only fires for
changes to direct children, the CLI assembles each drop in a sibling
`Staging/<UUID>/` folder first and atomically renames it into
`Inbox/<UUID>/` once complete. Every watcher event therefore corresponds
to a finished drop. The app prunes `Staging/` leftovers older than an hour
at launch (abandoned by a crashed CLI run).

CLI flow per invocation:

1. Validate the app is installed (lookup by bundle ID
   `birchtree.ChapterPod` via NSWorkspace). Fail fast with exit 2 before
   copying anything if it is missing.
2. Validate all input files exist and have accepted extensions (exit 1).
3. For each audio file: create `Inbox/<UUID>/`, copy audio, copy subtitle
   if any, then write `manifest.json`.
4. Unless `--no-open`, launch the app by bundle ID.

`chapterize --open` skips staging entirely and just launches the app.

## App-side ingestion (this repo)

New `InboxService`, macOS only:

- The app gains the app group entitlement
  `ZPU7B69KH3.birchtree.ChapterPod` (macOS target only).
- **When it scans**: at launch after session restore; while running via a
  `DispatchSource` directory watcher on the Inbox folder; and on app
  activation as a belt-and-braces re-scan.
- **Per complete drop** (folder containing `manifest.json`):
  1. `AppState.addDocument` then `DocumentState.loadAudioFile` with the
     staged audio file. This is the same path as a drag-in, so conversion,
     Show Profile matching, and session persistence all behave identically.
  2. Wait until the document finishes loading and any background format
     conversion completes (conversion reads from the original source file,
     so the drop folder cannot be deleted while it runs).
  3. If the manifest names a subtitle file, import it into the new document
     (same code path as SRT/VTT file import).
  4. Delete the drop folder.
- Malformed or incomplete-looking drops with a manifest that fails to parse
  are deleted with a logged warning; folders without a manifest are left
  alone (a copy may still be in progress).
- The last ingested document becomes the selected tab, so the app opens
  showing what was just sent.

### Sequencing

The app-side change ships in a normal app update. Until users have that
version, the CLI stages successfully but nothing ingests. The CLI README and
release notes state the minimum required app version.

## Testing

- **CLI repo** (swift-testing): argument validation, sidecar pairing rules,
  manifest encoding, staging logic against a temp directory standing in for
  the group container.
- **App repo** (`ChapterPodTests`, XCTest, following existing DocumentState
  test patterns): manifest parsing, inbox scan and ingest logic pointed at a
  temp inbox directory.

## Distribution

- Release script in the CLI repo: build a universal binary (arm64 +
  x86_64), codesign, notarize, zip, create a GitHub release with
  human-written release notes.
- `Formula/chapterize.rb` in the tap, modeled on `quicksubs.rb`:
  `depends_on macos: :tahoe`, sha256 of the release zip, `--help` smoke
  test.
