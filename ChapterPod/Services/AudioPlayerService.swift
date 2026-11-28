//
//  AudioPlayerService.swift
//  ChapterPod
//
//  Created by Claude on 1/3/26.
//

import AVFoundation
import Combine

/// What the shared player currently holds. There is one `AudioPlayerService`
/// for the whole app, so Studio and Shows have to be able to tell whose audio
/// is loaded: without this the editor's `onAppear` would reload its own
/// document over a Dashboard episode the moment you switched modes.
enum PlaybackSource: Equatable {
    /// A Studio document, keyed by `DocumentState.id`.
    case document(UUID)
    /// A streamed episode from a show's feed, keyed by `FeedEpisode.id`.
    case feedEpisode(UUID)
}

@MainActor
class AudioPlayerService: ObservableObject {
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var duration: TimeInterval = 0

    /// The playhead. Deliberately not published here: it changes ten times a
    /// second, and every observer of this object would redraw with it. Views
    /// that show the time observe `clock` instead.
    let clock: PlaybackClock
    private let setClockTime: (TimeInterval) -> Void
    private(set) var currentTime: TimeInterval = 0 {
        didSet { setClockTime(currentTime) }
    }

    /// Whose audio is loaded, nil when the player is empty.
    @Published private(set) var source: PlaybackSource?

    /// The URL backing the loaded audio. Tracked alongside `source` because a
    /// document's URL changes under it (background conversion finishing, audio
    /// arriving from iCloud) and that still needs a reload.
    private(set) var loadedURL: URL?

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

    /// The rates the speed menu and the system Now Playing surfaces offer.
    static let supportedPlaybackRates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()

    /// What the system Now Playing surfaces show for the loaded audio.
    private(set) var track = NowPlayingTrack()
    /// Lock Screen / Control Center / menu bar bridge. Created lazily because
    /// the backend holds `self` weakly and needs a fully initialized player.
    private lazy var nowPlaying: any NowPlayingBridge = NowPlayingBridgeFactory.make(for: self)

    init() {
        let (clock, setClockTime) = PlaybackClock.make()
        self.clock = clock
        self.setClockTime = setClockTime
        let storedRate = UserDefaults.standard.float(forKey: "playbackRate")
        playbackRate = storedRate > 0 ? storedRate : 1.0
        configureAudioSession()
    }

    // MARK: - Audio Session

    #if os(iOS)
    /// Kept apart from `cancellables`, which belong to the loaded item.
    private var sessionObservers = Set<AnyCancellable>()
    /// True while a phone call, Siri or an alarm has taken the audio away
    /// from playback that was running, so it can pick up again afterwards.
    private var resumeAfterInterruption = false
    #endif

    /// Sets the category only. The session is activated when playback
    /// actually starts: activating it at launch silenced whatever music or
    /// podcast was playing in another app before the user had pressed
    /// anything.
    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
        } catch {
            print("⚠️ Failed to configure audio session: \(error)")
        }

        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification, object: session)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.handleInterruption(note) }
            .store(in: &sessionObservers)
        center.publisher(for: AVAudioSession.routeChangeNotification, object: session)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in self?.handleRouteChange(note) }
            .store(in: &sessionObservers)
        #endif
    }

    #if os(iOS)
    /// A call, Siri or an alarm pauses the player on the system's side. The
    /// app's own state has to follow, or every transport shows Pause over
    /// silence and Play needs two taps.
    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            if isPlaying { pause() }
        case .ended:
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            if resumeAfterInterruption, shouldResume { play() }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    /// Headphones unplugged or a speaker disconnected: pause, so the
    /// episode does not carry on out loud from the phone.
    private func handleRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        if isPlaying { pause() }
    }
    #endif

    // MARK: - Now Playing

    private func updateNowPlayingInfo() {
        // Nothing loaded means nothing to advertise; `stop()` already cleared.
        guard player != nil else { return }
        nowPlaying.update(
            track: track,
            playback: NowPlayingPlayback(
                duration: duration,
                currentTime: currentTime,
                isPlaying: isPlaying,
                rate: playbackRate
            )
        )
    }

    /// Set the metadata the system shows for the loaded audio. Chapters feed
    /// the next/previous chapter commands; pass `updateChapters` when they
    /// change later without reloading.
    func setTrackInfo(
        title: String,
        showName: String? = nil,
        artwork: Data?,
        releaseDate: Date? = nil,
        chapters: [Chapter] = []
    ) {
        track = NowPlayingTrack(
            title: title,
            showName: showName,
            artwork: artwork,
            releaseDate: releaseDate,
            chapters: chapters
        )
        updateNowPlayingInfo()
    }

    /// Refresh only the chapter list the remote next/previous commands use.
    func updateChapters(_ chapters: [Chapter]) {
        guard chapters != track.chapters else { return }
        track.chapters = chapters
        updateNowPlayingInfo()
    }

    // MARK: - Lifecycle

    /// Load `url` unless it is already the loaded audio for `source`, so a view
    /// can call this freely on appear without interrupting playback it started
    /// itself. Returns true when it actually loaded.
    @discardableResult
    func loadIfNeeded(from url: URL, source: PlaybackSource) -> Bool {
        if self.source == source, loadedURL == url { return false }
        loadAudio(from: url, source: source)
        return true
    }

    func loadAudio(from url: URL, source: PlaybackSource? = nil) {
        // Clean up previous player
        stop()

        self.source = source
        loadedURL = url

        let playerItem = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: playerItem)

        // Get duration
        Task {
            if let duration = try? await playerItem.asset.load(.duration), duration.seconds.isFinite {
                self.duration = duration.seconds
                self.updateNowPlayingInfo()
            }
        }

        // Observe playback time
        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                if time.seconds.isFinite {
                    self.currentTime = time.seconds
                }
                // A streamed episode often has no usable duration until enough
                // of it has arrived, so keep checking until one shows up.
                if self.duration <= 0, let itemDuration = self.player?.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                    self.updateNowPlayingInfo()
                }
            }
        }

        // Observe when playback ends
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: playerItem)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.isPlaying = false
                    self?.seek(to: 0)
                }
            }
            .store(in: &cancellables)
    }

    func play() {
        // Without a loaded player there is nothing to play; reporting
        // isPlaying = true here would show a playing transport over silence
        // (e.g. right after a swap stopped the player and nothing has
        // reloaded it yet).
        guard player != nil else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player?.rate = playbackRate
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seek(to time: TimeInterval) {
        let cmTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
        updateNowPlayingInfo()
    }

    func seekAndPlay(to time: TimeInterval) {
        seek(to: time)
        play()
    }

    func skipForward(_ seconds: TimeInterval = 30) {
        let newTime = min(currentTime + seconds, duration)
        seek(to: newTime)
    }

    func skipBackward(_ seconds: TimeInterval = 15) {
        let newTime = max(currentTime - seconds, 0)
        seek(to: newTime)
    }

    func skipToNextChapter(chapters: [Chapter]) {
        let sorted = chapters.sortedByStartTime()
        if let next = sorted.first(where: { $0.startTime > currentTime + 0.5 }) {
            seekAndPlay(to: next.startTime)
        }
    }

    func skipToPreviousChapter(chapters: [Chapter]) {
        let sorted = chapters.sortedByStartTime()
        // If we're more than 2 seconds into the current chapter, go to its start.
        // Otherwise go to the previous chapter.
        let threshold = currentTime - 2.0
        if let prev = sorted.last(where: { $0.startTime <= threshold }) {
            seekAndPlay(to: prev.startTime)
        } else {
            seekAndPlay(to: 0)
        }
    }

    func stop() {
        pause()

        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }

        player = nil
        currentTime = 0
        duration = 0
        source = nil
        loadedURL = nil
        cancellables.removeAll()
        track = NowPlayingTrack()

        nowPlaying.clear()
    }

    deinit {
        if let observer = timeObserver, let player = player {
            player.removeTimeObserver(observer)
        }
    }
}
