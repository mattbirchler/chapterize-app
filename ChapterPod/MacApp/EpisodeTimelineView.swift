//
//  EpisodeTimelineView.swift
//  ChapterPod
//
//  The strip along the bottom of an episode window: transport buttons, a
//  waveform with chapter regions and markers, the clock and speed. The
//  waveform is drawn once per size into a cached image; the playhead is a
//  single layer that moves on its own, so a playback tick redraws nothing.
//

#if os(macOS)
import AppKit
import QuartzCore

@MainActor
protocol TimelineDelegate: AnyObject {
    func timelineSeek(to time: TimeInterval)
    func timelineMoveChapter(_ id: UUID, to time: TimeInterval)
    func timelineSelectChapter(_ id: UUID)
}

final class EpisodeTimelineView: NSView {
    weak var delegate: TimelineDelegate?

    var duration: TimeInterval = 0 { didSet { if duration != oldValue { invalidateWaveform() } } }
    var levels: [Float]? { didSet { invalidateWaveform() } }
    var chapters: [Chapter] = [] { didSet { if chapters != oldValue { invalidateWaveform(); needsDisplay = true } } }
    var selectedChapterIDs: Set<UUID> = [] { didSet { if selectedChapterIDs != oldValue { needsDisplay = true } } }

    private var playheadTime: TimeInterval = 0
    private let playheadLayer = CALayer()
    private var waveformImage: CGImage?
    private var waveformSize: CGSize = .zero

    private enum Drag { case none, scrub, marker(UUID, original: TimeInterval) }
    private var drag: Drag = .none
    private var dragTime: TimeInterval?
    private var trackingArea: NSTrackingArea?

    private static let markerTop: CGFloat = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        playheadLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        playheadLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(playheadLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Timeline")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    // MARK: - Geometry

    private func x(for time: TimeInterval) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(time / duration) * bounds.width
    }

    private func time(at x: CGFloat) -> TimeInterval {
        guard bounds.width > 0, duration > 0 else { return 0 }
        return min(max(0, TimeInterval(x / bounds.width) * duration), duration)
    }

    private func markerHit(at point: CGPoint) -> Chapter? {
        let candidates = chapters.map { ($0, abs(x(for: $0.startTime) - point.x)) }.filter { $0.1 <= 5 }
        return candidates.min { $0.1 < $1.1 }?.0
    }

    // MARK: - Playhead

    func setPlayhead(_ time: TimeInterval) {
        playheadTime = time
        if case .scrub = drag { return }
        positionPlayhead(at: time)
    }

    private func positionPlayhead(at time: TimeInterval) {
        playheadLayer.isHidden = duration <= 0
        playheadLayer.bounds = CGRect(x: 0, y: 0, width: 2, height: bounds.height)
        playheadLayer.position = CGPoint(x: x(for: time), y: 0)
        setAccessibilityValue(MacTime.format(time))
    }

    override func layout() {
        super.layout()
        positionPlayhead(at: dragTime ?? playheadTime)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateWaveform()
    }

    // MARK: - Drawing

    private func invalidateWaveform() {
        waveformImage = nil
        needsDisplay = true
    }

    private static let palette: [NSColor] = [.systemBlue, .systemTeal, .systemIndigo, .systemPurple, .systemPink, .systemOrange, .systemGreen]

    static func color(forChapterAt index: Int) -> NSColor {
        palette[index % palette.count]
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.textBackgroundColor.withAlphaComponent(0.6).setFill()
            bounds.fill()

            if waveformImage == nil || waveformSize != bounds.size { renderWaveform() }
            if let image = waveformImage, let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.translateBy(x: 0, y: bounds.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
                context.restoreGState()
            }

            drawMarkers()
            playheadLayer.backgroundColor = NSColor.labelColor.cgColor
        }
    }

    private func renderWaveform() {
        waveformSize = bounds.size
        let scale = window?.backingScaleFactor ?? 2
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { waveformImage = nil; return }
        context.scaleBy(x: scale, y: scale)
        // CGContext is bottom-left origin; flip to match the view.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)

        // Chapter regions, alternating tint.
        for (index, chapter) in chapters.enumerated() {
            let start = x(for: chapter.startTime)
            let end = index + 1 < chapters.count ? x(for: chapters[index + 1].startTime) : bounds.width
            context.setFillColor(Self.color(forChapterAt: index).withAlphaComponent(index % 2 == 0 ? 0.10 : 0.05).cgColor)
            context.fill(CGRect(x: start, y: 0, width: max(0, end - start), height: bounds.height))
        }

        // Waveform bars.
        let mid = bounds.height / 2 + 4
        let maxHalf = (bounds.height - 14) / 2
        context.setFillColor(NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
        if let levels, !levels.isEmpty {
            let barWidth: CGFloat = 2, gap: CGFloat = 1
            let count = Int(bounds.width / (barWidth + gap))
            guard count > 0 else { waveformImage = context.makeImage(); return }
            for i in 0..<count {
                let from = i * levels.count / count, to = max(from + 1, (i + 1) * levels.count / count)
                let slice = levels[from..<min(to, levels.count)]
                let peak = CGFloat(slice.max() ?? 0)
                let half = max(0.5, min(1, peak) * maxHalf)
                context.fill(CGRect(x: CGFloat(i) * (barWidth + gap), y: mid - half, width: barWidth, height: half * 2))
            }
        } else {
            context.fill(CGRect(x: 0, y: mid - 0.5, width: bounds.width, height: 1))
        }
        waveformImage = context.makeImage()
    }

    private func drawMarkers() {
        let font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        var lastLabelEnd: CGFloat = -.greatestFiniteMagnitude
        for (index, chapter) in chapters.enumerated() {
            let isSelected = selectedChapterIDs.contains(chapter.id)
            var time = chapter.startTime
            if case .marker(let id, _) = drag, id == chapter.id, let dragTime { time = dragTime }
            let px = round(x(for: time)) + 0.5
            let color = Self.color(forChapterAt: index)
            color.setFill()
            NSRect(x: px - (isSelected ? 1 : 0.5), y: 0, width: isSelected ? 2 : 1, height: bounds.height).fill()
            let flag = NSBezierPath()
            flag.move(to: NSPoint(x: px - 4, y: 0))
            flag.line(to: NSPoint(x: px + 4, y: 0))
            flag.line(to: NSPoint(x: px, y: 6))
            flag.close()
            flag.fill()

            // Titles where there is room, never overlapping.
            let title = chapter.title.isEmpty ? "Untitled" : chapter.title
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isSelected ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ]
            let size = (title as NSString).size(withAttributes: attributes)
            let next = index + 1 < chapters.count ? x(for: chapters[index + 1].startTime) : bounds.width
            let room = next - px - 8
            if px + 4 > lastLabelEnd, room > 24 {
                let rect = NSRect(x: px + 4, y: 1, width: min(size.width, room), height: size.height)
                (title as NSString).draw(with: rect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attributes)
                lastLabelEnd = rect.maxX + 4
            }
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let chapter = markerHit(at: point) {
            drag = .marker(chapter.id, original: chapter.startTime)
            dragTime = chapter.startTime
            delegate?.timelineSelectChapter(chapter.id)
            NSCursor.resizeLeftRight.set()
        } else {
            drag = .scrub
            dragTime = time(at: point.x)
            positionPlayhead(at: dragTime ?? 0)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        var t = time(at: point.x)
        switch drag {
        case .scrub:
            dragTime = t
            positionPlayhead(at: t)
        case .marker:
            // Snap to the playhead when close, which is usually what you want.
            if abs(x(for: playheadTime) - point.x) < 4 { t = playheadTime }
            dragTime = (t * 10).rounded() / 10
            needsDisplay = true
        case .none: break
        }
        toolTip = MacTime.format(t)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = .none
            dragTime = nil
            needsDisplay = true
            NSCursor.arrow.set()
        }
        switch drag {
        case .scrub:
            if let dragTime { delegate?.timelineSeek(to: dragTime) }
        case .marker(let id, let original):
            if let dragTime, abs(dragTime - original) >= 0.05 {
                delegate?.timelineMoveChapter(id, to: dragTime)
            }
        case .none: break
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let chapter = markerHit(at: point) {
            NSCursor.resizeLeftRight.set()
            toolTip = "\(chapter.title.isEmpty ? "Untitled" : chapter.title), \(MacTime.format(chapter.startTime)). Drag to move."
        } else {
            NSCursor.arrow.set()
            let t = time(at: point.x)
            let chapter = chapters.last { $0.startTime <= t }
            toolTip = [MacTime.format(t), chapter.map { $0.title }].compactMap { $0 }.joined(separator: "  ")
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }
}

// MARK: - Transport bar

@MainActor
protocol TransportBarDelegate: TimelineDelegate {
    func transportTogglePlay()
    func transportSkip(by seconds: TimeInterval)
    func transportPreviousChapter()
    func transportNextChapter()
    func transportAddChapter()
    func transportSetRate(_ rate: Float)
}

final class TransportBar: NSView {
    weak var delegate: TransportBarDelegate? {
        didSet { timeline.delegate = delegate }
    }

    let timeline = EpisodeTimelineView()
    private let playButton = NSButton()
    private let clock = NSTextField(labelWithString: "0:00")
    private let remaining = NSTextField(labelWithString: "")
    private let speedPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    override init(frame: NSRect) {
        super.init(frame: frame)

        let effect = NSVisualEffectView()
        effect.material = .titlebar
        effect.blendingMode = .withinWindow
        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)

        let previous = Self.button("backward.end.fill", "Previous Chapter", #selector(previousChapter))
        let back = Self.button("gobackward.15", "Back 15 Seconds", #selector(back15))
        configure(playButton, "play.fill", "Play", #selector(togglePlay))
        playButton.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        let forward = Self.button("goforward.30", "Forward 30 Seconds", #selector(forward30))
        let next = Self.button("forward.end.fill", "Next Chapter", #selector(nextChapter))
        for button in [previous, back, forward, next] { button.target = self }
        playButton.target = self

        let transport = NSStackView(views: [previous, back, playButton, forward, next])
        transport.spacing = 2

        clock.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        clock.setAccessibilityLabel("Current time")
        remaining.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        remaining.textColor = .secondaryLabelColor
        let clocks = NSStackView(views: [clock, remaining])
        clocks.orientation = .vertical
        clocks.alignment = .leading
        clocks.spacing = 0
        clocks.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        for rate in AudioPlayerService.supportedPlaybackRates {
            speedPopup.addItem(withTitle: String(format: "%g\u{00D7}", rate))
            speedPopup.lastItem?.tag = Int(rate * 100)
        }
        speedPopup.controlSize = .small
        speedPopup.target = self
        speedPopup.action = #selector(speedChanged)
        speedPopup.toolTip = "Playback speed"

        let add = Self.button("plus.circle.fill", "Add Chapter at Playhead (M)", #selector(addChapter))
        add.target = self
        add.contentTintColor = .controlAccentColor

        timeline.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: [transport, clocks, timeline, speedPopup, add])
        row.spacing = 12
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        timeline.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(row)

        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            timeline.heightAnchor.constraint(equalToConstant: 56),
            timeline.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            heightAnchor.constraint(equalToConstant: 72),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton()
        configureStatic(button, symbol, label, action)
        return button
    }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        Self.configureStatic(button, symbol, label, action)
    }

    private static func configureStatic(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        button.toolTip = label
        button.action = action
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    func update(time: TimeInterval, duration: TimeInterval) {
        timeline.duration = duration
        timeline.setPlayhead(time)
        // Whole seconds: tenths flicker too fast to read while playing.
        let text = TimeFormatter.string(from: floor(max(0, time)))
        if clock.stringValue != text { clock.stringValue = text }
        let left = duration > 0 ? "\u{2212}" + TimeFormatter.string(from: max(0, duration - time)) : ""
        if remaining.stringValue != left { remaining.stringValue = left }
    }

    func setPlaying(_ playing: Bool) {
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: playing ? "Pause" : "Play")
        playButton.toolTip = playing ? "Pause (Space)" : "Play (Space)"
        playButton.setAccessibilityLabel(playing ? "Pause" : "Play")
    }

    func setRate(_ rate: Float) {
        speedPopup.selectItem(withTag: Int(rate * 100))
    }

    @objc private func togglePlay() { delegate?.transportTogglePlay() }
    @objc private func back15() { delegate?.transportSkip(by: -15) }
    @objc private func forward30() { delegate?.transportSkip(by: 30) }
    @objc private func previousChapter() { delegate?.transportPreviousChapter() }
    @objc private func nextChapter() { delegate?.transportNextChapter() }
    @objc private func addChapter() { delegate?.transportAddChapter() }
    @objc private func speedChanged() {
        delegate?.transportSetRate(Float(speedPopup.selectedTag()) / 100)
    }
}
#endif
