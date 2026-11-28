//
//  PlayerComponents.swift
//  ChapterPod
//
//  Transport, speed, and chapter-jump controls shared by the two player cards:
//  NowPlayingCard in Studio (with a waveform and add-chapter-at-playhead) and
//  FeedPlayerCard in Shows (streaming, no waveform). Both drive the same
//  AudioPlayerService, so the only thing that varies is the chapter list they
//  are given.
//

import SwiftUI

/// Layout rule both player cards share.
enum PlayerCardLayout {
    /// The one-row card (artwork, transport, scrubber, speed, trailing button)
    /// needs about this much width before the scrubber has room to be useful.
    /// Below it the card stacks, whatever the size class says: a split view's
    /// detail column is regular width yet can be narrower than a phone, as on
    /// iPhone Duo's inner display, where the scrubber collapsed to nothing.
    static let singleRowMinWidth: CGFloat = 640

    /// Width decides in both directions: a landscape iPhone is compact width
    /// and still has room for one row, which matters there because height is
    /// what it lacks. A width of 0 means the first layout pass hasn't measured
    /// yet, so the size class stands in.
    static func stacks(width: CGFloat, isCompactWidth: Bool) -> Bool {
        guard width > 0 else { return isCompactWidth }
        return width < singleRowMinWidth
    }
}

/// Play/pause flanked by skip and chapter-step buttons.
struct PlayerTransportCluster: View {
    let chapters: [Chapter]
    /// Studio owns the Space shortcut; a second card claiming it would make the
    /// binding ambiguous.
    var claimsSpaceShortcut = true
    /// Touch layout: the cluster spans the full width and splits it evenly, so
    /// every button clears the 44pt minimum instead of being a glyph-sized
    /// target wedged against its neighbours. The cards give it a row of its own
    /// on compact width to make the room for this.
    var isTouchLayout = false

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    /// Chapter-stepping is secondary, so it stays visually quieter than the
    /// skip buttons even when its tap target grows.
    private var stepFont: Font { isTouchLayout ? .subheadline : .caption }

    var body: some View {
        HStack(spacing: isTouchLayout ? 0 : 10) {
            transportButton(help: "Previous chapter", disabled: chapters.isEmpty) {
                audioPlayer.skipToPreviousChapter(chapters: chapters)
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(stepFont)
                    .foregroundStyle(.secondary)
            }

            transportButton(help: "Back 15 seconds") {
                audioPlayer.skipBackward(15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.title3)
            }

            playPauseButton

            transportButton(help: "Forward 30 seconds") {
                audioPlayer.skipForward(30)
            } label: {
                Image(systemName: "goforward.30")
                    .font(.title3)
            }

            transportButton(help: "Next chapter", disabled: chapters.isEmpty) {
                audioPlayer.skipToNextChapter(chapters: chapters)
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(stepFont)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: isTouchLayout ? .infinity : nil)
    }

    /// A transport button plus, in touch layout, an even share of the row as
    /// its hit area. `contentShape` is what makes the padding tappable rather
    /// than just empty space around the glyph.
    private func transportButton(
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .modifier(TransportHitArea(isTouchLayout: isTouchLayout))
            .disabled(disabled)
            .help(help)
    }

    @ViewBuilder
    private var playPauseButton: some View {
        let button = Button {
            audioPlayer.togglePlayPause()
        } label: {
            Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                .font(.title)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .modifier(TransportHitArea(isTouchLayout: isTouchLayout))
        .help(audioPlayer.isPlaying ? "Pause" : "Play")

        if claimsSpaceShortcut {
            button.keyboardShortcut(.space, modifiers: [])
        } else {
            button
        }
    }
}

/// Grows a transport button to an even share of the row with a 44pt minimum
/// height, or leaves it exactly as it was on pointer-driven layouts.
private struct TransportHitArea: ViewModifier {
    let isTouchLayout: Bool

    func body(content: Content) -> some View {
        if isTouchLayout {
            content
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        } else {
            content
        }
    }
}

/// Playback rate picker. The rate is global and persisted, so both cards show
/// and set the same value.
struct PlaybackSpeedMenu: View {
    @EnvironmentObject private var audioPlayer: AudioPlayerService

    private static let speeds: [Float] = AudioPlayerService.supportedPlaybackRates

    var body: some View {
        Menu {
            ForEach(Self.speeds, id: \.self) { speed in
                Button {
                    audioPlayer.playbackRate = speed
                } label: {
                    if speed == audioPlayer.playbackRate {
                        Label(Self.label(speed), systemImage: "checkmark")
                    } else {
                        Text(Self.label(speed))
                    }
                }
            }
        } label: {
            Text(Self.label(audioPlayer.playbackRate))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback speed")
    }

    static func label(_ speed: Float) -> String {
        let formatted = speed.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", speed)
            : String(format: "%g", speed)
        return "\(formatted)x"
    }
}

/// Current chapter caption that opens into a jump-to-chapter menu. Renders
/// nothing until playback reaches the first chapter.
struct ChapterJumpMenu: View {
    let chapters: [Chapter]

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    private var sortedChapters: [Chapter] {
        chapters.sortedByStartTime()
    }

    var body: some View {
        // Only this reader hears the playhead, not the whole card.
        PlaybackTimeReader(audioPlayer.clock) { time in
            menu(at: time)
        }
    }

    @ViewBuilder
    private func menu(at time: TimeInterval) -> some View {
        let sorted = sortedChapters
        if let index = sorted.lastIndex(where: { $0.startTime <= time + 0.5 }) {
            let chapter = sorted[index]
            Menu {
                ForEach(Array(sorted.enumerated()), id: \.element.id) { position, item in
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
}

/// Elapsed time, scrubber, and time remaining. `levels` is nil for streamed
/// audio, which drops WaveformScrubberView to its plain progress bar.
struct PlayerScrubberRow: View {
    let levels: [Float]?
    let chapters: [Chapter]

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    var body: some View {
        PlaybackTimeReader(audioPlayer.clock) { time in
            row(at: time)
        }
    }

    private func row(at currentTime: TimeInterval) -> some View {
        HStack(spacing: 12) {
            Text(TimeFormatter.string(from: currentTime))
                .font(.system(.subheadline, design: .monospaced))
                .contentTransition(.numericText())
                .animation(.linear(duration: 0.2), value: currentTime)

            WaveformScrubberView(
                levels: levels,
                chapters: chapters,
                duration: audioPlayer.duration,
                currentTime: currentTime,
                onSeek: { time in
                    audioPlayer.seek(to: time)
                }
            )

            Text("-" + TimeFormatter.string(from: max(0, audioPlayer.duration - currentTime)))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText(countsDown: true))
                .animation(.linear(duration: 0.2), value: currentTime)
        }
    }
}

/// Small rounded artwork used at the leading edge of both player cards.
struct PlayerArtworkThumb: View, Equatable {
    let artwork: Data

    var body: some View {
        if let image = PlatformImage(data: artwork) {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}
