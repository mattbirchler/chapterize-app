//
//  NowPlayingBridge.swift
//  ChapterPod
//
//  Publishes the shared player's state to the system Now Playing surfaces
//  (Lock Screen, Control Center, Dynamic Island, StandBy, CarPlay, the Mac
//  menu bar) and routes the remote commands they send back into the player.
//
//  Two implementations sit behind one protocol. On iOS 27 and macOS 27 the
//  NowPlaying framework's `MediaSession` observes a `@Observable` model and
//  keeps every surface in sync itself, and because it exists on macOS the Mac
//  gets Now Playing for the first time. On iOS 26 the older
//  `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter` pair does the same job
//  by hand, exactly as it did before the framework existed. macOS 26 has no
//  bridge and gets the no-op.
//

import CryptoKit
import Foundation
import ImageIO
import Observation
import os
#if os(iOS)
import MediaPlayer
import UIKit
#endif
#if canImport(NowPlaying)
import NowPlaying
#endif

/// Everything the system needs to describe what is playing, beyond the
/// timing the player already tracks.
struct NowPlayingTrack: Equatable {
    var title: String = "Unknown"
    var showName: String?
    var artwork: Data?
    var releaseDate: Date?
    /// Chapters drive the next/previous commands so the Lock Screen jumps by
    /// chapter, the way a listener's podcast app would.
    var chapters: [Chapter] = []
}

/// Transient playback state pushed on every change (play, pause, seek, rate,
/// metadata). Never pushed on the 0.1s time tick: both backends extrapolate
/// elapsed time from a timestamp, so ticking would only churn.
struct NowPlayingPlayback {
    var duration: TimeInterval
    var currentTime: TimeInterval
    var isPlaying: Bool
    var rate: Float
}

@MainActor
protocol NowPlayingBridge: AnyObject {
    func update(track: NowPlayingTrack, playback: NowPlayingPlayback)
    func clear()
}

/// Picks the best backend for the running OS. The player owns the result and
/// the backend holds the player weakly, so neither side keeps the other alive.
@MainActor
enum NowPlayingBridgeFactory {
    static func make(for player: AudioPlayerService) -> any NowPlayingBridge {
        #if canImport(NowPlaying)
        if #available(iOS 27, macOS 27, *) {
            return MediaSessionNowPlayingBridge(player: player)
        }
        #endif
        #if os(iOS)
        return LegacyNowPlayingBridge(player: player)
        #else
        return NoopNowPlayingBridge()
        #endif
    }
}

@MainActor
final class NoopNowPlayingBridge: NowPlayingBridge {
    func update(track: NowPlayingTrack, playback: NowPlayingPlayback) {}
    func clear() {}
}

// MARK: - NowPlaying framework (iOS 27 / macOS 27)

#if canImport(NowPlaying)
/// What `MediaSession` observes. Stored properties are the source of truth;
/// the protocol requirements are computed off them so a change to any stored
/// value is what triggers the session to re-read `content`, `playbackSnapshot`,
/// or `commands`.
@available(iOS 27, macOS 27, *)
@MainActor
@Observable
final class PlayerMediaSessionModel: MediaSessionRepresentable {
    nonisolated let id = "birchtree.ChapterPod.player"

    private(set) var track = NowPlayingTrack()
    private(set) var duration: TimeInterval = 0
    private(set) var snapshot: MediaPlaybackSnapshot?
    private(set) var hasContent = false
    /// Content ids are unique per launch: the system caches by id across
    /// processes, so a fresh launch reusing "player.1" would inherit whatever
    /// the previous run had told it about that item.
    private let launchToken = UUID().uuidString
    /// Bumped per loaded track so the content id changes with the episode.
    private(set) var contentGeneration = 0
    /// Artwork ids are a digest of the bytes, so the same picture is cached
    /// and a different picture is refetched, regardless of launch.
    private(set) var artworkID: String?

    private weak var player: AudioPlayerService?

    init(player: AudioPlayerService) {
        self.player = player
    }

    func apply(track newTrack: NowPlayingTrack, playback: NowPlayingPlayback) {
        if newTrack.artwork != track.artwork || !hasContent {
            artworkID = newTrack.artwork.map(Self.digest)
        }
        if newTrack.title != track.title || newTrack.showName != track.showName || !hasContent {
            contentGeneration += 1
        }
        track = newTrack
        duration = playback.duration
        hasContent = true
        snapshot = MediaPlaybackSnapshot(
            state: playback.isPlaying ? .playing(rate: playback.rate) : .paused,
            defaultPlaybackRate: playback.rate,
            elapsedTime: playback.currentTime,
            timestamp: Date()
        )
    }

    func clear() {
        hasContent = false
        track = NowPlayingTrack()
        duration = 0
        snapshot = MediaPlaybackSnapshot(state: .stopped)
    }

    // MARK: MediaSessionRepresentable

    var content: (any MediaContentRepresentable)? {
        guard hasContent else { return nil }
        let artwork: Artwork? = track.artwork.map { data in
            Artwork(id: artworkID ?? Self.digest(data)) { size in
                try Self.artworkRepresentation(for: data, requestedSize: size)
            }
        }
        return PodcastContent(
            id: "\(id).\(launchToken).\(contentGeneration)",
            episodeTitle: track.title,
            showName: track.showName ?? "Chapterize",
            releaseDate: track.releaseDate,
            type: .audio,
            duration: duration > 0 ? .finite(duration) : nil,
            artwork: artwork
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? { snapshot }

    nonisolated private static let log = Logger(subsystem: "birchtree.ChapterPod", category: "NowPlaying")

    nonisolated private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The system asks for artwork at a specific pixel size (224x224 for the
    /// Mac menu bar popover) and, on the 27 betas, `ArtworkRepresentation`
    /// accepts JPEG bytes only: PNG data and `init(cgImage:)` both throw
    /// `noRepresentationAvailable`, which the system renders as a silent
    /// placeholder. So decode the stored bytes, aspect-fill them into the
    /// requested size, and hand over a JPEG. Verified against macOS 27 beta
    /// by trying each representation in turn.
    nonisolated private static func artworkRepresentation(for data: Data, requestedSize: CGSize) throws -> ArtworkRepresentation {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            log.error("Could not decode artwork (\(data.count, privacy: .public) bytes)")
            throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
        }
        let target = (requestedSize.width >= 1 && requestedSize.height >= 1)
            ? requestedSize
            : CGSize(width: image.width, height: image.height)
        guard let scaled = resized(image, filling: target),
              let jpeg = encoded(scaled, type: "public.jpeg") else {
            log.error("Could not scale artwork \(image.width, privacy: .public)x\(image.height, privacy: .public) to \(Int(target.width), privacy: .public)x\(Int(target.height), privacy: .public)")
            throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
        }
        do {
            return try ArtworkRepresentation(data: jpeg)
        } catch {
            log.error("ArtworkRepresentation rejected \(jpeg.count, privacy: .public) byte JPEG at \(scaled.width, privacy: .public)x\(scaled.height, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    nonisolated private static func encoded(_ image: CGImage, type: String) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Aspect-fill `image` into a bitmap of exactly `size` pixels.
    nonisolated private static func resized(_ image: CGImage, filling size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high

        let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let drawWidth = CGFloat(image.width) * scale
        let drawHeight = CGFloat(image.height) * scale
        let drawRect = CGRect(
            x: (size.width - drawWidth) / 2,
            y: (size.height - drawHeight) / 2,
            width: drawWidth,
            height: drawHeight
        )
        context.draw(image, in: drawRect)
        return context.makeImage()
    }

    var commands: [MediaCommand] {
        var commands: [MediaCommand] = [
            .play { [weak player] in player?.play() },
            .pause { [weak player] in player?.pause() },
            .togglePlayPause { [weak player] in player?.togglePlayPause() },
            .skipForward(preferredIntervals: [30]) { [weak player] interval in
                player?.skipForward(interval)
            },
            .skipBackward(preferredIntervals: [15]) { [weak player] interval in
                player?.skipBackward(interval)
            },
            .seekToPosition { [weak player] position in player?.seek(to: position) },
            .changePlaybackRate(supported: AudioPlayerService.supportedPlaybackRates) { [weak player] rate in
                player?.playbackRate = rate
            }
        ]
        // Only offer chapter jumps when there are chapters to jump between;
        // otherwise the surfaces fall back to the skip intervals.
        if !track.chapters.isEmpty {
            let chapters = track.chapters
            commands.append(.next { [weak player] in player?.skipToNextChapter(chapters: chapters) })
            commands.append(.previous { [weak player] in player?.skipToPreviousChapter(chapters: chapters) })
        }
        return commands
    }
}

@available(iOS 27, macOS 27, *)
@MainActor
final class MediaSessionNowPlayingBridge: NowPlayingBridge {
    private let model: PlayerMediaSessionModel
    private let session: MediaSession<PlayerMediaSessionModel>
    private var requestedPrimary = false

    init(player: AudioPlayerService) {
        model = PlayerMediaSessionModel(player: player)
        session = MediaSession(model)
    }

    func update(track: NowPlayingTrack, playback: NowPlayingPlayback) {
        model.apply(track: track, playback: playback)
        if playback.isPlaying {
            becomePrimaryIfNeeded()
        }
    }

    func clear() {
        model.clear()
        requestedPrimary = false
    }

    /// The first time this session actually plays, ask to be the app's
    /// primary session (and on iOS the system's Now Playing app). Both are
    /// best-effort: the system may already treat us as primary because the
    /// audio session is active, and a refusal is not worth surfacing.
    private func becomePrimaryIfNeeded() {
        guard !requestedPrimary else { return }
        requestedPrimary = true
        Task { [session] in
            try? await session.requestToBecomeApplicationPrimary()
            #if os(iOS)
            try? await session.requestToBecomeSystemPrimary()
            #endif
        }
    }
}
#endif

// MARK: - MediaPlayer (iOS 26)

#if os(iOS)
@MainActor
final class LegacyNowPlayingBridge: NowPlayingBridge {
    private weak var player: AudioPlayerService?
    private var hasChapters = false

    init(player: AudioPlayerService) {
        self.player = player
        setupRemoteCommandCenter()
    }

    func update(track: NowPlayingTrack, playback: NowPlayingPlayback) {
        var info = [String: Any]()
        info[MPMediaItemPropertyTitle] = track.title
        if let showName = track.showName {
            info[MPMediaItemPropertyAlbumTitle] = showName
        }
        info[MPMediaItemPropertyPlaybackDuration] = playback.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = playback.currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = playback.isPlaying ? Double(playback.rate) : 0.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue

        if let artworkData = track.artwork, let image = UIImage(data: artworkData) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        if hasChapters != !track.chapters.isEmpty {
            hasChapters = !track.chapters.isEmpty
            let center = MPRemoteCommandCenter.shared()
            center.nextTrackCommand.isEnabled = hasChapters
            center.previousTrackCommand.isEnabled = hasChapters
        }
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func setupRemoteCommandCenter() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player?.play() }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player?.pause() }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player?.togglePlayPause() }
            return .success
        }

        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [30]
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player?.skipForward(30) }
            return .success
        }

        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.player?.skipBackward(15) }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.player?.seek(to: positionEvent.positionTime) }
            return .success
        }

        commandCenter.changePlaybackRateCommand.isEnabled = true
        commandCenter.changePlaybackRateCommand.supportedPlaybackRates =
            AudioPlayerService.supportedPlaybackRates.map { NSNumber(value: $0) }
        commandCenter.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let rateEvent = event as? MPChangePlaybackRateCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.player?.playbackRate = rateEvent.playbackRate }
            return .success
        }

        // Chapter jumps. Disabled until a track with chapters is loaded.
        commandCenter.nextTrackCommand.isEnabled = false
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let player = self?.player else { return }
                player.skipToNextChapter(chapters: player.track.chapters)
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = false
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let player = self?.player else { return }
                player.skipToPreviousChapter(chapters: player.track.chapters)
            }
            return .success
        }
    }
}
#endif
