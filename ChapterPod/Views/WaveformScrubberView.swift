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
    @Environment(\.documentTint) private var documentTint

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
                context.fill(path, with: .color(played ? documentTint : Color.secondary.opacity(0.35)))
            }
        }
    }

    private func placeholder(size: CGSize) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 6)

            Capsule()
                .fill(documentTint)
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
