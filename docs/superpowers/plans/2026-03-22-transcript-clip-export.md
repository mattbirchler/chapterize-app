# Transcript Clip Video Export — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Allow users to select transcript segments and export them as a short MP4 video with karaoke-style text highlighting.

**Architecture:** New export service + renderer (parallel to existing video export), new modal view with segment selector, clip export state in AppState. Reuses `VideoConfiguration` and `AudioLevelExtractor`. Full-width transcript-focused video layout (artwork bar on top, karaoke text center, waveform + progress bottom).

**Tech Stack:** SwiftUI, AVFoundation, Core Graphics, Core Text, CoreVideo

**Spec:** `docs/superpowers/specs/2026-03-22-transcript-clip-export-design.md`

---

## File Map

| Action | File | Responsibility |
|--------|------|----------------|
| Create | `Services/TranscriptClipRenderer.swift` | Core Graphics frame renderer for Layout B (karaoke transcript) |
| Create | `Services/TranscriptClipExportService.swift` | AVAssetWriter pipeline: audio trimming, parallel batch rendering, MP4 output |
| Create | `Views/TranscriptClipExportView.swift` | Modal sheet: segment selector, preview mockup, settings, export action |
| Modify | `AppState.swift` | Add clip export state, progress, start/cancel/reset methods |
| Modify | `Views/TranscriptChapterView.swift` | Add "Export Clip" toolbar button to present the modal |
| Modify | `Services/AnalyticsService.swift` | Add `.exportedClip` analytics action |

---

### Task 1: Add Clip Export State to AppState

**Files:**
- Modify: `ChapterPod/AppState.swift` (near line 32, the video export state section)
- Modify: `ChapterPod/Services/AnalyticsService.swift`

- [ ] **Step 1: Add the clip export state enum and properties**

Add directly after the `VideoExportState` enum and properties block (after line 42):

```swift
// MARK: - Clip Export State
@Published var clipExportState: ClipExportState = .idle
@Published var clipExportProgress: Double = 0
private var clipExportTask: Task<Void, Never>?

enum ClipExportState: Equatable {
    case idle
    case exporting
    case completed(URL)
    case failed(String)
}
```

- [ ] **Step 2: Add startClipExport method**

Add after the `resetVideoExport()` method (after line 336), before `clearWorkingDirectory()`:

```swift
// MARK: - Clip Export

func startClipExport(subtitles: [Subtitle], config: VideoConfiguration) {
    guard let episode = currentEpisode, let sourceURL = episode.sourceURL else {
        clipExportState = .failed("No audio file loaded")
        return
    }
    guard !subtitles.isEmpty else {
        clipExportState = .failed("No segments selected")
        return
    }

    clipExportState = .exporting
    clipExportProgress = 0

    let outputURL = workingDirectory.appendingPathComponent("clip_export.mp4")

    clipExportTask = Task {
        do {
            try await TranscriptClipExportService.export(
                episode: episode,
                subtitles: subtitles,
                configuration: config,
                audioSourceURL: sourceURL,
                destinationURL: outputURL
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    if progress > (self?.clipExportProgress ?? 0) {
                        self?.clipExportProgress = progress
                    }
                }
            }
            clipExportState = .completed(outputURL)
            AnalyticsService.logAction(.exportedClip)
        } catch {
            if !Task.isCancelled {
                clipExportState = .failed(error.localizedDescription)
            }
        }
    }
}

func cancelClipExport() {
    clipExportTask?.cancel()
    clipExportTask = nil
    clipExportState = .idle
    clipExportProgress = 0
    let exportURL = workingDirectory.appendingPathComponent("clip_export.mp4")
    try? FileManager.default.removeItem(at: exportURL)
}

func resetClipExport() {
    clipExportState = .idle
    clipExportProgress = 0
}
```

- [ ] **Step 3: Add cancelClipExport to closeEpisode**

In the `closeEpisode()` method (around line 275), add `cancelClipExport()` next to the existing `cancelVideoExport()` call.

- [ ] **Step 4: Add analytics action**

In `Services/AnalyticsService.swift`, add a new case in the `AnalyticsAction` enum:

```swift
case exportedClip = "exported_clip"
```

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/AppState.swift ChapterPod/Services/AnalyticsService.swift
git commit -m "Add clip export state management to AppState"
```

---

### Task 2: Create TranscriptClipRenderer

**Files:**
- Create: `ChapterPod/Services/TranscriptClipRenderer.swift`

This is the largest task. The renderer draws Layout B frames: top bar (artwork + title), center (karaoke transcript), bottom (waveform + progress). Modeled closely after `VideoFrameRenderer` but with a different layout.

- [ ] **Step 1: Create TranscriptClipRenderer with init and public renderFrame method**

Create `ChapterPod/Services/TranscriptClipRenderer.swift`:

```swift
//
//  TranscriptClipRenderer.swift
//  ChapterPod
//

import CoreGraphics
import CoreText
import ImageIO
import CoreVideo
import Foundation

/// Renders video frames for transcript clip export.
/// Layout B: top bar (artwork + title), center (karaoke transcript), bottom (waveform + progress).
struct TranscriptClipRenderer {
    let episode: Episode
    let subtitles: [Subtitle]
    let config: VideoConfiguration
    let audioLevels: [Float]
    let clipStartTime: TimeInterval
    let clipDuration: TimeInterval

    // Core Text attribute keys
    private static let ctFontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let ctColorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    private static let ctParagraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

    // Cached artwork CGImage
    private let artworkImage: CGImage?

    // Layout constants
    private let width: Int
    private let height: Int
    private let scale: CGFloat

    // Pre-created fonts
    private let showNameFont: CTFont
    private let titleFont: CTFont
    private let transcriptFont: CTFont
    private let transcriptBoldFont: CTFont
    private let timeFont: CTFont

    init(episode: Episode, subtitles: [Subtitle], config: VideoConfiguration,
         audioLevels: [Float], clipStartTime: TimeInterval, clipDuration: TimeInterval) {
        self.episode = episode
        self.subtitles = subtitles
        self.config = config
        self.audioLevels = audioLevels
        self.clipStartTime = clipStartTime
        self.clipDuration = clipDuration
        self.width = config.resolution.width
        self.height = config.resolution.height
        self.scale = CGFloat(config.resolution.height) / 1080.0

        // Pre-decode artwork
        if let artworkData = episode.artwork,
           let source = CGImageSourceCreateWithData(artworkData as CFData, nil) {
            self.artworkImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            self.artworkImage = nil
        }

        // Pre-create fonts
        self.showNameFont = CTFontCreateUIFontForLanguage(.system, 24 * scale, nil)!
        self.titleFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 32 * scale, nil)!
        self.transcriptFont = CTFontCreateUIFontForLanguage(.system, 36 * scale, nil)!
        self.transcriptBoldFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 36 * scale, nil)!
        self.timeFont = Self.makeMonospacedDigitFont(size: 24 * scale)
    }

    // MARK: - Public

    func renderFrame(at currentTime: TimeInterval) -> CVPixelBuffer? {
        guard let pixelBuffer = createPixelBuffer() else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = createContext(from: pixelBuffer) else { return nil }

        // Flip coordinate system for Core Text
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        // Background
        context.setFillColor(config.colorScheme.backgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        drawTopBar(in: context)
        drawTranscriptCenter(in: context, currentTime: currentTime)
        drawBottomBar(in: context, currentTime: currentTime)

        return pixelBuffer
    }

    // MARK: - Pixel Buffer

    private func createPixelBuffer() -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width, height,
            kCVPixelFormatType_32ARGB,
            attrs as CFDictionary,
            &pixelBuffer
        )
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    private func createContext(from pixelBuffer: CVPixelBuffer) -> CGContext? {
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer)
        return CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
    }

    // MARK: - Top Bar

    private func drawTopBar(in context: CGContext) {
        let barHeight = CGFloat(height) * 0.10
        let padding = 40.0 * scale
        let artworkSize = barHeight - padding

        // Artwork thumbnail
        if let image = artworkImage {
            let artRect = CGRect(x: padding, y: padding / 2, width: artworkSize, height: artworkSize)
            let cornerRadius = 8.0 * scale
            let path = CGPath(roundedRect: artRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

            context.saveGState()
            context.addPath(path)
            context.clip()
            context.translateBy(x: 0, y: artRect.origin.y + artRect.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: artRect.origin.x, y: 0, width: artRect.width, height: artRect.height))
            context.restoreGState()
        }

        let textX = padding + artworkSize + 16 * scale
        let textMaxWidth = CGFloat(width) - textX - padding
        var textY = padding / 2

        // Show name
        if let showName = episode.showName, !showName.isEmpty {
            let h = drawSingleLineText(
                showName, in: context, font: showNameFont,
                color: config.colorScheme.secondaryTextColor.cgColor,
                x: textX, y: textY, maxWidth: textMaxWidth
            )
            textY += h + 4 * scale
        }

        // Episode title
        _ = drawSingleLineText(
            episode.title, in: context, font: titleFont,
            color: config.colorScheme.primaryTextColor.cgColor,
            x: textX, y: textY, maxWidth: textMaxWidth
        )
    }

    // MARK: - Transcript Center (Karaoke)

    private func drawTranscriptCenter(in context: CGContext, currentTime: TimeInterval) {
        let topBarHeight = CGFloat(height) * 0.10
        let bottomBarHeight = CGFloat(height) * 0.20
        let centerHeight = CGFloat(height) - topBarHeight - bottomBarHeight
        let padding = 60.0 * scale
        let lineSpacing = 16.0 * scale

        let availableWidth = CGFloat(width) - padding * 2
        let lineHeight = CTFontGetAscent(transcriptFont) + CTFontGetDescent(transcriptFont) + CTFontGetLeading(transcriptFont)

        // Find active subtitle index
        let activeIndex = findActiveSubtitleIndex(at: currentTime)

        // Measure total height of all subtitles (wrapped text)
        var subtitleHeights: [CGFloat] = []
        var totalTextHeight: CGFloat = 0
        for subtitle in subtitles {
            let h = measureWrappedTextHeight(subtitle.text, font: transcriptFont, maxWidth: availableWidth)
            subtitleHeights.append(h)
            totalTextHeight += h + lineSpacing
        }
        totalTextHeight -= lineSpacing // remove trailing spacing

        // Calculate vertical offset to keep active subtitle centered
        var activeY: CGFloat = 0
        for i in 0..<activeIndex {
            activeY += subtitleHeights[i] + lineSpacing
        }
        let activeCenterY = activeY + subtitleHeights[activeIndex] / 2

        let centerZoneStart = topBarHeight
        let centerZoneMid = centerZoneStart + centerHeight / 2

        var scrollOffset = activeCenterY - (centerHeight / 2)
        // Clamp so we don't scroll past top or bottom
        scrollOffset = max(0, scrollOffset)
        scrollOffset = min(max(0, totalTextHeight - centerHeight), scrollOffset)

        // Draw each subtitle
        var drawY = centerZoneStart + padding / 2 - scrollOffset
        for (i, subtitle) in subtitles.enumerated() {
            let segmentY = drawY
            let segmentHeight = subtitleHeights[i]

            // Skip if fully off-screen
            if segmentY + segmentHeight < topBarHeight || segmentY > topBarHeight + centerHeight {
                drawY += segmentHeight + lineSpacing
                continue
            }

            // Determine state
            let isPast = i < activeIndex
            let isActive = i == activeIndex
            let isUpcoming = i > activeIndex

            let textColor: CGColor
            let font: CTFont
            if isActive {
                textColor = config.accentColor.cgColor
                font = transcriptBoldFont
            } else if isPast {
                textColor = config.colorScheme.secondaryTextColor.cgColor
                font = transcriptFont
            } else {
                textColor = CGColor(
                    red: config.colorScheme.secondaryTextColor.red,
                    green: config.colorScheme.secondaryTextColor.green,
                    blue: config.colorScheme.secondaryTextColor.blue,
                    alpha: 0.5
                )
                font = transcriptFont
            }

            // Active highlight background
            if isActive {
                let highlightColor = CGColor(
                    red: config.accentColor.red,
                    green: config.accentColor.green,
                    blue: config.accentColor.blue,
                    alpha: config.colorScheme == .dark ? 0.15 : 0.10
                )
                let highlightRect = CGRect(
                    x: padding - 12 * scale,
                    y: segmentY - 6 * scale,
                    width: availableWidth + 24 * scale,
                    height: segmentHeight + 12 * scale
                )
                let highlightPath = CGPath(roundedRect: highlightRect, cornerWidth: 8 * scale, cornerHeight: 8 * scale, transform: nil)
                context.setFillColor(highlightColor)
                context.addPath(highlightPath)
                context.fillPath()
            }

            // Draw wrapped text
            drawWrappedText(
                subtitle.text, in: context, font: font, color: textColor,
                x: padding, y: segmentY, maxWidth: availableWidth
            )

            drawY += segmentHeight + lineSpacing
        }
    }

    /// Find the active subtitle index using the hold behavior:
    /// If currentTime is between segments, the previous segment stays active.
    private func findActiveSubtitleIndex(at currentTime: TimeInterval) -> Int {
        var activeIndex = 0
        for (i, subtitle) in subtitles.enumerated() {
            let relativeStart = subtitle.startTime - clipStartTime
            if relativeStart <= currentTime {
                activeIndex = i
            } else {
                break
            }
        }
        return activeIndex
    }

    // MARK: - Bottom Bar (Waveform + Progress)

    private func drawBottomBar(in context: CGContext, currentTime: TimeInterval) {
        let bottomBarHeight = CGFloat(height) * 0.20
        let bottomY = CGFloat(height) - bottomBarHeight
        let padding = 60.0 * scale
        let barWidth = CGFloat(width) - padding * 2

        // Waveform
        let waveformY = bottomY + 20 * scale
        let waveformHeight = 80.0 * scale
        drawWaveform(in: context, currentTime: currentTime,
                     x: padding, y: waveformY, width: barWidth, height: waveformHeight)

        // Progress bar
        let progressY = waveformY + waveformHeight + 20 * scale
        drawProgressBar(in: context, currentTime: currentTime,
                        x: padding, y: progressY, width: barWidth)
    }

    // MARK: - Waveform

    private func drawWaveform(in context: CGContext, currentTime: TimeInterval,
                               x: CGFloat, y: CGFloat, width: CGFloat, height waveHeight: CGFloat) {
        let barCount = 16
        let barSpacing = 3.0 * scale
        let barCornerRadius = 4.0 * scale
        let minBarHeight = 4.0 * scale
        let totalSpacing = barSpacing * CGFloat(barCount - 1)
        let barWidth = (width - totalSpacing) / CGFloat(barCount)

        let fps = 15
        let frameIndex = Int(currentTime * Double(fps))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let accent = config.accentColor
        let bottomColor = CGColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1.0)
        let topColor = CGColor(red: min(accent.red + 0.2, 1.0), green: min(accent.green + 0.2, 1.0), blue: min(accent.blue + 0.2, 1.0), alpha: 0.7)
        let gradient = CGGradient(colorsSpace: colorSpace, colors: [bottomColor, topColor] as CFArray, locations: [0, 1])

        for i in 0..<barCount {
            let sampleIndex = frameIndex + i - barCount / 2
            let clampedIndex = max(0, min(audioLevels.count - 1, sampleIndex))
            let level = audioLevels.isEmpty ? Float(0) : audioLevels[clampedIndex]

            let barHeight = max(minBarHeight, CGFloat(level) * waveHeight)
            let barX = x + CGFloat(i) * (barWidth + barSpacing)
            let barY = y + (waveHeight - barHeight)

            let barRect = CGRect(x: barX, y: barY, width: barWidth, height: barHeight)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: barCornerRadius, cornerHeight: barCornerRadius, transform: nil)

            context.saveGState()
            context.addPath(barPath)
            context.clip()

            if let gradient {
                context.drawLinearGradient(gradient,
                                           start: CGPoint(x: barX, y: barY + barHeight),
                                           end: CGPoint(x: barX, y: barY),
                                           options: [])
            }
            context.restoreGState()
        }
    }

    // MARK: - Progress Bar

    private func drawProgressBar(in context: CGContext, currentTime: TimeInterval,
                                  x: CGFloat, y: CGFloat, width: CGFloat) {
        let barHeight = 8.0 * scale
        let duration = max(clipDuration, 1)
        let progress = min(max(currentTime / duration, 0), 1)

        // Track
        let trackRect = CGRect(x: x, y: y, width: width, height: barHeight)
        let trackPath = CGPath(roundedRect: trackRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
        context.setFillColor(config.colorScheme.trackColor.cgColor)
        context.addPath(trackPath)
        context.fillPath()

        // Fill
        let fillWidth = width * progress
        if fillWidth > 0 {
            let fillRect = CGRect(x: x, y: y, width: fillWidth, height: barHeight)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
            context.setFillColor(config.accentColor.cgColor)
            context.addPath(fillPath)
            context.fillPath()
        }

        // Time labels
        let timeLabelY = y + barHeight + 12 * scale

        let elapsed = TimeFormatter.string(from: currentTime)
        _ = drawSingleLineText(
            elapsed, in: context, font: timeFont,
            color: config.colorScheme.secondaryTextColor.cgColor,
            x: x, y: timeLabelY, maxWidth: width / 2
        )

        let remaining = max(duration - currentTime, 0)
        let remainingStr = "-" + TimeFormatter.string(from: remaining)
        drawRightAlignedText(
            remainingStr, in: context, font: timeFont,
            color: config.colorScheme.secondaryTextColor.cgColor,
            x: x, y: timeLabelY, width: width
        )
    }

    // MARK: - Font Helpers

    private static func makeMonospacedDigitFont(size: CGFloat) -> CTFont {
        let baseFont = CTFontCreateUIFontForLanguage(.system, size, nil)!
        let monoDigitAttrs: [CFString: Any] = [
            kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
            kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFeatureSettingsAttribute: [monoDigitAttrs]
        ] as CFDictionary)
        return CTFontCreateCopyWithAttributes(baseFont, size, nil, descriptor)
    }

    // MARK: - Text Drawing Helpers

    @discardableResult
    private func drawSingleLineText(_ text: String, in context: CGContext,
                                     font: CTFont, color: CGColor,
                                     x: CGFloat, y: CGFloat,
                                     maxWidth: CGFloat) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctColorKey: color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)

        let bounds = CTLineGetBoundsWithOptions(line, [])
        let drawnLine: CTLine
        if bounds.width > maxWidth {
            let truncToken = NSAttributedString(string: "\u{2026}", attributes: attrs)
            let tokenLine = CTLineCreateWithAttributedString(truncToken)
            drawnLine = CTLineCreateTruncatedLine(line, maxWidth, .end, tokenLine) ?? line
        } else {
            drawnLine = line
        }

        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font)

        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: CGFloat(height) - y - CTFontGetAscent(font))
        CTLineDraw(drawnLine, context)
        context.restoreGState()

        return lineHeight
    }

    private func drawRightAlignedText(_ text: String, in context: CGContext,
                                       font: CTFont, color: CGColor,
                                       x: CGFloat, y: CGFloat, width: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctColorKey: color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let textX = x + width - bounds.width

        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.textPosition = CGPoint(x: textX, y: CGFloat(height) - y - CTFontGetAscent(font))
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// Measures wrapped text height without drawing.
    private func measureWrappedTextHeight(_ text: String, font: CTFont, maxWidth: CGFloat) -> CGFloat {
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let paragraphStyle = createParagraphStyle()
        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctParagraphKey: paragraphStyle
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude),
            nil
        )
        return suggestedSize.height
    }

    /// Draws wrapped multi-line text.
    @discardableResult
    private func drawWrappedText(_ text: String, in context: CGContext,
                                  font: CTFont, color: CGColor,
                                  x: CGFloat, y: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let paragraphStyle = createParagraphStyle()
        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctColorKey: color,
            Self.ctParagraphKey: paragraphStyle
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)

        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude),
            nil
        )
        let frameHeight = suggestedSize.height

        let framePath = CGPath(rect: CGRect(x: x, y: 0, width: maxWidth, height: frameHeight), transform: nil)

        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: 0, y: CGFloat(height) - y - frameHeight)

        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
        CTFrameDraw(frame, context)
        context.restoreGState()

        return frameHeight
    }

    private func createParagraphStyle() -> CTParagraphStyle {
        var lineBreakMode = CTLineBreakMode.byWordWrapping
        return withUnsafeMutablePointer(to: &lineBreakMode) { modePtr in
            var setting = CTParagraphStyleSetting(
                spec: .lineBreakMode,
                valueSize: MemoryLayout<CTLineBreakMode>.size,
                value: modePtr
            )
            return withUnsafePointer(to: &setting) { settingPtr in
                CTParagraphStyleCreate(settingPtr, 1)
            }
        }
    }
}
```

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/Services/TranscriptClipRenderer.swift
git commit -m "Add TranscriptClipRenderer for karaoke-style transcript video frames"
```

---

### Task 3: Create TranscriptClipExportService

**Files:**
- Create: `ChapterPod/Services/TranscriptClipExportService.swift`

Modeled after `VideoExportService` with two key differences: (1) audio is trimmed to the clip time range, (2) presentation times are offset so the clip starts at 0:00.

- [ ] **Step 1: Create the export service**

Create `ChapterPod/Services/TranscriptClipExportService.swift`:

```swift
//
//  TranscriptClipExportService.swift
//  ChapterPod
//

import AVFoundation
import CoreVideo

class TranscriptClipExportService {

    /// Export a transcript clip as an MP4 video with karaoke-style text and trimmed audio.
    static func export(
        episode: Episode,
        subtitles: [Subtitle],
        configuration: VideoConfiguration,
        audioSourceURL: URL,
        destinationURL: URL,
        progress: @escaping (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)

        let sortedSubtitles = subtitles.sorted { $0.startTime < $1.startTime }
        let clipStartTime = sortedSubtitles.first!.startTime
        let clipEndTime = sortedSubtitles.last!.endTime
        let clipDuration = clipEndTime - clipStartTime

        let asset = AVURLAsset(url: audioSourceURL)
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw VideoExportError.noAudioTrack
        }

        let width = configuration.resolution.width
        let height = configuration.resolution.height
        let fps = 15

        // Pre-analyze audio levels for the clip range
        let allAudioLevels = try await AudioLevelExtractor.extract(from: audioSourceURL, fps: fps)
        let startFrame = Int(clipStartTime * Double(fps))
        let endFrame = min(Int(clipEndTime * Double(fps)), allAudioLevels.count)
        let clipAudioLevels = startFrame < allAudioLevels.count
            ? Array(allAudioLevels[startFrame..<endFrame])
            : []

        // MARK: - Asset Writer Setup

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ] as [String: Any]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        guard writer.canAdd(videoInput) else {
            throw VideoExportError.writerSetupFailed("Cannot add video input")
        }
        writer.add(videoInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(audioInput) else {
            throw VideoExportError.writerSetupFailed("Cannot add audio input")
        }
        writer.add(audioInput)

        // MARK: - Asset Reader Setup (trimmed to clip range)

        let reader = try AVAssetReader(asset: asset)
        let clipStartCMTime = CMTime(seconds: clipStartTime, preferredTimescale: 44100)
        let clipDurationCMTime = CMTime(seconds: clipDuration, preferredTimescale: 44100)
        reader.timeRange = CMTimeRange(start: clipStartCMTime, duration: clipDurationCMTime)

        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerOutputSettings)
        guard reader.canAdd(readerOutput) else {
            throw VideoExportError.readerSetupFailed("Cannot add audio output")
        }
        reader.add(readerOutput)

        // MARK: - Start Writing

        reader.startReading()
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let renderer = TranscriptClipRenderer(
            episode: episode,
            subtitles: sortedSubtitles,
            config: configuration,
            audioLevels: clipAudioLevels,
            clipStartTime: clipStartTime,
            clipDuration: clipDuration
        )
        let totalFrames = Int(clipDuration * Double(fps))

        // MARK: - Write Audio + Video

        let audioQueue = DispatchQueue(label: "com.chapterpod.clipexport.audio")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var audioFinished = false
            var videoFinished = false
            let lock = NSLock()

            func checkCompletion() {
                lock.lock()
                let bothDone = audioFinished && videoFinished
                lock.unlock()

                if bothDone {
                    writer.finishWriting {
                        if writer.status == .failed {
                            continuation.resume(throwing: VideoExportError.exportFailed(
                                writer.error?.localizedDescription ?? "Unknown write error"
                            ))
                        } else {
                            continuation.resume()
                        }
                    }
                }
            }

            // Audio writing
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        audioInput.markAsFinished()
                        lock.lock()
                        audioFinished = true
                        lock.unlock()
                        reader.cancelReading()
                        writer.cancelWriting()
                        continuation.resume(throwing: VideoExportError.cancelled)
                        return
                    }

                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        audioInput.append(sampleBuffer)
                    } else {
                        audioInput.markAsFinished()
                        lock.lock()
                        audioFinished = true
                        lock.unlock()
                        checkCompletion()
                        return
                    }
                }
            }

            // Video writing: parallel batch rendering
            let videoQueue = DispatchQueue(label: "com.chapterpod.clipexport.video")
            let renderQueue = DispatchQueue(label: "com.chapterpod.clipexport.render", attributes: .concurrent)
            let batchSize = max(4, ProcessInfo.processInfo.activeProcessorCount)
            var frameIndex = 0
            var renderedBatch: [(index: Int, buffer: CVPixelBuffer)] = []

            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                while videoInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        videoInput.markAsFinished()
                        lock.lock()
                        videoFinished = true
                        lock.unlock()
                        return
                    }

                    guard frameIndex < totalFrames else {
                        videoInput.markAsFinished()
                        lock.lock()
                        videoFinished = true
                        lock.unlock()
                        checkCompletion()
                        return
                    }

                    if renderedBatch.isEmpty {
                        let batchStart = frameIndex
                        let batchEnd = min(frameIndex + batchSize, totalFrames)
                        let count = batchEnd - batchStart
                        var results = [CVPixelBuffer?](repeating: nil, count: count)
                        let batchLock = NSLock()
                        let group = DispatchGroup()

                        for offset in 0..<count {
                            group.enter()
                            renderQueue.async {
                                let idx = batchStart + offset
                                let time = Double(idx) / Double(fps)
                                let buffer = renderer.renderFrame(at: time)
                                batchLock.lock()
                                results[offset] = buffer
                                batchLock.unlock()
                                group.leave()
                            }
                        }
                        group.wait()

                        renderedBatch = results.enumerated().compactMap { offset, buffer in
                            guard let buffer else { return nil }
                            return (index: batchStart + offset, buffer: buffer)
                        }
                    }

                    if let frame = renderedBatch.first {
                        renderedBatch.removeFirst()
                        let presentationTime = CMTime(value: CMTimeValue(frame.index), timescale: CMTimeScale(fps))
                        adaptor.append(frame.buffer, withPresentationTime: presentationTime)
                    }

                    frameIndex += 1

                    if frameIndex % fps == 0 {
                        let p = Double(frameIndex) / Double(totalFrames)
                        DispatchQueue.main.async {
                            progress(min(p, 1.0))
                        }
                    }
                }
            }
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: destinationURL)
            throw VideoExportError.cancelled
        }

        DispatchQueue.main.async {
            progress(1.0)
        }
    }
}
```

- [ ] **Step 2: Commit**

```bash
git add ChapterPod/Services/TranscriptClipExportService.swift
git commit -m "Add TranscriptClipExportService with audio trimming and parallel rendering"
```

---

### Task 4: Create TranscriptClipExportView

**Files:**
- Create: `ChapterPod/Views/TranscriptClipExportView.swift`

Modal sheet with segment selector, preview mockup, settings, and platform-specific export action.

- [ ] **Step 1: Create the view**

Create `ChapterPod/Views/TranscriptClipExportView.swift`:

```swift
//
//  TranscriptClipExportView.swift
//  ChapterPod
//

import SwiftUI
import UniformTypeIdentifiers

struct TranscriptClipExportView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let allSubtitles: [Subtitle]

    @State private var selectedIDs: Set<UUID> = []
    @State private var config = VideoConfiguration.default
    @State private var accentColor: Color = VideoExportView.loadSavedAccentColor()
    @State private var showFileExporter = false
    #if os(iOS)
    @State private var shareItem: URL?
    #endif

    private var selectedSubtitles: [Subtitle] {
        allSubtitles.filter { selectedIDs.contains($0.id) }
            .sorted { $0.startTime < $1.startTime }
    }

    private var clipDurationText: String {
        guard let first = selectedSubtitles.first, let last = selectedSubtitles.last else {
            return "No segments selected"
        }
        let duration = last.endTime - first.startTime
        return "\(selectedSubtitles.count) segments · \(TimeFormatter.durationString(from: duration))"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Export Clip")
                    .font(.headline)
                Spacer()
                Text(clipDurationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            // Preview
            previewSection
                .padding(.horizontal, 20)

            // Settings
            settingsSection
                .padding(.horizontal, 20)
                .padding(.top, 12)

            Divider()
                .padding(.top, 12)

            // Segment selector
            segmentSelector

            Divider()

            // Action
            actionSection
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .onChange(of: accentColor) { _, newValue in
            config.accentColor = CodableColor(color: newValue)
        }
        .onAppear {
            config.accentColor = CodableColor(color: accentColor)
        }
        #if os(macOS)
        .fileExporter(
            isPresented: $showFileExporter,
            document: clipDocument,
            contentType: .mpeg4Movie,
            defaultFilename: clipFilename
        ) { result in
            switch result {
            case .success:
                appState.resetClipExport()
                dismiss()
            case .failure:
                break
            }
        }
        .onChange(of: appState.clipExportState) { _, newValue in
            if case .completed = newValue {
                showFileExporter = true
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 600, idealHeight: 700)
        #endif
        #if os(iOS)
        .onChange(of: appState.clipExportState) { _, newValue in
            if case .completed(let url) = newValue {
                shareItem = url
            }
        }
        .sheet(item: $shareItem) { url in
            ShareSheet(items: [url])
        }
        #endif
        .onDisappear {
            if appState.clipExportState != .exporting {
                appState.resetClipExport()
            }
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        ClipPreviewMockup(
            episode: appState.currentEpisode,
            subtitles: selectedSubtitles,
            config: config
        )
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Settings

    private var isExporting: Bool {
        appState.clipExportState == .exporting
    }

    private var isComplete: Bool {
        if case .completed = appState.clipExportState { return true }
        return false
    }

    private var settingsSection: some View {
        HStack(spacing: 8) {
            settingsCell {
                Text("Appearance")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("Appearance", selection: $config.colorScheme) {
                    Text("Light").tag(VideoConfiguration.VideoColorScheme.light)
                    Text("Dark").tag(VideoConfiguration.VideoColorScheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            settingsCell {
                Text("Resolution")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("Resolution", selection: $config.resolution) {
                    ForEach(VideoConfiguration.VideoResolution.allCases, id: \.self) { res in
                        Text(res.displayName).tag(res)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            settingsCell {
                HStack {
                    Text("Accent")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ColorPicker("", selection: $accentColor, supportsOpacity: false)
                        .labelsHidden()
                }
            }
        }
        .opacity(isExporting || isComplete ? 0.4 : 1.0)
        .disabled(isExporting || isComplete)
    }

    private func settingsCell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Segment Selector

    private var segmentSelector: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(allSubtitles) { subtitle in
                    let isSelected = selectedIDs.contains(subtitle.id)
                    Button {
                        if isSelected {
                            selectedIDs.remove(subtitle.id)
                        } else {
                            selectedIDs.insert(subtitle.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                .font(.title3)

                            Text(TimeFormatter.string(from: subtitle.startTime))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .leading)

                            Text(subtitle.text)
                                .font(.callout)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 250)
        .disabled(isExporting || isComplete)
    }

    // MARK: - Action Section

    private var actionSection: some View {
        VStack(spacing: 8) {
            switch appState.clipExportState {
            case .completed:
                Label("Clip ready", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            default:
                EmptyView()
            }

            actionButton

            Button {
                if appState.clipExportState == .exporting {
                    appState.cancelClipExport()
                } else {
                    appState.resetClipExport()
                    dismiss()
                }
            } label: {
                Group {
                    if appState.clipExportState == .exporting {
                        Text("Cancel Export")
                            .foregroundStyle(.red)
                    } else if case .completed = appState.clipExportState {
                        Text("Close")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Cancel")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch appState.clipExportState {
        case .idle, .failed:
            Button {
                appState.startClipExport(subtitles: selectedSubtitles, config: config)
            } label: {
                Text("Export Clip")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10))
            .disabled(selectedSubtitles.isEmpty)
            .opacity(selectedSubtitles.isEmpty ? 0.5 : 1.0)

        case .exporting:
            let progress = appState.clipExportProgress
            Text("Rendering... \(Int(progress * 100))%")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.accentColor.opacity(0.25))
                            .frame(width: geo.size.width * progress)
                            .animation(.none, value: progress)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
                )

        case .completed:
            #if os(macOS)
            Button {
                showFileExporter = true
            } label: {
                Text("Save Clip")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
            #else
            EmptyView() // iOS auto-presents share sheet
            #endif
        }
    }

    // MARK: - File Export (macOS)

    #if os(macOS)
    private var clipDocument: MP4Document? {
        if case .completed(let url) = appState.clipExportState {
            return MP4Document(fileURL: url)
        }
        return nil
    }
    #endif

    private var clipFilename: String {
        let baseName = appState.currentEpisode?.title ?? "clip"
        return baseName + " - Clip.mp4"
    }
}

// MARK: - Share Sheet (iOS)

#if os(iOS)
extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

// MARK: - Clip Preview Mockup

private struct ClipPreviewMockup: View {
    let episode: Episode?
    let subtitles: [Subtitle]
    let config: VideoConfiguration

    private var bgColor: Color { config.colorScheme.backgroundColor.color }
    private var primaryColor: Color { config.colorScheme.primaryTextColor.color }
    private var secondaryColor: Color { config.colorScheme.secondaryTextColor.color }
    private var trackColor: Color { config.colorScheme.trackColor.color }
    private var accent: Color { config.accentColor.color }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // Top bar
                topBar
                    .frame(height: geo.size.height * 0.12)

                // Transcript center
                transcriptCenter
                    .frame(maxHeight: .infinity)

                // Bottom bar
                bottomBar
                    .frame(height: geo.size.height * 0.22)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(bgColor)
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            if let artworkData = episode?.artwork, let image = platformImage(from: artworkData) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(.leading, 8)
            } else {
                RoundedRectangle(cornerRadius: 4)
                    .fill(trackColor)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.caption2)
                            .foregroundStyle(secondaryColor)
                    }
                    .padding(.leading, 8)
            }

            VStack(alignment: .leading, spacing: 1) {
                if let showName = episode?.showName, !showName.isEmpty {
                    Text(showName)
                        .font(.system(size: 6))
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                }
                Text(episode?.title ?? "Episode Title")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(4)
    }

    private var transcriptCenter: some View {
        VStack(alignment: .leading, spacing: 3) {
            if subtitles.isEmpty {
                Text("Select segments below")
                    .font(.system(size: 8))
                    .foregroundStyle(secondaryColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let highlightIndex = subtitles.count > 1 ? 1 : 0
                ForEach(Array(subtitles.prefix(4).enumerated()), id: \.element.id) { index, subtitle in
                    Text(subtitle.text)
                        .font(.system(size: 8, weight: index == highlightIndex ? .bold : .regular))
                        .foregroundStyle(
                            index == highlightIndex ? accent :
                            index < highlightIndex ? secondaryColor :
                            secondaryColor.opacity(0.5)
                        )
                        .lineLimit(2)
                        .padding(.vertical, 1)
                        .padding(.horizontal, 3)
                        .background {
                            if index == highlightIndex {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(accent.opacity(config.colorScheme == .dark ? 0.15 : 0.10))
                            }
                        }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            // Waveform
            HStack(alignment: .bottom, spacing: 1.5) {
                let heights: [CGFloat] = [0.3, 0.5, 0.7, 0.9, 0.6, 0.8, 1.0, 0.7,
                                           0.5, 0.9, 0.8, 0.6, 1.0, 0.7, 0.4, 0.6]
                ForEach(0..<16, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.5)],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .frame(height: max(2, 16 * heights[i]))
                }
            }
            .frame(height: 16)

            // Progress
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(trackColor)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(accent)
                        .frame(width: geo.size.width * 0.35)
                }
            }
            .frame(height: 3)

            // Times
            HStack {
                Text("0:12")
                    .font(.system(size: 5, design: .monospaced))
                    .foregroundStyle(secondaryColor)
                Spacer()
                Text("-0:22")
                    .font(.system(size: 5, design: .monospaced))
                    .foregroundStyle(secondaryColor)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }
}
```

- [ ] **Step 2: Make loadSavedAccentColor accessible**

In `Views/VideoExportView.swift`, change the `loadSavedAccentColor` method from `private` to `static` (it's already `static`, just remove the `private`):

Change line 271:
```swift
// From:
private static func loadSavedAccentColor() -> Color {
// To:
static func loadSavedAccentColor() -> Color {
```

Also make `saveAccentColor` non-private (line 279):
```swift
// From:
private static func saveAccentColor(_ color: CodableColor) {
// To:
static func saveAccentColor(_ color: CodableColor) {
```

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/TranscriptClipExportView.swift ChapterPod/Views/VideoExportView.swift
git commit -m "Add TranscriptClipExportView with segment selector and preview"
```

---

### Task 5: Wire Up the Toolbar Button

**Files:**
- Modify: `ChapterPod/Views/TranscriptChapterView.swift`

- [ ] **Step 1: Add state and toolbar button**

Add a `@State` property at the top of `TranscriptChapterView` (around line 23, with the other `@State` properties):

```swift
@State private var showClipExport = false
```

Add a button in the `transcriptHeader` (around line 211, before the search button):

```swift
Button {
    showClipExport = true
} label: {
    Label("Export Clip", systemImage: "film.stack")
        .font(.caption)
}
.buttonStyle(.bordered)
.controlSize(.small)
.disabled(appState.generatedSubtitles.isEmpty)
```

- [ ] **Step 2: Add the sheet presenter**

Add a `.sheet` modifier to the `Group` in `body` (around line 33, after the closing brace of the Group):

```swift
.sheet(isPresented: $showClipExport) {
    TranscriptClipExportView(allSubtitles: appState.generatedSubtitles)
        .environmentObject(appState)
}
```

- [ ] **Step 3: Commit**

```bash
git add ChapterPod/Views/TranscriptChapterView.swift
git commit -m "Add Export Clip button to transcript view toolbar"
```

---

### Task 6: Add New Files to Xcode Project

**Files:**
- Modify: `ChapterPod.xcodeproj/project.pbxproj`

- [ ] **Step 1: Verify all new files are picked up**

Since this is a SwiftUI project with a modern Xcode setup, new `.swift` files in the existing directories should be automatically discovered. However, if the project uses explicit file references, the new files need to be added to the Xcode project.

The user should open Xcode and verify that these files appear in the project navigator:
- `Services/TranscriptClipRenderer.swift`
- `Services/TranscriptClipExportService.swift`
- `Views/TranscriptClipExportView.swift`

If they don't appear, the user should drag them into the appropriate groups in Xcode.

- [ ] **Step 2: Build and test in Xcode**

The user builds the project in Xcode and tests:
1. Open an episode with a generated transcript
2. Tap "Export Clip" in the transcript header
3. Select a few segments using the checkboxes
4. Verify the preview updates
5. Configure appearance settings
6. Export and verify the resulting MP4 plays correctly with karaoke-style highlighting
