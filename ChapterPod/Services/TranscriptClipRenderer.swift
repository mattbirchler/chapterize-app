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
/// Layout: artwork left half, right half has show name, title, karaoke transcript, waveform, progress.
struct TranscriptClipRenderer {
    let episode: Episode
    let subtitles: [Subtitle]
    let config: VideoConfiguration
    let audioLevels: [Float]
    let clipStartTime: TimeInterval
    let clipDuration: TimeInterval

    private static let ctFontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let ctColorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    private static let ctParagraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

    private let artworkImage: CGImage?
    private let width: Int
    private let height: Int
    private let scale: CGFloat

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

        if let artworkData = episode.artwork,
           let source = CGImageSourceCreateWithData(artworkData as CFData, nil) {
            self.artworkImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            self.artworkImage = nil
        }

        self.showNameFont = CTFontCreateUIFontForLanguage(.system, 28 * scale, nil)!
        self.titleFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 40 * scale, nil)!
        self.transcriptFont = CTFontCreateUIFontForLanguage(.system, 40 * scale, nil)!
        self.transcriptBoldFont = CTFontCreateUIFontForLanguage(.system, 40 * scale, nil)!
        self.timeFont = Self.makeMonospacedDigitFont(size: 24 * scale)
    }

    // MARK: - Public

    func renderFrame(at currentTime: TimeInterval) -> CVPixelBuffer? {
        guard let pixelBuffer = createPixelBuffer() else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = createContext(from: pixelBuffer) else { return nil }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        context.setFillColor(config.colorScheme.backgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        drawArtwork(in: context)
        drawRightPanel(in: context, currentTime: currentTime)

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

    // MARK: - Artwork (Left Half)

    private func drawArtwork(in context: CGContext) {
        let halfWidth = CGFloat(width) / 2.0
        let maxSize = 800.0 * scale
        let artworkSize: CGFloat
        let textSpacing = 20.0 * scale
        let smallSpacing = 8.0 * scale

        let hasShowName = episode.showName != nil && !episode.showName!.isEmpty
        let showNameHeight = hasShowName ? (CTFontGetAscent(showNameFont) + CTFontGetDescent(showNameFont)) : 0

        // Determine artwork size
        if let image = artworkImage {
            let imgW = CGFloat(image.width)
            let imgH = CGFloat(image.height)
            artworkSize = min(maxSize, min(imgW, imgH))
        } else {
            artworkSize = maxSize
        }

        let textMaxWidth = artworkSize
        let titleHeight = measureMultiLineTextHeight(episode.title, font: titleFont, maxWidth: textMaxWidth, maxLines: 2)

        // Total group height: artwork + text below
        var totalGroupHeight = artworkSize + textSpacing
        if hasShowName {
            totalGroupHeight += showNameHeight + smallSpacing
        }
        totalGroupHeight += titleHeight

        let groupY = (CGFloat(height) - totalGroupHeight) / 2.0
        let artworkX = (halfWidth - artworkSize) / 2.0

        // Draw artwork
        if let image = artworkImage {
            let rect = CGRect(x: artworkX, y: groupY, width: artworkSize, height: artworkSize)

            context.saveGState()
            let cornerRadius = 16.0 * scale
            let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            context.addPath(path)
            context.clip()
            context.translateBy(x: 0, y: rect.origin.y + rect.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: rect.origin.x, y: 0, width: rect.width, height: rect.height))
            context.restoreGState()
        } else {
            let rect = CGRect(x: artworkX, y: groupY, width: artworkSize, height: artworkSize)
            context.setFillColor(config.colorScheme.trackColor.cgColor)
            let cornerRadius = 16.0 * scale
            let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            context.addPath(path)
            context.fillPath()

            let noteFont = CTFontCreateUIFontForLanguage(.system, 120 * scale, nil)!
            let noteStr = NSAttributedString(string: "\u{266B}", attributes: [
                Self.ctFontKey: noteFont,
                Self.ctColorKey: config.colorScheme.secondaryTextColor.cgColor
            ])
            let noteLine = CTLineCreateWithAttributedString(noteStr)
            let noteBounds = CTLineGetBoundsWithOptions(noteLine, [])
            let noteX = artworkX + (artworkSize - noteBounds.width) / 2.0
            let noteY = groupY + (artworkSize - noteBounds.height) / 2.0

            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.textPosition = CGPoint(x: noteX, y: CGFloat(height) - noteY - noteBounds.height)
            CTLineDraw(noteLine, context)
            context.restoreGState()
        }

        // Draw show name and episode title below artwork
        var textY = groupY + artworkSize + textSpacing

        if hasShowName {
            textY += drawSingleLineText(
                episode.showName!, in: context, font: showNameFont,
                color: config.colorScheme.secondaryTextColor.cgColor,
                x: artworkX, y: textY, maxWidth: textMaxWidth
            )
            textY += smallSpacing
        }

        drawMultiLineText(
            episode.title, in: context, font: titleFont,
            color: config.colorScheme.primaryTextColor.cgColor,
            x: artworkX, y: textY, maxWidth: textMaxWidth, maxLines: 2
        )
    }

    // MARK: - Right Panel

    private func drawRightPanel(in context: CGContext, currentTime: TimeInterval) {
        let halfWidth = CGFloat(width) / 2.0
        let padding = 60.0 * scale
        let panelX = halfWidth + padding
        let panelWidth = halfWidth - padding * 2
        let spacing = 20.0 * scale

        // --- Measure fixed elements ---

        let waveformHeight = 90.0 * scale
        let progressAreaHeight = 60.0 * scale

        let bottomFixedHeight = spacing + waveformHeight + spacing + progressAreaHeight

        // Transcript zone fills the space between top padding and bottom
        let totalPadding = padding * 2
        let transcriptZoneHeight = CGFloat(height) - totalPadding - bottomFixedHeight

        // --- Draw pass ---

        var currentY = padding

        // Transcript zone (karaoke)
        let transcriptTop = currentY
        drawTranscriptZone(in: context, currentTime: currentTime,
                           x: panelX, y: transcriptTop,
                           width: panelWidth, height: transcriptZoneHeight)
        currentY = transcriptTop + transcriptZoneHeight

        // Waveform
        currentY += spacing
        drawWaveform(in: context, currentTime: currentTime,
                     x: panelX, y: currentY, width: panelWidth, height: waveformHeight)
        currentY += waveformHeight

        // Progress bar
        currentY += spacing
        drawProgressBar(in: context, currentTime: currentTime,
                        x: panelX, y: currentY, width: panelWidth)
    }

    // MARK: - Transcript Zone (Karaoke)

    private func drawTranscriptZone(in context: CGContext, currentTime: TimeInterval,
                                     x: CGFloat, y zoneTop: CGFloat,
                                     width: CGFloat, height zoneHeight: CGFloat) {
        let lineSpacing = 16.0 * scale

        let activeIndex = findActiveSubtitleIndex(at: currentTime)

        // Measure all subtitle heights
        var subtitleHeights: [CGFloat] = []
        for subtitle in subtitles {
            let h = measureWrappedTextHeight(subtitle.text, font: transcriptFont, maxWidth: width)
            subtitleHeights.append(h)
        }

        // Calculate center Y for each subtitle in content space
        func centerYForIndex(_ idx: Int) -> CGFloat {
            var y: CGFloat = 0
            for i in 0..<idx {
                y += subtitleHeights[i] + lineSpacing
            }
            return y + subtitleHeights[idx] / 2
        }

        // Slide to center the active line over 500ms when transitioning
        let transitionDuration: TimeInterval = 0.5
        let activeCenterY = centerYForIndex(activeIndex)
        let scrollTarget: CGFloat

        if activeIndex > 0 {
            let activeStart = subtitles[activeIndex].startTime - clipStartTime
            let elapsed = currentTime - activeStart
            if elapsed < transitionDuration {
                let progress = elapsed / transitionDuration
                let eased = progress < 0.5
                    ? 2.0 * progress * progress
                    : 1.0 - pow(-2.0 * progress + 2.0, 2.0) / 2.0
                let prevCenterY = centerYForIndex(activeIndex - 1)
                scrollTarget = prevCenterY + (activeCenterY - prevCenterY) * CGFloat(eased)
            } else {
                scrollTarget = activeCenterY
            }
        } else {
            scrollTarget = activeCenterY
        }

        let scrollOffset = scrollTarget - (zoneHeight / 2)

        // Draw all subtitles
        var drawY = zoneTop - scrollOffset
        for (i, subtitle) in subtitles.enumerated() {
            let segmentY = drawY
            let segmentHeight = subtitleHeights[i]

            // Skip if fully off-screen (with margin)
            let fadeMargin = 60.0 * scale
            if segmentY + segmentHeight < zoneTop - fadeMargin ||
               segmentY > zoneTop + zoneHeight + fadeMargin {
                drawY += segmentHeight + lineSpacing
                continue
            }

            let isActive = i == activeIndex
            let isPast = i < activeIndex

            let baseColor: CGColor
            let font: CTFont
            if isActive {
                baseColor = config.accentColor.cgColor
                font = transcriptBoldFont
            } else if isPast {
                baseColor = config.colorScheme.secondaryTextColor.cgColor
                font = transcriptFont
            } else {
                baseColor = CGColor(
                    red: config.colorScheme.secondaryTextColor.red,
                    green: config.colorScheme.secondaryTextColor.green,
                    blue: config.colorScheme.secondaryTextColor.blue,
                    alpha: 0.5
                )
                font = transcriptFont
            }

            // Fade alpha based on distance from zone edges
            let fadeZoneHeight = 80.0 * scale
            let segmentCenter = segmentY + segmentHeight / 2
            let topEdge = zoneTop + fadeZoneHeight
            let bottomEdge = zoneTop + zoneHeight - fadeZoneHeight
            var fadeAlpha: CGFloat = 1.0
            if segmentCenter < topEdge {
                fadeAlpha = max(0, (segmentCenter - zoneTop) / fadeZoneHeight)
            } else if segmentCenter > bottomEdge {
                fadeAlpha = max(0, (zoneTop + zoneHeight - segmentCenter) / fadeZoneHeight)
            }

            // Apply fade
            let textColor: CGColor
            if fadeAlpha < 1.0 {
                let components = baseColor.components ?? [1, 1, 1, 1]
                let r = components.count > 0 ? components[0] : 1
                let g = components.count > 1 ? components[1] : 1
                let b = components.count > 2 ? components[2] : 1
                let a = (components.count > 3 ? components[3] : 1) * fadeAlpha
                textColor = CGColor(red: r, green: g, blue: b, alpha: a)
            } else {
                textColor = baseColor
            }

            // Active highlight background
            if isActive && fadeAlpha > 0 {
                let highlightColor = CGColor(
                    red: config.accentColor.red,
                    green: config.accentColor.green,
                    blue: config.accentColor.blue,
                    alpha: (config.colorScheme == .dark ? 0.15 : 0.10) * fadeAlpha
                )
                let highlightRect = CGRect(
                    x: x - 8 * scale,
                    y: segmentY - 4 * scale,
                    width: width + 16 * scale,
                    height: segmentHeight + 8 * scale
                )
                let highlightPath = CGPath(roundedRect: highlightRect, cornerWidth: 8 * scale, cornerHeight: 8 * scale, transform: nil)
                context.setFillColor(highlightColor)
                context.addPath(highlightPath)
                context.fillPath()
            }

            drawWrappedText(
                subtitle.text, in: context, font: font, color: textColor,
                x: x, y: segmentY, maxWidth: width
            )

            drawY += segmentHeight + lineSpacing
        }

        // Gradient fade overlays at zone edges
        drawEdgeFades(in: context, zoneTop: zoneTop, zoneHeight: zoneHeight,
                      fadeX: x - 8 * scale, fadeWidth: width + 16 * scale)
    }

    private func drawEdgeFades(in context: CGContext, zoneTop: CGFloat, zoneHeight: CGFloat,
                                fadeX: CGFloat, fadeWidth: CGFloat) {
        let fadeHeight = 80.0 * scale
        let bg = config.colorScheme.backgroundColor
        let opaqueColor = CGColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: 1.0)
        let clearColor = CGColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: 0.0)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Top fade
        let topFadeRect = CGRect(x: fadeX, y: zoneTop, width: fadeWidth, height: fadeHeight)
        context.saveGState()
        context.clip(to: topFadeRect)
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [opaqueColor, clearColor] as CFArray, locations: [0, 1]) {
            let cgTopY = CGFloat(height) - zoneTop
            let cgBottomY = CGFloat(height) - zoneTop - fadeHeight
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: 0, y: cgTopY),
                                       end: CGPoint(x: 0, y: cgBottomY),
                                       options: [])
        }
        context.restoreGState()

        // Bottom fade
        let bottomEdge = zoneTop + zoneHeight
        let bottomFadeRect = CGRect(x: fadeX, y: bottomEdge - fadeHeight, width: fadeWidth, height: fadeHeight)
        context.saveGState()
        context.clip(to: bottomFadeRect)
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [opaqueColor, clearColor] as CFArray, locations: [0, 1]) {
            let cgBottomY = CGFloat(height) - bottomEdge
            let cgTopY = CGFloat(height) - bottomEdge + fadeHeight
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: 0, y: cgBottomY),
                                       end: CGPoint(x: 0, y: cgTopY),
                                       options: [])
        }
        context.restoreGState()
    }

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

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let accent = config.accentColor
        let bottomColor = CGColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1.0)
        let topColor = CGColor(red: min(accent.red + 0.2, 1.0), green: min(accent.green + 0.2, 1.0), blue: min(accent.blue + 0.2, 1.0), alpha: 0.7)
        let gradient = CGGradient(colorsSpace: colorSpace, colors: [bottomColor, topColor] as CFArray, locations: [0, 1])

        for i in 0..<barCount {
            let sampleIndex = frameIndex + i - barCount / 2
            let clampedIndex = max(0, min(audioLevels.count - 1, sampleIndex))
            let level = audioLevels.isEmpty ? Float(0) : audioLevels[clampedIndex]

            let adjustedLevel = pow(level, 0.4)
            let barHeight = max(minBarHeight, CGFloat(adjustedLevel) * waveHeight)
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

        let trackRect = CGRect(x: x, y: y, width: width, height: barHeight)
        let trackPath = CGPath(roundedRect: trackRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
        context.setFillColor(config.colorScheme.trackColor.cgColor)
        context.addPath(trackPath)
        context.fillPath()

        let fillWidth = width * progress
        if fillWidth > 0 {
            let fillRect = CGRect(x: x, y: y, width: fillWidth, height: barHeight)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
            context.setFillColor(config.accentColor.cgColor)
            context.addPath(fillPath)
            context.fillPath()
        }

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

    /// Measures multi-line text height (capped at maxLines).
    private func measureMultiLineTextHeight(_ text: String, font: CTFont, maxWidth: CGFloat, maxLines: Int) -> CGFloat {
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let paragraphStyle = createParagraphStyle()
        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctParagraphKey: paragraphStyle
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let frameHeight = lineHeight * CGFloat(maxLines) + 4 * scale
        let framePath = CGPath(rect: CGRect(x: 0, y: 0, width: maxWidth, height: frameHeight), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        let actualLines = min(lines.count, maxLines)
        return lineHeight * CGFloat(actualLines)
    }

    /// Draws multi-line text using CTFramesetter. Returns total height used.
    @discardableResult
    private func drawMultiLineText(_ text: String, in context: CGContext,
                                    font: CTFont, color: CGColor,
                                    x: CGFloat, y: CGFloat,
                                    maxWidth: CGFloat, maxLines: Int) -> CGFloat {
        var lineBreakMode = CTLineBreakMode.byWordWrapping
        let paragraphStyle: CTParagraphStyle = withUnsafeMutablePointer(to: &lineBreakMode) { modePtr in
            var setting = CTParagraphStyleSetting(
                spec: .lineBreakMode,
                valueSize: MemoryLayout<CTLineBreakMode>.size,
                value: modePtr
            )
            return withUnsafePointer(to: &setting) { settingPtr in
                CTParagraphStyleCreate(settingPtr, 1)
            }
        }

        let attrs: [NSAttributedString.Key: Any] = [
            Self.ctFontKey: font,
            Self.ctColorKey: color,
            Self.ctParagraphKey: paragraphStyle
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)

        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let frameHeight = lineHeight * CGFloat(maxLines) + 4 * scale

        let framePath = CGPath(rect: CGRect(x: x, y: 0, width: maxWidth, height: frameHeight), transform: nil)

        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: 0, y: CGFloat(height) - y - frameHeight)

        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
        CTFrameDraw(frame, context)
        context.restoreGState()

        let lines = CTFrameGetLines(frame) as! [CTLine]
        let actualLines = min(lines.count, maxLines)
        return lineHeight * CGFloat(actualLines)
    }

    private func measureWrappedTextHeight(_ text: String, font: CTFont, maxWidth: CGFloat) -> CGFloat {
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
