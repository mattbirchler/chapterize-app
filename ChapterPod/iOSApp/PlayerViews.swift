//
//  PlayerViews.swift
//  ChapterPod
//
//  The episode's player in three sizes. iPhone: a mini player bar that
//  stays in one place (it never hides for the keyboard) and expands into a
//  full player. iPad: a timeline strip along the bottom. Only the parts
//  that show the time observe the playback clock.
//

#if os(iOS)
import Combine
import SwiftUI

/// The playhead for one document: the live player time while this
/// document's audio is loaded, its saved position otherwise.
private func displayTime(_ time: TimeInterval, document: DocumentState, player: AudioPlayerService) -> TimeInterval {
    player.source == .document(document.id) ? time : document.savedPlaybackPosition
}

private func chapter(at time: TimeInterval, in chapters: [Chapter]) -> (index: Int, chapter: Chapter)? {
    let sorted = chapters.sortedByStartTime()
    guard let index = sorted.lastIndex(where: { $0.startTime <= time + 0.05 }) else { return nil }
    return (index, sorted[index])
}

// MARK: - Mini player

struct MiniPlayerBar: View {
    @ObservedObject var document: DocumentState
    let onPlayPause: () -> Void
    let onAddChapter: () -> Void
    let onExpand: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    private var chapters: [Chapter] { document.episode?.chapters ?? [] }
    private var duration: TimeInterval { document.episode?.duration ?? 0 }
    private var isPlayingHere: Bool { audioPlayer.isPlaying && audioPlayer.source == .document(document.id) }

    var body: some View {
        VStack(spacing: 8) {
            PlaybackTimeReader(audioPlayer.clock) { time in
                MiniProgress(time: displayTime(time, document: document, player: audioPlayer),
                             duration: duration, chapters: chapters)
            }
            HStack(spacing: 12) {
                Button(action: onPlayPause) {
                    Image(systemName: isPlayingHere ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlayingHere ? "Pause" : "Play")

                Button(action: onExpand) {
                    PlaybackTimeReader(audioPlayer.clock) { time in
                        let shown = displayTime(time, document: document, player: audioPlayer)
                        let current = chapter(at: shown, in: chapters)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(current.map { $0.chapter.title.isEmpty ? "Untitled" : $0.chapter.title } ?? (document.episode?.title ?? ""))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("\(TimeFormatter.string(from: shown))\(current.map { " \u{00B7} chapter \($0.index + 1) of \(chapters.count)" } ?? "")")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the full player")

                Button(action: onAddChapter) {
                    Label("Chapter", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Add chapter at playhead")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }
}

/// A thin progress line with a tick at each chapter start.
private struct MiniProgress: View {
    let time: TimeInterval
    let duration: TimeInterval
    let chapters: [Chapter]

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 4)
                Capsule().fill(Color.accentColor)
                    .frame(width: duration > 0 ? max(4, min(width, time / duration * width)) : 0, height: 4)
                ForEach(chapters) { chapter in
                    if duration > 0, chapter.startTime > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.45))
                            .frame(width: 1.5, height: 9)
                            .offset(x: chapter.startTime / duration * width)
                    }
                }
            }
            .frame(height: 9)
        }
        .frame(height: 9)
        .accessibilityHidden(true)
    }
}

// MARK: - Full player

struct FullPlayerView: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    let onPlayPause: () -> Void
    let onAddChapter: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @Environment(\.dismiss) private var dismiss

    private var chapters: [Chapter] { document.episode?.chapters ?? [] }
    private var duration: TimeInterval { document.episode?.duration ?? audioPlayer.duration }
    private var isPlayingHere: Bool { audioPlayer.isPlaying && audioPlayer.source == .document(document.id) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    LargeArtwork(data: document.episode?.artwork)
                        .frame(maxWidth: 260)
                        .padding(.top, 8)

                    PlaybackTimeReader(audioPlayer.clock) { time in
                        let shown = displayTime(time, document: document, player: audioPlayer)
                        let current = chapter(at: shown, in: chapters)
                        VStack(spacing: 4) {
                            Text(current.map { $0.chapter.title.isEmpty ? "Untitled" : $0.chapter.title } ?? "No chapter yet")
                                .font(.title3.weight(.semibold))
                                .multilineTextAlignment(.center)
                            Text(current.map { "Chapter \($0.index + 1) of \(chapters.count)" } ?? (document.episode?.title ?? ""))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(spacing: 6) {
                        ChapterTimeline(
                            chapters: chapters,
                            levels: document.waveformLevels,
                            duration: duration,
                            clock: audioPlayer.clock,
                            onSeek: seek,
                            onMoveChapter: { id, time in editor.setStart(id, time) }
                        )
                        .frame(height: 84)
                        PlaybackTimeReader(audioPlayer.clock) { time in
                            let shown = displayTime(time, document: document, player: audioPlayer)
                            HStack {
                                Text(TimeFormatter.string(from: shown))
                                Spacer()
                                Text("-" + TimeFormatter.string(from: max(0, duration - shown)))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }

                    transport

                    HStack(spacing: 16) {
                        PlaybackSpeedMenu()
                        if !chapters.isEmpty {
                            Menu {
                                ForEach(Array(chapters.sortedByStartTime().enumerated()), id: \.element.id) { index, item in
                                    Button("\(index + 1). \(item.title.isEmpty ? "Untitled" : item.title)") { seek(item.startTime) }
                                }
                            } label: {
                                Label("Chapters", systemImage: "list.bullet")
                                    .font(.subheadline)
                            }
                        }
                    }

                    Button(action: onAddChapter) {
                        Label("Add Chapter Here", systemImage: "plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 14))

                    Text("Drag a marker on the timeline to move its chapter. Undo puts it back.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .navigationTitle(document.episode?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "chevron.down")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    UndoButton(editor: editor)
                }
            }
        }
    }

    private var transport: some View {
        HStack {
            transportButton("backward.end.fill", "Previous chapter", font: .title3) {
                ensureLoaded(); audioPlayer.skipToPreviousChapter(chapters: chapters)
            }
            transportButton("gobackward.15", "Back 15 seconds", font: .title) {
                ensureLoaded(); audioPlayer.skipBackward(15)
            }
            Button(action: onPlayPause) {
                Image(systemName: isPlayingHere ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(isPlayingHere ? "Pause" : "Play")
            transportButton("goforward.30", "Forward 30 seconds", font: .title) {
                ensureLoaded(); audioPlayer.skipForward(30)
            }
            transportButton("forward.end.fill", "Next chapter", font: .title3) {
                ensureLoaded(); audioPlayer.skipToNextChapter(chapters: chapters)
            }
        }
    }

    private func transportButton(_ symbol: String, _ label: String, font: Font, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(font)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func ensureLoaded() {
        guard let url = document.episode?.sourceURL else { return }
        if audioPlayer.loadIfNeeded(from: url, source: .document(document.id)), document.savedPlaybackPosition > 0 {
            audioPlayer.seek(to: document.savedPlaybackPosition)
        }
    }

    private func seek(_ time: TimeInterval) {
        ensureLoaded()
        audioPlayer.seek(to: time)
    }
}

/// Episode artwork at full size, decoded off the main thread.
struct LargeArtwork: View {
    let data: Data?
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(Color.secondary.opacity(0.15))
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "waveform").font(.system(size: 54)).foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
        .task(id: data) {
            guard let data else { image = nil; return }
            image = await Task.detached(priority: .userInitiated) {
                ArtworkThumbnailStore.decodeThumbnail(from: data, maxPixelSize: 900)
            }.value
        }
        .accessibilityHidden(true)
    }
}

// MARK: - iPad timeline bar

struct TimelineBar: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    let onPlayPause: () -> Void
    let onAddChapter: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    private var chapters: [Chapter] { document.episode?.chapters ?? [] }
    private var duration: TimeInterval { document.episode?.duration ?? audioPlayer.duration }
    private var isPlayingHere: Bool { audioPlayer.isPlaying && audioPlayer.source == .document(document.id) }

    var body: some View {
        VStack(spacing: 6) {
            ChapterTimeline(
                chapters: chapters,
                levels: document.waveformLevels,
                duration: duration,
                clock: audioPlayer.clock,
                selectedChapterID: editor.selectedChapterIDs.count == 1 ? editor.selectedChapterIDs.first : nil,
                onSeek: { time in ensureLoaded(); audioPlayer.seek(to: time) },
                onMoveChapter: { id, time in editor.setStart(id, time) }
            )
            .frame(height: 60)
            HStack(spacing: 14) {
                PlaybackTimeReader(audioPlayer.clock) { time in
                    let shown = displayTime(time, document: document, player: audioPlayer)
                    Text("\(TimeFormatter.string(from: shown))  /  -\(TimeFormatter.string(from: max(0, duration - shown)))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    barButton("backward.end.fill", "Previous chapter") { ensureLoaded(); audioPlayer.skipToPreviousChapter(chapters: chapters) }
                    barButton("gobackward.15", "Back 15 seconds") { ensureLoaded(); audioPlayer.skipBackward(15) }
                    Button(action: onPlayPause) {
                        Image(systemName: isPlayingHere ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPlayingHere ? "Pause" : "Play")
                    barButton("goforward.30", "Forward 30 seconds") { ensureLoaded(); audioPlayer.skipForward(30) }
                    barButton("forward.end.fill", "Next chapter") { ensureLoaded(); audioPlayer.skipToNextChapter(chapters: chapters) }
                }
                Spacer(minLength: 0)
                PlaybackSpeedMenu()
                Button(action: onAddChapter) {
                    Label("Chapter", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Add chapter at playhead")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func ensureLoaded() {
        guard let url = document.episode?.sourceURL else { return }
        if audioPlayer.loadIfNeeded(from: url, source: .document(document.id)), document.savedPlaybackPosition > 0 {
            audioPlayer.seek(to: document.savedPlaybackPosition)
        }
    }
}

/// Undo with the action's name, kept current as edits happen.
struct UndoButton: View {
    @ObservedObject var editor: EpisodeEditor
    var showsRedo = false
    @State private var tick = 0

    var body: some View {
        let _ = tick
        let manager = editor.undoManager
        Group {
            Button {
                manager.undo()
            } label: {
                Label(manager.canUndo ? "Undo \(manager.undoActionName)" : "Undo", systemImage: "arrow.uturn.backward")
            }
            // Not while AI chapters generate: the editor refuses edits then,
            // and an undo it refused would be gone from the history.
            .disabled(!manager.canUndo || editor.isLocked)
            .keyboardShortcut("z", modifiers: .command)
            if showsRedo {
                Button {
                    manager.redo()
                } label: {
                    Label(manager.canRedo ? "Redo \(manager.redoActionName)" : "Redo", systemImage: "arrow.uturn.forward")
                }
                .disabled(!manager.canRedo || editor.isLocked)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup, object: manager)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange, object: manager)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange, object: manager)) { _ in tick += 1 }
        .onReceive(editor.document.objectWillChange) { _ in
            DispatchQueue.main.async { tick += 1 }
        }
    }
}
#endif
