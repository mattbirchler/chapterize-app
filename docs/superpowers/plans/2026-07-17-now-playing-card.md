# Now Playing Card Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the docked player bar with a floating glass Now Playing card: waveform scrubber with tap-to-seek/snap/hover, chapter menu, playback speed, one player surface on all platforms.

**Architecture:** Pure waveform math lives in a new `WaveformService` enum (testable). `DocumentState` owns the waveform pipeline (extract at 1 fps via the existing `AudioLevelExtractor`, downsample to 300 bars, cache as `waveform.json` in the document working directory). `AudioPlayerService` gains a persisted `playbackRate`. Two new views (`WaveformScrubberView`, `NowPlayingCard`) replace `PlayerControlsView` and `iPhonePlaybackButtonsView`; the card attaches to `EpisodeEditorView` via `safeAreaInset(edge: .bottom)` so it spans the full editor in every layout.

**Tech Stack:** SwiftUI (iOS/macOS 26), AVFoundation, swift-testing. Filesystem-synchronized Xcode groups: adding/deleting `.swift` files on disk is enough.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-17-now-playing-card-design.md`
- No em dashes in user-facing text.
- Branch: `now-playing-bar`. Every commit must build: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
- CLI `xcodebuild test` is broken project-wide (pre-existing TEST_HOST mismatch), so test files are compile-verified by the build and run by the user in Xcode.
- `DocumentState`, `AppState`, `AudioPlayerService` are `@MainActor`.
- Waveform bar count: 300. Snap threshold: 8 points converted to seconds at the scrubber's current width.

---

### Task 1: WaveformService helpers + tests

**Files:**
- Create: `ChapterPod/Services/WaveformService.swift`
- Test: `ChapterPodTests/WaveformServiceTests.swift`

**Interfaces:**
- Consumes: `Chapter` (`startTime: TimeInterval`).
- Produces: `WaveformService.barCount: Int`, `WaveformService.downsample(_:to:) -> [Float]`, `WaveformService.snappedTime(_:chapters:threshold:) -> TimeInterval`. Tasks 3 and 4 call these exact names.

- [ ] **Step 1: Write the tests**

```swift
//
//  WaveformServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import ChapterPod

struct WaveformServiceTests {

    // MARK: - Downsampling

    @Test func downsampleEmptyInput() {
        #expect(WaveformService.downsample([], to: 300).isEmpty)
    }

    @Test func downsampleProducesRequestedBarCount() {
        let levels = (0..<7200).map { Float($0 % 100) / 100 }
        #expect(WaveformService.downsample(levels, to: 300).count == 300)
    }

    @Test func downsampleTakesBucketMaxima() {
        // 4 buckets of 2: maxima are 0.5, 1.0, 0.25, 0.75; normalized by peak 1.0
        let levels: [Float] = [0.5, 0.1, 1.0, 0.2, 0.25, 0.1, 0.75, 0.3]
        let bars = WaveformService.downsample(levels, to: 4)
        #expect(bars == [0.5, 1.0, 0.25, 0.75])
    }

    @Test func downsampleNormalizesToPeak() {
        let bars = WaveformService.downsample([0.2, 0.4], to: 2)
        #expect(bars == [0.5, 1.0])
    }

    @Test func downsampleShorterThanBarCountKeepsAllLevels() {
        let bars = WaveformService.downsample([0.1, 0.2], to: 300)
        #expect(bars.count == 2)
    }

    // MARK: - Snap to chapter

    @Test func snapsToNearbyChapterStart() {
        let chapters = [Chapter(startTime: 120, title: "A"), Chapter(startTime: 300, title: "B")]
        #expect(WaveformService.snappedTime(118, chapters: chapters, threshold: 5) == 120)
    }

    @Test func doesNotSnapBeyondThreshold() {
        let chapters = [Chapter(startTime: 120, title: "A")]
        #expect(WaveformService.snappedTime(110, chapters: chapters, threshold: 5) == 110)
    }

    @Test func snapsToNearestOfSeveralChapters() {
        let chapters = [Chapter(startTime: 100, title: "A"), Chapter(startTime: 108, title: "B")]
        #expect(WaveformService.snappedTime(105, chapters: chapters, threshold: 10) == 108)
    }

    @Test func noChaptersReturnsTimeUnchanged() {
        #expect(WaveformService.snappedTime(42, chapters: [], threshold: 5) == 42)
    }
}
```

- [ ] **Step 2: Write the implementation**

```swift
//
//  WaveformService.swift
//  ChapterPod
//

import Foundation

/// Pure helpers for the Now Playing card's waveform scrubber
enum WaveformService {
    /// Number of bars the scrubber renders
    static let barCount = 300

    /// Downsamples raw RMS levels into `barCount` buckets by taking each
    /// bucket's maximum, re-normalized so the tallest bar is 1.0
    static func downsample(_ levels: [Float], to barCount: Int = WaveformService.barCount) -> [Float] {
        guard !levels.isEmpty, barCount > 0 else { return [] }
        guard levels.count > barCount else { return normalize(levels) }

        var bars: [Float] = []
        bars.reserveCapacity(barCount)
        for i in 0..<barCount {
            let start = i * levels.count / barCount
            let end = max(start + 1, (i + 1) * levels.count / barCount)
            bars.append(levels[start..<min(end, levels.count)].max() ?? 0)
        }
        return normalize(bars)
    }

    /// Returns the start time of the chapter within `threshold` seconds of
    /// `time`, or `time` unchanged when none is close enough
    static func snappedTime(_ time: TimeInterval, chapters: [Chapter], threshold: TimeInterval) -> TimeInterval {
        guard threshold > 0,
              let nearest = chapters.min(by: { abs($0.startTime - time) < abs($1.startTime - time) }),
              abs(nearest.startTime - time) <= threshold else {
            return time
        }
        return nearest.startTime
    }

    private static func normalize(_ levels: [Float]) -> [Float] {
        guard let peak = levels.max(), peak > 0 else { return levels }
        return levels.map { $0 / peak }
    }
}
```

- [ ] **Step 3: Build to verify both files compile**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED. (Tests run in Xcode by the user; CLI test hosting is broken project-wide.)

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Services/WaveformService.swift ChapterPodTests/WaveformServiceTests.swift
git commit -m "Add waveform downsampling and chapter snap helpers"
```

### Task 2: Playback speed in AudioPlayerService

**Files:**
- Modify: `ChapterPod/Services/AudioPlayerService.swift`

**Interfaces:**
- Produces: `audioPlayer.playbackRate: Float` (published, persisted). Task 5's speed menu reads and writes it.

- [ ] **Step 1: Add the property**

Below the `duration` property (line 18), add:

```swift
    /// Playback speed multiplier, persisted globally across launches
    @Published var playbackRate: Float {
        didSet {
            UserDefaults.standard.set(playbackRate, forKey: "playbackRate")
            if isPlaying {
                player?.rate = playbackRate
            }
            updateNowPlayingInfo()
        }
    }
```

In `init()`, before the two setup calls, add:

```swift
        let storedRate = UserDefaults.standard.float(forKey: "playbackRate")
        playbackRate = storedRate > 0 ? storedRate : 1.0
```

- [ ] **Step 2: Apply the rate on play and report it to Now Playing**

In `play()`, replace `player?.play()` with:

```swift
        player?.rate = playbackRate
```

In `updateNowPlayingInfo()`, replace the `MPNowPlayingInfoPropertyPlaybackRate` line with:

```swift
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackRate) : 0.0
```

- [ ] **Step 3: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Services/AudioPlayerService.swift
git commit -m "Add persisted playback speed to the audio player"
```

### Task 3: Waveform pipeline in DocumentState + AppState forwarding

**Files:**
- Modify: `ChapterPod/DocumentState.swift`
- Modify: `ChapterPod/AppState.swift`

**Interfaces:**
- Consumes: `WaveformService.downsample` (Task 1), `AudioLevelExtractor.extract(from:fps:)` (existing).
- Produces: `DocumentState.waveformLevels: [Float]?` (published), `DocumentState.prepareWaveform()`, `AppState.waveformLevels: [Float]?`. Task 5 reads `appState.waveformLevels`.

- [ ] **Step 1: Add state and cache URL to `DocumentState`**

Next to `pendingChapterTime` (line 55), add:

```swift
    /// Downsampled waveform bars for the Now Playing scrubber; nil while
    /// unavailable (not yet computed, or file still converting)
    @Published var waveformLevels: [Float]?
```

Next to the other task handles (line 62), add:

```swift
    private var waveformTask: Task<Void, Never>?
```

Next to `subtitlesURL` (line 83), add:

```swift
    private var waveformURL: URL {
        workingDirectory.appendingPathComponent("waveform.json")
    }
```

- [ ] **Step 2: Add `prepareWaveform()`**

Add after `restoreSession()`'s closing brace:

```swift
    // MARK: - Waveform

    /// Loads the cached waveform for the working MP3, or extracts and caches
    /// it in the background. Safe to call repeatedly.
    func prepareWaveform() {
        waveformTask?.cancel()

        if let data = try? Data(contentsOf: waveformURL),
           let cached = try? JSONDecoder().decode([Float].self, from: data),
           !cached.isEmpty {
            waveformLevels = cached
            return
        }

        let audioURL = workingMP3URL
        let cacheURL = waveformURL
        waveformTask = Task { [weak self] in
            guard let raw = try? await AudioLevelExtractor.extract(from: audioURL, fps: 1),
                  !raw.isEmpty, !Task.isCancelled else { return }
            let bars = WaveformService.downsample(raw)
            if let data = try? JSONEncoder().encode(bars) {
                try? data.write(to: cacheURL)
            }
            self?.waveformLevels = bars
        }
    }
```

- [ ] **Step 3: Wire up the trigger points**

- In `loadAudioFile`, right after `conversionTask = nil` (line 307), add:

```swift
        waveformTask?.cancel()
        waveformLevels = nil
```

- In `loadAudioFile`'s non-conversion path, after `saveSession(originalFileName: originalName)` (line 370), add:

```swift
                prepareWaveform()
```

- In `performBackgroundConversion`, after `saveSession(originalFileName: fileName)` (line 422), add:

```swift
            prepareWaveform()
```

- In `restoreSession`, after the episode is assigned and restore succeeds (right after `originalFileName = session.originalFileName`), add:

```swift
            prepareWaveform()
```

- [ ] **Step 4: Forward from `AppState`**

Next to the `pendingChapterTime` forwarding (line 380), add:

```swift
    var waveformLevels: [Float]? {
        selectedDocument?.waveformLevels
    }
```

- [ ] **Step 5: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 6: Commit**

```bash
git add ChapterPod/DocumentState.swift ChapterPod/AppState.swift
git commit -m "Compute and cache per-document waveform levels"
```

### Task 4: WaveformScrubberView

**Files:**
- Create: `ChapterPod/Views/WaveformScrubberView.swift`

**Interfaces:**
- Consumes: `WaveformService.snappedTime` (Task 1), `TimeFormatter.string(from:)` (existing), `Chapter`.
- Produces: `WaveformScrubberView(levels:chapters:duration:currentTime:onSeek:)`. Task 5 instantiates it with exactly these parameters.

- [ ] **Step 1: Write the view**

```swift
//
//  WaveformScrubberView.swift
//  ChapterPod
//

import SwiftUI

/// Waveform timeline for the Now Playing card: bars tinted by progress,
/// chapter boundary markers, absolute tap/drag seeking with snap-to-chapter,
/// and a hover tooltip on macOS
struct WaveformScrubberView: View {
    let levels: [Float]?
    let chapters: [Chapter]
    let duration: TimeInterval
    let currentTime: TimeInterval
    let onSeek: (TimeInterval) -> Void

    @State private var isDragging = false
    #if os(macOS)
    @State private var hoverLocation: CGPoint?
    #endif

    /// Snap distance in points, converted to seconds at the current width
    private static let snapPoints: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if let levels, !levels.isEmpty {
                    bars(levels: levels, size: geometry.size)
                        .transition(.opacity)
                } else {
                    placeholder(size: geometry.size)
                }

                chapterMarkers(size: geometry.size)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(seekGesture(width: geometry.size.width))
            #if os(macOS)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverLocation = point
                case .ended:
                    hoverLocation = nil
                }
            }
            .overlay(alignment: .topLeading) {
                hoverTooltip(size: geometry.size)
            }
            #endif
        }
        .frame(height: 44)
        .animation(.easeInOut(duration: 0.3), value: levels == nil)
        .disabled(duration <= 0)
    }

    // MARK: - Drawing

    private func bars(levels: [Float], size: CGSize) -> some View {
        Canvas { context, canvasSize in
            let progressX = progressWidth(for: canvasSize.width)
            let barWidth = canvasSize.width / CGFloat(levels.count)
            let drawnWidth = max(1, barWidth * 0.7)

            for (index, level) in levels.enumerated() {
                let x = CGFloat(index) * barWidth
                let height = max(2, CGFloat(level) * (canvasSize.height - 8))
                let rect = CGRect(
                    x: x,
                    y: (canvasSize.height - height) / 2,
                    width: drawnWidth,
                    height: height
                )
                let path = Path(roundedRect: rect, cornerRadius: drawnWidth / 2)
                let played = x <= progressX
                context.fill(path, with: .color(played ? Color.accentColor : Color.secondary.opacity(0.35)))
            }
        }
    }

    private func placeholder(size: CGSize) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 6)

            Capsule()
                .fill(Color.accentColor)
                .frame(width: progressWidth(for: size.width), height: 6)
        }
    }

    @ViewBuilder
    private func chapterMarkers(size: CGSize) -> some View {
        if duration > 0 {
            ForEach(chapters) { chapter in
                let position = chapter.startTime / duration
                if position > 0 && position < 1 {
                    RoundedRectangle(cornerRadius: 0.75)
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 1.5, height: size.height - 4)
                        .position(x: size.width * CGFloat(position), y: size.height / 2)
                }
            }
        }
    }

    // MARK: - Interaction

    private func seekGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                isDragging = true
                onSeek(time(atX: value.location.x, width: width))
            }
            .onEnded { value in
                isDragging = false
                let raw = time(atX: value.location.x, width: width)
                let threshold = Double(Self.snapPoints / max(width, 1)) * duration
                onSeek(WaveformService.snappedTime(raw, chapters: chapters, threshold: threshold))
            }
    }

    private func time(atX x: CGFloat, width: CGFloat) -> TimeInterval {
        guard duration > 0, width > 0 else { return 0 }
        let fraction = max(0, min(1, x / width))
        return Double(fraction) * duration
    }

    private func progressWidth(for totalWidth: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return totalWidth * CGFloat(max(0, min(1, currentTime / duration)))
    }

    // MARK: - Hover tooltip (macOS)

    #if os(macOS)
    @ViewBuilder
    private func hoverTooltip(size: CGSize) -> some View {
        if !isDragging, let hover = hoverLocation, duration > 0 {
            let hoverTime = time(atX: hover.x, width: size.width)
            let title = chapters
                .sorted { $0.startTime < $1.startTime }
                .last { $0.startTime <= hoverTime }?
                .title

            HStack(spacing: 4) {
                Text(TimeFormatter.string(from: hoverTime))
                    .monospacedDigit()
                if let title, !title.isEmpty {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(title)
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .frame(maxWidth: 260)
            .offset(x: min(max(0, hover.x - 60), size.width - 130), y: -26)
            .allowsHitTesting(false)
        }
    }
    #endif
}

#Preview {
    WaveformScrubberView(
        levels: (0..<300).map { _ in Float.random(in: 0.1...1) },
        chapters: [Chapter(startTime: 100, title: "Intro"), Chapter(startTime: 400, title: "Main")],
        duration: 600,
        currentTime: 150,
        onSeek: { _ in }
    )
    .padding()
}
```

- [ ] **Step 2: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/WaveformScrubberView.swift
git commit -m "Add waveform scrubber view"
```

### Task 5: NowPlayingCard, integration, delete old player views

**Files:**
- Create: `ChapterPod/Views/NowPlayingCard.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (editorStack + safeAreaInset)
- Delete: `ChapterPod/Views/PlayerControlsView.swift`, `ChapterPod/Views/iPhonePlaybackButtonsView.swift`

**Interfaces:**
- Consumes: `WaveformScrubberView` (Task 4), `appState.waveformLevels` (Task 3), `audioPlayer.playbackRate` (Task 2), existing transport methods, `pendingChapterTime`, `chapterOffset` app storage.
- Produces: `NowPlayingCard()` reading everything from environment objects.

- [ ] **Step 1: Write `NowPlayingCard`**

Layout: macOS and regular-width layouts get a single main row; compact iPhone splits into a scrubber row and a transport row so nothing is cramped. Footer is the chapter menu.

```swift
//
//  NowPlayingCard.swift
//  ChapterPod
//

import SwiftUI

/// Floating glass player card pinned above the bottom of the editor: transport,
/// waveform scrubber, playback speed, add-chapter, and a chapter jump menu
struct NowPlayingCard: View {
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var appState: AppState
    @AppStorage("chapterOffset") private var chapterOffset: Int = 0

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private static let speeds: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var chapters: [Chapter] {
        appState.currentEpisode?.chapters ?? []
    }

    private var sortedChapters: [Chapter] {
        chapters.sorted { $0.startTime < $1.startTime }
    }

    private var currentChapter: Chapter? {
        sortedChapters.last { $0.startTime <= audioPlayer.currentTime + 0.5 }
    }

    private var currentChapterIndex: Int? {
        guard let current = currentChapter else { return nil }
        return sortedChapters.firstIndex { $0.id == current.id }
    }

    private var useCompactLayout: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 8) {
            if useCompactLayout {
                scrubberRow
                HStack(spacing: 16) {
                    transportCluster
                    Spacer()
                    speedMenu
                    addChapterButton
                }
            } else {
                HStack(spacing: 16) {
                    transportCluster
                    scrubberRow
                    speedMenu
                    addChapterButton
                }
            }

            chapterMenu
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: - Pieces

    private var transportCluster: some View {
        HStack(spacing: 10) {
            Button {
                audioPlayer.skipToPreviousChapter(chapters: chapters)
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(chapters.isEmpty)
            .help("Previous chapter")

            Button {
                audioPlayer.skipBackward(15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .help("Back 15 seconds")

            Button {
                audioPlayer.togglePlayPause()
            } label: {
                Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .help(audioPlayer.isPlaying ? "Pause" : "Play")

            Button {
                audioPlayer.skipForward(30)
            } label: {
                Image(systemName: "goforward.30")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .help("Forward 30 seconds")

            Button {
                audioPlayer.skipToNextChapter(chapters: chapters)
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(chapters.isEmpty)
            .help("Next chapter")
        }
    }

    private var scrubberRow: some View {
        HStack(spacing: 12) {
            Text(TimeFormatter.string(from: audioPlayer.currentTime))
                .font(.system(.subheadline, design: .monospaced))

            WaveformScrubberView(
                levels: appState.waveformLevels,
                chapters: chapters,
                duration: audioPlayer.duration,
                currentTime: audioPlayer.currentTime,
                onSeek: { time in
                    audioPlayer.seek(to: time)
                }
            )

            Text("-" + TimeFormatter.string(from: max(0, audioPlayer.duration - audioPlayer.currentTime)))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var speedMenu: some View {
        Menu {
            ForEach(Self.speeds, id: \.self) { speed in
                Button {
                    audioPlayer.playbackRate = speed
                } label: {
                    if speed == audioPlayer.playbackRate {
                        Label(speedLabel(speed), systemImage: "checkmark")
                    } else {
                        Text(speedLabel(speed))
                    }
                }
            }
        } label: {
            Text(speedLabel(audioPlayer.playbackRate))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback speed")
    }

    private var addChapterButton: some View {
        Button {
            let offsetTime = max(0, audioPlayer.currentTime - Double(chapterOffset))
            appState.pendingChapterTime = offsetTime
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .help("Add chapter at current time")
    }

    @ViewBuilder
    private var chapterMenu: some View {
        if let index = currentChapterIndex, let chapter = currentChapter {
            Menu {
                ForEach(Array(sortedChapters.enumerated()), id: \.element.id) { position, item in
                    Button {
                        audioPlayer.seekAndPlay(to: item.startTime)
                    } label: {
                        Text("\(position + 1). \(item.title.isEmpty ? "Untitled" : item.title)")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text("\(index + 1) of \(chapters.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Jump to chapter")
        }
    }

    private func speedLabel(_ speed: Float) -> String {
        let formatted = speed.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", speed)
            : String(format: "%g", speed)
        return "\(formatted)x"
    }
}

#Preview {
    NowPlayingCard()
        .environmentObject(AudioPlayerService())
        .environmentObject({
            let state = AppState()
            state.currentEpisode = Episode(
                title: "Test Episode",
                chapters: [
                    Chapter(startTime: 0, title: "Introduction"),
                    Chapter(startTime: 120, title: "Main Topic")
                ]
            )
            return state
        }())
        .padding()
}
```

- [ ] **Step 2: Integrate into `EpisodeEditorView`**

In `editorStack`, delete the `PlayerControlsView()` call and its surrounding blank line (keep the header and the Divider), and delete the `iPhonePlaybackButtonsView()` block including its `#if os(iOS)` wrapper and comment. The stack becomes: header + Divider (when not hidden), `content()`, Divider, AddChapterView.

On the outer `VStack(spacing: 0)` in `body` (the one holding the conversion banner and layouts), attach after its closing brace, before `.onGeometryChange`:

```swift
            .safeAreaInset(edge: .bottom) {
                if appState.currentEpisode != nil {
                    NowPlayingCard()
                }
            }
```

- [ ] **Step 3: Delete the old player views**

First confirm nothing else references them:

Run: `grep -rn "PlayerControlsView\|iPhonePlaybackButtonsView" ChapterPod ChapterPodTests --include="*.swift" | grep -v "Views/PlayerControlsView.swift" | grep -v "Views/iPhonePlaybackButtonsView.swift"`
Expected: no matches (after Step 2).

```bash
rm ChapterPod/Views/PlayerControlsView.swift ChapterPod/Views/iPhonePlaybackButtonsView.swift
```

- [ ] **Step 4: Build to verify**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add -A ChapterPod/Views
git commit -m "Replace player bar with floating Now Playing card"
```

### Task 6: Full verification

**Files:** none new.

- [ ] **Step 1: iOS build**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED.

- [ ] **Step 2: Straggler scan**

Run: `grep -rn "PlayerControlsView\|iPhonePlaybackButtonsView" ChapterPod ChapterPodTests --include="*.swift"`
Expected: no matches.

- [ ] **Step 3: Commit any fixes**

Only if Steps 1-2 surfaced changes.
