# Waveform Visualization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove subtitles from video export and replace with a real-time audio waveform visualization (rounded pillars) driven by pre-analyzed RMS audio levels.

**Architecture:** Pre-analyze audio into per-frame RMS levels (`AudioLevelExtractor`), pass the levels array to `VideoFrameRenderer` which draws 16 rounded-rect bars per frame. Subtitle removal touches 6 files; waveform addition creates 1 new file and modifies 3 existing ones.

**Tech Stack:** AVFoundation (audio analysis), Core Graphics (bar rendering), existing VideoFrameRenderer pattern.

---

### Task 1: Remove subtitles from video export pipeline

Remove all subtitle references from the video export flow. Subtitles remain in the app for SRT/transcript features.

**Files:**
- Modify: `ChapterPod/Models/VideoConfiguration.swift` — remove `includeSubtitles`
- Modify: `ChapterPod/AppState.swift:288-322` — remove subtitle passing
- Modify: `ChapterPod/Services/VideoExportService.swift:35-42` — remove `subtitles` parameter
- Modify: `ChapterPod/Services/VideoFrameRenderer.swift` — remove `subtitles` property, `drawSubtitleInline`, `activeSubtitle`, subtitle code from `drawRightPanel`
- Modify: `ChapterPod/Views/VideoExportView.swift` — remove subtitles toggle, stop passing subtitles to preview

- [ ] **Step 1: Remove `includeSubtitles` from VideoConfiguration**

In `ChapterPod/Models/VideoConfiguration.swift`:
- Delete `var includeSubtitles: Bool` from the struct (line 44)
- Update `default` static to remove `includeSubtitles: true` (line 108)

- [ ] **Step 2: Remove subtitles from VideoExportService.export()**

In `ChapterPod/Services/VideoExportService.swift`:
- Remove `subtitles: [Subtitle],` parameter from the `export()` function signature (line 37)
- Change line 132 from `VideoFrameRenderer(episode: episode, subtitles: subtitles, config: configuration)` to `VideoFrameRenderer(episode: episode, config: configuration)`

- [ ] **Step 3: Remove subtitles from VideoFrameRenderer**

In `ChapterPod/Services/VideoFrameRenderer.swift`:
- Remove `let subtitles: [Subtitle]` property (line 17)
- Remove `subtitles` from init parameter and `self.subtitles = subtitles` (line 33-35)
- In `drawRightPanel`: delete the subtitle measurement block (lines 215-227: `let subtitle = activeSubtitle...` through `subtitleAreaHeight = 0`)
- In `drawRightPanel`: delete the subtitle drawing block (lines 277-281: `if let subtitle = subtitle {` through closing brace)
- Delete entire `drawSubtitleInline` method (lines 477-509)
- Delete entire `activeSubtitle` method (lines 511-527)

- [ ] **Step 4: Remove subtitles from AppState.startVideoExport**

In `ChapterPod/AppState.swift`:
- Delete `let subtitles = config.includeSubtitles ? generatedSubtitles : []` (line 297)
- Remove `subtitles: subtitles,` from the `VideoExportService.export()` call (line 304)

- [ ] **Step 5: Remove subtitles from VideoExportView**

In `ChapterPod/Views/VideoExportView.swift`:
- Change `previewSection` to pass empty subtitles: replace `subtitles: config.includeSubtitles ? appState.generatedSubtitles : [],` with `subtitles: [],`
  (We'll remove the subtitles param from the preview mockup entirely in a later task when we add the waveform preview)
- Remove the subtitles toggle from `settingsSection` — delete the entire `if appState.generatedSubtitles.isEmpty` / `else` block in the bottom row, leaving just the accent color cell as standalone (no `HStack`/`else` wrapper)

- [ ] **Step 6: Commit**

```bash
git add ChapterPod/Models/VideoConfiguration.swift ChapterPod/Services/VideoExportService.swift ChapterPod/Services/VideoFrameRenderer.swift ChapterPod/AppState.swift ChapterPod/Views/VideoExportView.swift
git commit -m "Remove subtitles from video export pipeline"
```

---

### Task 2: Create AudioLevelExtractor service

**Files:**
- Create: `ChapterPod/Services/AudioLevelExtractor.swift`

- [ ] **Step 1: Create AudioLevelExtractor.swift**

Create `ChapterPod/Services/AudioLevelExtractor.swift`:

```swift
//
//  AudioLevelExtractor.swift
//  ChapterPod
//

import AVFoundation

/// Pre-analyzes an audio file and returns per-frame RMS volume levels.
struct AudioLevelExtractor {

    /// Extracts RMS audio levels for each video frame.
    /// - Parameters:
    ///   - url: Audio file URL
    ///   - fps: Video frame rate (e.g. 30)
    /// - Returns: Array of normalized RMS levels (0.0–1.0), one per video frame
    static func extract(from url: URL, fps: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds

        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            return []
        }

        let sampleRate: Double = 44100
        let channelCount = 2
        let reader = try AVAssetReader(asset: asset)

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        reader.startReading()

        let totalFrames = Int(durationSeconds * Double(fps))
        let samplesPerFrame = Int(sampleRate) / fps  // samples per channel per frame
        var levels: [Float] = []
        levels.reserveCapacity(totalFrames)

        var sampleBuffer: [Int16] = []
        let samplesNeededPerFrame = samplesPerFrame * channelCount

        while let buffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(buffer) else { continue }

            let length = CMBlockBufferGetDataLength(blockBuffer)
            let sampleCount = length / MemoryLayout<Int16>.size
            var rawSamples = [Int16](repeating: 0, count: sampleCount)
            CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &rawSamples)

            sampleBuffer.append(contentsOf: rawSamples)

            // Process complete frames
            while sampleBuffer.count >= samplesNeededPerFrame {
                let frameSamples = Array(sampleBuffer.prefix(samplesNeededPerFrame))
                sampleBuffer.removeFirst(samplesNeededPerFrame)

                // Compute RMS
                var sumSquares: Float = 0
                for sample in frameSamples {
                    let normalized = Float(sample) / Float(Int16.max)
                    sumSquares += normalized * normalized
                }
                let rms = sqrt(sumSquares / Float(frameSamples.count))
                levels.append(rms)
            }
        }

        // Process any remaining samples as a partial frame
        if !sampleBuffer.isEmpty && levels.count < totalFrames {
            var sumSquares: Float = 0
            for sample in sampleBuffer {
                let normalized = Float(sample) / Float(Int16.max)
                sumSquares += normalized * normalized
            }
            let rms = sqrt(sumSquares / Float(sampleBuffer.count))
            levels.append(rms)
        }

        // Pad to totalFrames if needed (silence at end)
        while levels.count < totalFrames {
            levels.append(0)
        }

        // Normalize to 0.0–1.0 range based on peak
        let peak = levels.max() ?? 1.0
        if peak > 0 {
            for i in levels.indices {
                levels[i] = levels[i] / peak
            }
        }

        return levels
    }
}
```

- [ ] **Step 2: Add file to Xcode project**

The file needs to be in the `ChapterPod/Services/` directory. Since this is an Xcode project, the user will need to add it to the project if it's not auto-discovered.

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Services/AudioLevelExtractor.swift
git commit -m "Add AudioLevelExtractor service for per-frame RMS analysis"
```

---

### Task 3: Integrate waveform into VideoFrameRenderer

**Files:**
- Modify: `ChapterPod/Services/VideoFrameRenderer.swift` — add `audioLevels`, `drawWaveform`
- Modify: `ChapterPod/Services/VideoExportService.swift` — call extractor, pass levels

- [ ] **Step 1: Add audioLevels to VideoFrameRenderer**

In `ChapterPod/Services/VideoFrameRenderer.swift`:

Add property after `config`:
```swift
let audioLevels: [Float]
```

Update init signature and body:
```swift
init(episode: Episode, config: VideoConfiguration, audioLevels: [Float]) {
    self.episode = episode
    self.config = config
    self.audioLevels = audioLevels
    // ... rest unchanged
}
```

- [ ] **Step 2: Add drawWaveform method**

Add after the progress bar section in VideoFrameRenderer:

```swift
// MARK: - Waveform

private func drawWaveform(in context: CGContext, currentTime: TimeInterval,
                           x: CGFloat, y: CGFloat, width: CGFloat, height waveHeight: CGFloat) {
    let barCount = 16
    let barSpacing = 3.0 * scale
    let barCornerRadius = 4.0 * scale
    let minBarHeight = 4.0 * scale
    let totalSpacing = barSpacing * CGFloat(barCount - 1)
    let barWidth = (width - totalSpacing) / CGFloat(barCount)

    let fps = 30
    let frameIndex = Int(currentTime * Double(fps))

    for i in 0..<barCount {
        // Each bar samples a slightly different offset for organic variation
        let sampleIndex = frameIndex + i - barCount / 2
        let clampedIndex = max(0, min(audioLevels.count - 1, sampleIndex))
        let level = audioLevels.isEmpty ? Float(0) : audioLevels[clampedIndex]

        let barHeight = max(minBarHeight, CGFloat(level) * waveHeight)
        let barX = x + CGFloat(i) * (barWidth + barSpacing)
        let barY = y + (waveHeight - barHeight)  // grow from bottom

        // Draw bar with gradient: full accent at bottom, lighter at top
        let barRect = CGRect(x: barX, y: barY, width: barWidth, height: barHeight)
        let barPath = CGPath(roundedRect: barRect, cornerWidth: barCornerRadius, cornerHeight: barCornerRadius, transform: nil)

        // Base color (full accent)
        context.saveGState()
        context.addPath(barPath)
        context.clip()

        // Gradient from accent (bottom) to accent with lower opacity (top)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let accent = config.accentColor
        let bottomColor = CGColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1.0)
        let topColor = CGColor(red: min(accent.red + 0.2, 1.0), green: min(accent.green + 0.2, 1.0), blue: min(accent.blue + 0.2, 1.0), alpha: 0.7)

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [bottomColor, topColor] as CFArray, locations: [0, 1]) {
            // In our flipped coordinate system, "bottom" of bar is at barY + barHeight, "top" is at barY
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: barX, y: barY + barHeight),
                                       end: CGPoint(x: barX, y: barY),
                                       options: [])
        }
        context.restoreGState()
    }
}
```

- [ ] **Step 3: Integrate waveform into drawRightPanel**

In `drawRightPanel`, add the waveform between chapters and the progress bar. In the **measure pass**, add after the chapters block:

```swift
// Waveform
let waveformHeight = 60.0 * scale
totalHeight += spacing // gap before waveform
totalHeight += waveformHeight
```

In the **draw pass**, add after chapters drawing and before progress bar:

```swift
// Waveform
currentY += spacing
drawWaveform(in: context, currentTime: currentTime,
             x: panelX, y: currentY,
             width: panelWidth, height: waveformHeight)
currentY += waveformHeight
```

- [ ] **Step 4: Update VideoExportService to extract levels and pass to renderer**

In `ChapterPod/Services/VideoExportService.swift`:

After `let fps = 30` (line 56), add:
```swift
// Pre-analyze audio levels for waveform
let audioLevels = try await AudioLevelExtractor.extract(from: audioSourceURL, fps: fps)
```

Update the renderer creation (line 132) to:
```swift
let renderer = VideoFrameRenderer(episode: episode, config: configuration, audioLevels: audioLevels)
```

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Services/VideoFrameRenderer.swift ChapterPod/Services/VideoExportService.swift
git commit -m "Add real-time waveform visualization to video frames"
```

---

### Task 4: Update preview mockup with static waveform

**Files:**
- Modify: `ChapterPod/Views/VideoExportView.swift` — update `VideoPreviewMockup`

- [ ] **Step 1: Remove subtitles parameter from VideoPreviewMockup**

In `VideoPreviewMockup` struct:
- Remove `let subtitles: [Subtitle]` property
- Remove `subtitleLabel` view
- Remove `if !subtitles.isEmpty { subtitleLabel }` from `rightPanel`

Update the call site in `previewSection` to remove the `subtitles` parameter:
```swift
VideoPreviewMockup(
    episode: appState.currentEpisode,
    config: config
)
```

- [ ] **Step 2: Add static waveform preview to VideoPreviewMockup**

Add a new computed property to `VideoPreviewMockup`:

```swift
// MARK: - Waveform Preview

private var waveformPreview: some View {
    HStack(alignment: .bottom, spacing: 2) {
        // 16 bars at predetermined heights to suggest the waveform
        let heights: [CGFloat] = [0.3, 0.5, 0.7, 0.9, 0.6, 0.8, 1.0, 0.7,
                                   0.5, 0.9, 0.8, 0.6, 1.0, 0.7, 0.4, 0.6]
        ForEach(0..<16, id: \.self) { i in
            RoundedRectangle(cornerRadius: 2)
                .fill(
                    LinearGradient(
                        colors: [accent, accent.opacity(0.5)],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                )
                .frame(height: max(2, 30 * heights[i]))
        }
    }
    .frame(height: 30)
}
```

Add `waveformPreview` to the `rightPanel` VStack, between the chapter list / progress bar:

```swift
// Waveform
waveformPreview

// Progress bar
progressBarPreview
```

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/VideoExportView.swift
git commit -m "Add static waveform preview to export mockup, remove subtitle references"
```
