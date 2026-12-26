//
//  DocumentState.swift
//  ChapterPod
//
//  Created by Matt Birchler on 3/29/26.
//

import SwiftUI
import Combine
import AVFoundation

/// Sync's view of episode-level mutations; CloudSyncService conforms.
protocol EpisodeSyncNotifying: AnyObject {
    /// - Parameter keys: exactly the Episode record fields this change touched
    ///   (`SyncSchema.EpisodeKey`), or nil for "re-upload the whole record".
    ///   Precision matters: an upload sets every key it is given, so a full
    ///   save from a device with no transcript would write `subtitles = nil`
    ///   over a transcript another device had just generated. Reserve nil for
    ///   saves where the whole record is genuinely this device's to declare (a
    ///   fresh import, a first-sync or full-library push).
    func episodeChanged(_ id: UUID, keys: Set<String>?)
    func chapterChanged(_ id: UUID)
    func chapterDeleted(_ id: UUID)
    func playbackPositionChanged(episodeID: UUID, force: Bool)
    /// The episode's current.mp3 was replaced (enhance or revert). The
    /// implementation clears write-once audio bookkeeping and re-uploads.
    func episodeAudioReplaced(_ id: UUID)
}

extension Notification.Name {
    /// Posted (object: the document's UUID) just before current.mp3 is
    /// replaced, so any player holding the file can stop first.
    static let audioFileWillBeReplaced = Notification.Name("audioFileWillBeReplaced")
    /// Posted (object: the document's UUID) right after current.mp3 has been
    /// replaced (local swap or remote replacement), so a view showing this
    /// document can reload the player. Never implies autoplay.
    static let audioFileWasReplaced = Notification.Name("audioFileWasReplaced")
}

/// Per-document state for a single episode. This will eventually replace
/// the per-episode properties currently held in AppState.
@MainActor
class DocumentState: ObservableObject, Identifiable {

    // MARK: - Identity

    let id: UUID

    // MARK: - Published Properties

    @Published var episode: Episode? {
        didSet {
            // Data == fast-paths identical backing storage, so ordinary chapter
            // and title edits skip the image work entirely.
            if oldValue?.artwork != episode?.artwork {
                scheduleArtworkTintRefresh()
            }
        }
    }

    /// Artwork-derived accent for this document; nil without artwork. Derived,
    /// never persisted: session restore reassigns `episode` and recomputes it.
    @Published private(set) var artworkTint: DocumentTint?

    /// Increments on every artwork change so a stale off-main tint computation
    /// can never overwrite a newer one.
    private var tintGeneration = 0

    private func scheduleArtworkTintRefresh() {
        tintGeneration += 1
        let generation = tintGeneration
        guard let data = episode?.artwork else {
            artworkTint = nil
            return
        }
        Task {
            let tint = await Self.computeTint(data)
            guard generation == self.tintGeneration else { return }
            self.artworkTint = tint
        }
    }

    @concurrent
    private nonisolated static func computeTint(_ data: Data) async -> DocumentTint? {
        ArtworkColorExtractor.uiTint(for: data)
    }
    @Published var originalFileName: String?
    /// The Show this document was associated with on import, if any.
    @Published var showID: UUID?
    /// The Birchcast draft this episode was sent to. Set through
    /// `setBirchcastEpisode`, which also saves and syncs it.
    @Published private(set) var birchcastEpisode: BirchcastEpisodeLink?
    @Published var hasUnsavedChanges: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?

    // Audio conversion
    @Published var isConverting: Bool = false
    @Published var conversionProgress: Double = 0

    // Export
    @Published var isExporting: Bool = false

    // Video export

    // Clip export
    @Published var clipExportState: ClipExportState = .idle
    @Published var clipExportProgress: Double = 0

    // Transcription
    @Published var transcriptionState: TranscriptionState = .idle
    @Published var transcriptionProgress: Double = 0
    @Published private(set) var generatedSubtitles: [Subtitle] = []

    // Magic chapters
    @Published var magicChaptersState: MagicChaptersState = .idle
    /// 0...1, advanced once per transcript chunk the model has answered.
    @Published var magicChaptersProgress: Double = 0

    // Playback
    /// Written every few seconds during playback. Not published: nothing
    /// shows it live, and publishing it rebuilt every observer that often.
    private(set) var savedPlaybackPosition: TimeInterval = 0

    // Pending chapter from player
    @Published var pendingChapterTime: TimeInterval?

    /// Downsampled waveform bars for the Now Playing scrubber; nil while
    /// unavailable (not yet computed, or file still converting)
    @Published var waveformLevels: [Float]?

    // MARK: - Private Task Handles

    private var clipExportTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var magicChaptersTask: Task<Void, Never>?
    private var conversionTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?

    /// Whether the in-flight load should auto-transcribe once audio is ready.
    /// Set at the start of `loadAudioFile`; read at each "audio ready" point.
    private var autoTranscribeOnLoad = true

    // MARK: - Services

    private let id3Service = ID3Service()


    // MARK: - Sync

    /// Set by AppState so local edits reach CloudKit. Remote-apply methods
    /// deliberately never touch it: applying a fetched change must not bounce
    /// straight back as an upload.
    weak var syncNotifier: EpisodeSyncNotifying?

    /// True when this document arrived from iCloud but its audio asset has
    /// not landed yet. Gates playback, transcription, and export like
    /// `isConverting` does.
    @Published var isAwaitingRemoteAudio = false {
        didSet {
            guard isAwaitingRemoteAudio != oldValue else { return }
            awaitingRemoteAudioSince = isAwaitingRemoteAudio ? Date() : nil
        }
    }

    /// When this document started waiting on its audio, so the row can say how
    /// long a download has been outstanding. CloudKit reports no transfer
    /// progress, so elapsed time and the expected size are the only honest
    /// things there are to show.
    @Published private(set) var awaitingRemoteAudioSince: Date?

    /// Size of the episode's MP3 in bytes. Read off the local file once there
    /// is one, and carried on the Episode record so a device still waiting for
    /// the asset knows how large the incoming download is.
    @Published var audioByteCount: Int64 = 0

    // MARK: - Audio Enhancement

    /// True while the leveling/denoise pipeline is rewriting current.mp3.
    @Published var isEnhancing = false
    @Published var enhancementStepLabel = ""
    @Published var enhancementProgress: Double = 0

    /// Monotonic counter identifying the audio content of current.mp3.
    /// Bumped by enhance/revert, compared against the EpisodeAudio record's
    /// audioRevision when a fetch arrives, persisted in session.json.
    var audioRevision = 0

    private var enhancementTask: Task<Void, Never>?

    // MARK: - Re-encoding

    /// True while an episode that already has its MP3 is being encoded again
    /// (Convert Audio, or the convert-on-import setting). `isConverting` is
    /// true as well, which is what gates export, playback and the progress UI;
    /// this flag is what tells them the job can be cancelled, because the
    /// audio it started with is still there.
    @Published private(set) var isReencoding = false

    /// Set while a just-imported MP3 is being converted before its first
    /// upload. `syncSnapshot` reports no audio meanwhile, so the sync sweep
    /// does not send the original only to send the smaller file right after.
    private var holdsUploadForImportConversion = false

    /// The quality an imported MP3 is converted to, or nil to leave imported
    /// MP3s alone. Reads the two settings; a property so tests can decide
    /// without writing to the real app's defaults (tests run in the app host).
    var importConversionQuality: () -> MP3Quality? = {
        ReencodePolicy.convertsOnImport ? MP3Quality.current : nil
    }

    /// Tells the conversion task that a cancel came from the user (keep the
    /// audio, carry on) and not from the document being torn down.
    private var conversionCancelledByUser = false

    var preEnhanceBackupURL: URL {
        workingDirectory.appendingPathComponent("pre-enhance.mp3")
    }

    /// Where `AppState+Sync` records the revision of audio it staged for an
    /// episode that had no open `DocumentState` yet. There is nowhere else to
    /// hold that number until a document exists to own `audioRevision`.
    private static func stagedAudioRevisionURL(in directory: URL) -> URL {
        directory.appendingPathComponent("staged-audio-revision.json")
    }

    /// Called by `AppState+Sync` after it stages (or replaces) audio on disk
    /// for an episode whose `DocumentState` does not exist yet.
    static func stageAudioRevision(_ revision: Int, in directory: URL) {
        guard let data = try? JSONEncoder().encode(revision) else { return }
        try? data.write(to: stagedAudioRevisionURL(in: directory), options: .atomic)
    }

    /// Folds in a revision staged by `AppState+Sync` before this document
    /// existed (or before it had adopted the audio waiting on disk), then
    /// removes the sidecar so it is only ever consumed once. Without this,
    /// audio that arrives ahead of its Episode record leaves `audioRevision`
    /// stuck at 0, and a later legitimate replacement could be silently
    /// dropped by the `revision > audioRevision` guard in
    /// `applyRemoteAudio(fileURL:revision:)`.
    @discardableResult
    func consumeStagedAudioRevision() -> Bool {
        let url = Self.stagedAudioRevisionURL(in: workingDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
              let staged = try? JSONDecoder().decode(Int.self, from: data) else { return false }
        audioRevision = max(audioRevision, staged)
        return true
    }

    var canRevertEnhancement: Bool {
        FileManager.default.fileExists(atPath: preEnhanceBackupURL.path)
    }

    /// When the playback position last genuinely changed, synced as
    /// `positionModifiedAt` and used to decide which device's position wins.
    /// Restored from position.json so relaunching does not make this device
    /// look newer than it is.
    private(set) var positionModifiedAt = Date.distantPast

    /// Stamped at import so devices agree on episode ordering later if needed.
    var createdAt = Date()

    // MARK: - Working Directory

    let workingDirectory: URL

    var workingMP3URL: URL {
        workingDirectory.appendingPathComponent("current.mp3")
    }

    private var subtitlesURL: URL {
        workingDirectory.appendingPathComponent("subtitles.json")
    }

    private var waveformURL: URL {
        workingDirectory.appendingPathComponent("waveform.json")
    }

    private var sessionStore: DocumentSessionStore {
        DocumentSessionStore(directory: workingDirectory)
    }

    // MARK: - Computed Properties

    var hasEpisode: Bool {
        episode != nil
    }

    var displayName: String {
        originalFileName ?? "Untitled"
    }

    var srtFilename: String {
        guard let episode = episode else { return "subtitles.srt" }
        return "\(episode.title).srt"
    }

    // MARK: - Initialization

    init(id: UUID = UUID()) {
        self.id = id

        let workingDir = AppState.workingCopyRoot.appendingPathComponent(id.uuidString)
        self.workingDirectory = workingDir
        try? FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
    }

    /// Job progress arrives once per sample buffer or recognised segment.
    /// Publishing each one rebuilt every observer hundreds of times a
    /// minute; whole-percent steps look the same on screen.
    private func setProgress(_ keyPath: ReferenceWritableKeyPath<DocumentState, Double>, _ value: Double) {
        let current = self[keyPath: keyPath]
        let clamped = min(max(value, 0), 1)
        guard abs(clamped - current) >= 0.01 || (clamped >= 1 && current < 1) || clamped < current else { return }
        self[keyPath: keyPath] = clamped
    }

    // MARK: - Chapter Operations

    func addChapter(startTime: TimeInterval, title: String) {
        guard var ep = episode else { return }

        let chapter = Chapter(startTime: startTime, title: title)
        ep.chapters.append(chapter)
        ep.chapters.sortByStartTime()
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.chapterChanged(chapter.id)
    }

    func updateChapter(_ chapter: Chapter) {
        guard var ep = episode,
              let index = ep.chapters.firstIndex(where: { $0.id == chapter.id })
        else { return }

        ep.chapters[index] = chapter
        ep.chapters.sortByStartTime()
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.chapterChanged(chapter.id)
    }

    /// Edits one stored chapter in place. Prefer this over `updateChapter(_:)`
    /// from any view that holds a copy of the chapter: a copy taken at render
    /// time and handed back whole overwrites every field, so an image dropped
    /// (or a sync update applied) after that render was silently erased by
    /// the next title, time or link commit. Editing by id touches only what
    /// the caller changes.
    func updateChapter(id: UUID, _ edit: (inout Chapter) -> Void) {
        guard var ep = episode,
              let index = ep.chapters.firstIndex(where: { $0.id == id })
        else { return }

        var chapter = ep.chapters[index]
        edit(&chapter)
        guard chapter != ep.chapters[index] else { return }
        ep.chapters[index] = chapter
        ep.chapters.sortByStartTime()
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.chapterChanged(id)
    }

    func deleteChapter(_ chapter: Chapter) {
        guard var ep = episode else { return }

        ep.chapters.removeAll { $0.id == chapter.id }
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.chapterDeleted(chapter.id)
    }

    func deleteChapters(at offsets: IndexSet) {
        guard var ep = episode else { return }

        // Capture the IDs while the chapters still exist; after the removal
        // there is nothing left to tell the cloud to delete.
        let removedIDs = offsets.compactMap { index -> UUID? in
            ep.chapters.indices.contains(index) ? ep.chapters[index].id : nil
        }
        ep.chapters.remove(atOffsets: offsets)
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        for id in removedIDs { syncNotifier?.chapterDeleted(id) }
    }

    func setChapterImage(_ chapter: Chapter, imageData: Data?) {
        guard var ep = episode,
              let index = ep.chapters.firstIndex(where: { $0.id == chapter.id })
        else { return }

        ep.chapters[index].imageData = imageData
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.chapterChanged(chapter.id)
    }

    // MARK: - Episode Metadata

    func updateEpisodeTitle(_ newTitle: String) {
        guard var ep = episode else { return }
        ep.title = newTitle
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.title])
    }

    func updateShowName(_ newShowName: String?) {
        guard var ep = episode else { return }
        ep.showName = newShowName
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.showName])
    }

    func setEpisodeArtwork(_ imageData: Data?) {
        guard var ep = episode else { return }
        ep.artwork = imageData
        episode = ep
        hasUnsavedChanges = true
        saveSession()
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.artwork])
    }

    // MARK: - Session Persistence

    func saveSession(originalFileName: String? = nil) {
        guard let ep = episode else { return }
        let snapshot = DocumentSessionSnapshot(
            originalFileName: originalFileName ?? self.originalFileName ?? ep.title,
            episodeTitle: ep.title,
            showName: ep.showName,
            showID: showID,
            hasUnsavedChanges: hasUnsavedChanges,
            chapters: ep.chapters,
            artwork: ep.artwork,
            awaitingRemoteAudio: isAwaitingRemoteAudio,
            audioRevision: audioRevision,
            audioByteCount: audioByteCount,
            birchcastEpisode: birchcastEpisode
        )
        sessionStore.save(snapshot)
    }

    /// Records which Birchcast draft this episode went to, on disk and over
    /// iCloud (that one field only), so the next send finds the same draft.
    func setBirchcastEpisode(_ link: BirchcastEpisodeLink?) {
        guard link != birchcastEpisode else { return }
        birchcastEpisode = link
        saveSession()
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.birchcastEpisode])
    }

    func savePlaybackPosition(_ position: TimeInterval) {
        savedPlaybackPosition = position
        let now = Date()
        positionModifiedAt = now
        sessionStore.savePlaybackPosition(position, modifiedAt: now)
        guard episode != nil else { return }
        syncNotifier?.playbackPositionChanged(episodeID: id, force: false)
    }

    /// Push the position immediately (pause, app background), bypassing the
    /// 30 second throttle the periodic saves live under.
    func pushPlaybackPositionNow() {
        guard episode != nil else { return }
        syncNotifier?.playbackPositionChanged(episodeID: id, force: true)
    }

    /// Shown once (as `errorMessage`) when a launch had to rebuild this
    /// document around its audio because the saved chapter metadata could not
    /// be read.
    static let recoveredSessionMessage =
        "Chapterize could not read the saved chapters for this episode, so it rebuilt them from the audio file's own tags. The audio itself was not affected. The unreadable files were kept in a Recovery folder inside the episode's working copy."

    func restoreSession() {
        guard sessionStore.sessionFileExists() else { return }
        let fm = FileManager.default
        // A conversion or import that was interrupted mid-write leaves its
        // partial output under a staging name, never as current.mp3.
        try? fm.removeItem(at: stagingAudioURL)
        let hasAudio = fm.fileExists(atPath: workingMP3URL.path)

        guard let session = sessionStore.load() else {
            // session.json exists but cannot be decoded (a crash mid-write, or
            // corruption). This used to delete the whole working directory,
            // MP3 included, to "self-heal": a metadata hiccup became permanent
            // loss of the audio. Now the unreadable files are set aside and
            // the document is rebuilt around whatever is intact.
            print("⚠️ Failed to restore session: session.json is corrupt or undecodable; recovering")
            let recoveryDir = sessionStore.quarantineCorruptSession()
            guard hasAudio else { return }
            recoverFromAudio(recoveryDir: recoveryDir)
            return
        }

        guard hasAudio else {
            // An episode that arrived from iCloud ahead of its audio asset.
            // session.json is the only record of it on this device, and the
            // cloud will not redeliver an unchanged record, so restoring the
            // placeholder is what keeps the episode from disappearing.
            guard session.awaitingRemoteAudio else { return }
            restorePlaceholder(from: session)
            return
        }

        let base: Episode
        do {
            base = try id3Service.readEpisode(from: workingMP3URL)
        } catch {
            // The file's tag could not be read. The session is still complete
            // on its own, so use it, keep the file, and say so; deleting the
            // directory here used to throw away the user's audio over a tag.
            print("⚠️ Could not read the ID3 tag of current.mp3 while restoring: \(error)")
            var fallback = Episode(title: session.episodeTitle, sourceURL: workingMP3URL)
            fallback.duration = Self.audioDuration(of: workingMP3URL)
            adopt(session, onto: fallback)
            return
        }
        adopt(session, onto: base)
        print("📝 Restored session: '\(session.episodeTitle)' with \(session.chapters.count) chapters")
    }

    /// Applies a saved session on top of an episode read from the audio file
    /// (or a stand-in when the tag could not be read) and restores the
    /// sidecars that live next to it.
    private func adopt(_ session: DocumentSessionSnapshot, onto base: Episode) {
        var ep = base
        ep.title = session.episodeTitle
        ep.chapters = session.chapters
        ep.showName = session.showName
        if let artwork = session.artwork {
            ep.artwork = artwork
        }

        episode = ep
        originalFileName = session.originalFileName
        hasUnsavedChanges = session.hasUnsavedChanges
        let storedPosition = sessionStore.loadPlaybackPosition()
        savedPlaybackPosition = storedPosition?.position ?? 0
        positionModifiedAt = storedPosition?.modifiedAt ?? .distantPast
        showID = session.showID
        birchcastEpisode = session.birchcastEpisode
        audioRevision = session.audioRevision
        audioByteCount = SyncRecordMapper.byteCount(of: workingMP3URL)

        restoreSubtitles()
        prepareWaveform()
    }

    /// Rebuilds the document from current.mp3 alone after session.json proved
    /// unreadable: title, artwork and chapters come from the file's own tag,
    /// artwork.img (unambiguous, so still usable) overrides the tag's art, and
    /// the transcript and playback position sidecars are restored as usual.
    /// The rebuilt session is written straight away so the next launch is
    /// ordinary, and the user is told what happened.
    private func recoverFromAudio(recoveryDir: URL?) {
        var ep = (try? id3Service.readEpisode(from: workingMP3URL))
            ?? Episode(title: "", sourceURL: workingMP3URL)
        if ep.title.isEmpty || ep.title == "current" {
            ep.title = "Recovered Episode"
        }
        if ep.duration <= 0 {
            ep.duration = Self.audioDuration(of: workingMP3URL)
        }
        if let artwork = try? Data(contentsOf: workingDirectory.appendingPathComponent("artwork.img")) {
            ep.artwork = artwork
        }

        episode = ep
        originalFileName = ep.title
        hasUnsavedChanges = true
        let storedPosition = sessionStore.loadPlaybackPosition()
        savedPlaybackPosition = storedPosition?.position ?? 0
        positionModifiedAt = storedPosition?.modifiedAt ?? .distantPast
        audioByteCount = SyncRecordMapper.byteCount(of: workingMP3URL)
        restoreSubtitles()
        prepareWaveform()
        saveSession()
        errorMessage = Self.recoveredSessionMessage
        print("📝 Recovered '\(ep.title)' from its audio file with \(ep.chapters.count) chapters from the tag; unreadable files kept at \(recoveryDir?.path ?? "-")")
    }

    /// Best-effort duration for a file whose tag could not be read.
    private static func audioDuration(of url: URL) -> TimeInterval {
        let seconds = AVURLAsset(url: url).duration.seconds
        return seconds.isFinite ? seconds : 0
    }

    // MARK: - Audio installation

    /// Where a conversion or import writes before the result becomes
    /// current.mp3. Kept separate so an interruption never leaves a partial
    /// file at the path the app reads on the next launch.
    var stagingAudioURL: URL {
        workingDirectory.appendingPathComponent("incoming.mp3")
    }

    /// Moves a finished audio file into place as current.mp3. A rename is
    /// atomic on the same volume, so current.mp3 is always either the old
    /// file or the complete new one, never a partial write.
    func installAudio(from source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: workingMP3URL.path) {
            _ = try fm.replaceItemAt(workingMP3URL, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: workingMP3URL)
        }
    }

    /// Rebuilds an audio-less episode from its session alone. No ID3 read and
    /// no waveform: there is no file to read yet.
    private func restorePlaceholder(from session: DocumentSessionSnapshot) {
        var ep = Episode(title: session.episodeTitle)
        ep.showName = session.showName
        ep.artwork = session.artwork
        ep.chapters = session.chapters
        episode = ep
        originalFileName = session.originalFileName
        hasUnsavedChanges = session.hasUnsavedChanges
        showID = session.showID
        birchcastEpisode = session.birchcastEpisode
        audioRevision = session.audioRevision
        audioByteCount = session.audioByteCount
        isAwaitingRemoteAudio = true
        let storedPosition = sessionStore.loadPlaybackPosition()
        savedPlaybackPosition = storedPosition?.position ?? 0
        positionModifiedAt = storedPosition?.modifiedAt ?? .distantPast
        restoreSubtitles()
        print("📝 Restored placeholder session: '\(ep.title)' awaiting audio from iCloud")
    }

    // MARK: - Sync

    /// Everything the uploader needs to build this document's Episode record.
    /// nil while the document is an empty tab: there is nothing to sync yet.
    func syncSnapshot() -> EpisodeSyncSnapshot? {
        guard let ep = episode else { return nil }
        let fm = FileManager.default
        let hasAudio = fm.fileExists(atPath: workingMP3URL.path)
        // Re-read rather than trusting the cached value: an enhancement or a
        // remote replacement changes the file size, and this snapshot is what
        // tells every other device how big the download will be.
        if hasAudio {
            audioByteCount = SyncRecordMapper.byteCount(of: workingMP3URL)
        }
        return EpisodeSyncSnapshot(
            episodeID: id,
            episodeTitle: ep.title,
            showName: ep.showName,
            showID: showID,
            originalFileName: originalFileName ?? ep.title,
            createdAt: createdAt,
            playbackPosition: savedPlaybackPosition,
            positionModifiedAt: positionModifiedAt,
            artwork: ep.artwork,
            audioFileURL: hasAudio && !holdsUploadForImportConversion ? workingMP3URL : nil,
            audioByteCount: audioByteCount,
            audioRevision: audioRevision,
            subtitlesFileURL: fm.fileExists(atPath: subtitlesURL.path) ? subtitlesURL : nil,
            birchcastEpisode: birchcastEpisode
        )
    }

    /// A remote Episode record landed. Copies its assets into the working
    /// directory and rebuilds local state. Never notifies `syncNotifier`:
    /// applying a fetched change must not echo back as an upload.
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) {
        let fm = FileManager.default
        try? fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

        // The MP3 arrives on its own EpisodeAudio record (see applyRemoteAudio),
        // but it may already be waiting on disk: audio that landed before this
        // record is staged straight into the working directory.
        if let remoteSubtitlesURL = snapshot.subtitlesFileURL {
            try? fm.removeItem(at: subtitlesURL)
            try? fm.copyItem(at: remoteSubtitlesURL, to: subtitlesURL)
        } else if transcriptionState != .transcribing {
            // The transcript was removed on another device. Mirror the removal,
            // otherwise this device keeps it and re-uploads it forever. A run
            // in progress here is left alone: it is newer than the fetch.
            try? fm.removeItem(at: subtitlesURL)
            generatedSubtitles = []
            transcriptionState = .idle
            transcriptionProgress = 0
        }

        let hasAudio = fm.fileExists(atPath: workingMP3URL.path)
        let audioJustArrived = isAwaitingRemoteAudio && hasAudio
        // The remote size is what a placeholder shows while it waits; once the
        // file is actually here, the file itself is the better answer.
        audioByteCount = hasAudio
            ? SyncRecordMapper.byteCount(of: workingMP3URL)
            : snapshot.audioByteCount
        isAwaitingRemoteAudio = !hasAudio

        if var ep = episode {
            // Update fields on an already-open document.
            ep.title = snapshot.episodeTitle
            ep.showName = snapshot.showName
            if let artwork = snapshot.artwork { ep.artwork = artwork }
            if audioJustArrived {
                // The placeholder had no source and duration 0; the real file
                // knows better.
                if let read = try? id3Service.readEpisode(from: workingMP3URL) {
                    ep.duration = read.duration
                }
                ep.sourceURL = workingMP3URL
                // The audio may have been staged (possibly more than once,
                // i.e. replaced) before this document ever saw it arrive.
                consumeStagedAudioRevision()
            }
            episode = ep
            if audioJustArrived { prepareWaveform() }
        } else if hasAudio {
            var ep = (try? id3Service.readEpisode(from: workingMP3URL))
                ?? Episode(title: snapshot.episodeTitle, sourceURL: workingMP3URL)
            ep.title = snapshot.episodeTitle
            ep.showName = snapshot.showName
            ep.artwork = snapshot.artwork
            ep.chapters = []   // chapters arrive as their own records
            episode = ep
            // This document did not exist when the audio was staged, so any
            // revision AppState+Sync recorded alongside it lives only in the
            // sidecar; fold it in now or a later replacement could be
            // silently dropped by the revision > audioRevision guard.
            consumeStagedAudioRevision()
            prepareWaveform()
        } else {
            // Metadata-only placeholder until the audio asset arrives.
            var ep = Episode(title: snapshot.episodeTitle)
            ep.showName = snapshot.showName
            ep.artwork = snapshot.artwork
            episode = ep
        }

        originalFileName = snapshot.originalFileName
        showID = snapshot.showID
        // Only ever set, never cleared, by a fetch: a record written before
        // this field existed reads back as nil, and that must not make this
        // device forget a draft it already created.
        if let link = snapshot.birchcastEpisode { birchcastEpisode = link }
        createdAt = snapshot.createdAt
        // Last writer wins on position, and only a strictly newer remote stamp
        // may displace what this device already knows.
        if snapshot.positionModifiedAt > positionModifiedAt {
            savedPlaybackPosition = snapshot.playbackPosition
            positionModifiedAt = snapshot.positionModifiedAt
            sessionStore.savePlaybackPosition(snapshot.playbackPosition,
                                              modifiedAt: snapshot.positionModifiedAt)
        }
        restoreSubtitles()
        saveSession()
    }

    /// The episode's MP3 landed (or was replaced) as its own EpisodeAudio
    /// record. First arrival adopts it; a record with a newer audioRevision
    /// replaces the local file (enhancement done on another device). Silent
    /// towards `syncNotifier` like every other remote-apply method.
    ///
    /// - Returns: whether this device now holds the audio. The caller marks
    ///   the asset as delivered only on true: the engine's change token
    ///   advances regardless of what happens here, so a failed copy that was
    ///   marked anyway used to become a placeholder stuck downloading forever.
    @discardableResult
    func applyRemoteAudio(fileURL: URL, revision: Int) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        // Belt-and-suspenders: a revision staged here by AppState+Sync before
        // this call (e.g. this same file, staged while no document existed)
        // should not be lost even though this method already receives its
        // own revision explicitly.
        consumeStagedAudioRevision()

        if fm.fileExists(atPath: workingMP3URL.path) {
            // Same or older content than what we already have: nothing to do,
            // and "we hold this audio" is true.
            guard revision > audioRevision else { return true }
            NotificationCenter.default.post(name: .audioFileWillBeReplaced, object: id)
            do {
                let staged = workingDirectory.appendingPathComponent("remote-replacement.mp3")
                try? fm.removeItem(at: staged)
                try fm.copyItem(at: fileURL, to: staged)
                _ = try fm.replaceItemAt(workingMP3URL, withItemAt: staged)
            } catch {
                print("⚠️ [Sync] Failed to adopt replacement audio from iCloud: \(error)")
                return false
            }
            // The pre-enhancement backup no longer matches this audio lineage.
            try? fm.removeItem(at: preEnhanceBackupURL)
        } else {
            do {
                try fm.copyItem(at: fileURL, to: workingMP3URL)
            } catch {
                print("⚠️ [Sync] Failed to store audio from iCloud: \(error)")
                return false
            }
        }

        isAwaitingRemoteAudio = false
        audioRevision = revision
        audioByteCount = SyncRecordMapper.byteCount(of: workingMP3URL)
        applyLocalAudioSwap()
        saveSession()
        return true
    }

    // MARK: - Audio Enhancement (swap machinery)

    /// Swaps `newAudio` in as current.mp3: stops any player holding the old
    /// file, optionally backs the old file up for revert, invalidates the
    /// waveform cache, re-reads duration, bumps the audio revision, and
    /// notifies sync. Throws without touching current.mp3 on failure.
    ///
    /// `keepingExistingBackup` leaves a backup that is already there alone
    /// instead of replacing it with the file being swapped out. Conversions
    /// use it: after converting twice, or enhancing and then converting,
    /// "Revert to Original Audio" still means the audio that was imported.
    private func adoptReplacementAudio(from newAudio: URL, keepingBackup: Bool,
                                       keepingExistingBackup: Bool = false) throws {
        NotificationCenter.default.post(name: .audioFileWillBeReplaced, object: id)
        let fm = FileManager.default
        var madeBackup = false
        if keepingBackup, !(keepingExistingBackup && fm.fileExists(atPath: preEnhanceBackupURL.path)) {
            try? fm.removeItem(at: preEnhanceBackupURL)
            try fm.copyItem(at: workingMP3URL, to: preEnhanceBackupURL)
            madeBackup = true
        }
        do {
            _ = try fm.replaceItemAt(workingMP3URL, withItemAt: newAudio)
        } catch {
            // The swap itself never completed. If this call just created the
            // backup above, it is not a real "you can revert now" backup, so
            // leaving it on disk would make canRevertEnhancement lie. A
            // backup this call did not make (kept on purpose, above) stays.
            if madeBackup {
                try? fm.removeItem(at: preEnhanceBackupURL)
            }
            throw error
        }
        if !keepingBackup {
            try? fm.removeItem(at: preEnhanceBackupURL)
        }
        applyLocalAudioSwap()
        audioRevision += 1
        saveSession()
        syncNotifier?.episodeAudioReplaced(id)
        // The new file is a different size, and that number lives on the
        // Episode record so waiting devices can describe the download.
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.audioByteCount])
    }

    /// Post-swap bookkeeping shared by local swaps and remote replacements:
    /// waveform cache invalidation, duration re-read, waveform rebuild.
    func applyLocalAudioSwap() {
        try? FileManager.default.removeItem(at: waveformURL)
        waveformLevels = nil
        // Enhancement and revert both change the file size, and that number
        // rides on the Episode record for other devices to read.
        audioByteCount = SyncRecordMapper.byteCount(of: workingMP3URL)
        if var ep = episode {
            if let read = try? id3Service.readEpisode(from: workingMP3URL) {
                ep.duration = read.duration
            }
            ep.sourceURL = workingMP3URL
            episode = ep
        }
        prepareWaveform()
        NotificationCenter.default.post(name: .audioFileWasReplaced, object: id)
    }

    /// Cancels a running enhancement, if any, and resets enhancement state.
    /// Cross-platform (not `#if os(macOS)`) so teardown call sites on every
    /// platform can call it unconditionally; a no-op when nothing is running.
    /// Callers that are about to tear down `workingDirectory` out from under a
    /// live document (close, remote deletion) must call this first: ffmpeg
    /// keeps running against a deleted directory otherwise. `CommandRunner`
    /// SIGTERMs the ffmpeg subprocess on Task cancellation, so this is cheap.
    func cancelEnhancement() {
        enhancementTask?.cancel()
        enhancementTask = nil
        isEnhancing = false
    }

    /// Stops every job this document is running. Called when the document
    /// is removed: its working folder is about to go, and a transcript or
    /// conversion that kept running would burn minutes of CPU writing into
    /// a folder that no longer exists.
    func cancelAllJobs() {
        cancelEnhancement()
        conversionCancelledByUser = false
        conversionTask?.cancel()
        conversionTask = nil
        isReencoding = false
        holdsUploadForImportConversion = false
        waveformTask?.cancel()
        waveformTask = nil
        transcriptionTask?.cancel()
        transcriptionTask = nil
        magicChaptersTask?.cancel()
        magicChaptersTask = nil
        clipExportTask?.cancel()
        clipExportTask = nil
    }

#if os(macOS)
    func enhanceAudio() {
        guard episode != nil, !isEnhancing, !isConverting, !isAwaitingRemoteAudio,
              FileManager.default.fileExists(atPath: workingMP3URL.path) else { return }
        isEnhancing = true
        enhancementProgress = 0
        enhancementStepLabel = AudioEnhancementStep.measuring.label
        errorMessage = nil
        let quality = MP3Quality.current
        // Captured before the pipeline starts: if a newer revision lands
        // (remote replacement) while measuring/leveling/encoding are in
        // flight, current.mp3 by the time we're done is no longer the file
        // the measurements were taken from, and adopting the result would
        // mis-normalize the new audio and stomp the legitimate remote swap.
        let startRevision = audioRevision
        // A private snapshot of current.mp3 taken up front, so the pipeline
        // never re-opens current.mp3 by path mid-run: a remote replacement
        // landing between passes cannot poison this run's measurements.
        let snapshotURL = workingDirectory.appendingPathComponent("enhance-input.mp3")
        enhancementTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isEnhancing = false }
            do {
                let fm = FileManager.default
                try? fm.removeItem(at: snapshotURL)
                try fm.copyItem(at: self.workingMP3URL, to: snapshotURL)
                defer { try? fm.removeItem(at: snapshotURL) }

                let enhanced = try await AudioEnhancementService.enhance(
                    mp3: snapshotURL,
                    workingDirectory: self.workingDirectory,
                    quality: quality
                ) { step, fraction in
                    Task { @MainActor [weak self] in
                        self?.enhancementStepLabel = step.label
                        self?.setProgress(\.enhancementProgress, fraction)
                    }
                }
                // Cancelled after the pipeline finished but before the swap:
                // the user asked to keep the original, so do.
                guard !Task.isCancelled else {
                    try? fm.removeItem(at: enhanced)
                    return
                }
                guard self.audioRevision == startRevision else {
                    // The audio changed lineage under us. The backup that
                    // adoptReplacementAudio would make is only correct when
                    // current.mp3 is still the file the snapshot came from,
                    // so discard the result instead of adopting it.
                    try? fm.removeItem(at: enhanced)
                    self.errorMessage = "The audio changed while enhancing. Please try again."
                    return
                }
                try self.adoptReplacementAudio(from: enhanced, keepingBackup: true)
            } catch {
                // Cancellation (teardown tore down the working directory out
                // from under this run) is expected housekeeping, not a user-
                // facing failure.
                // ffmpeg killed by the cancel surfaces as a failed command,
                // not a CancellationError, so check the task too.
                if !(error is CancellationError) && !Task.isCancelled {
                    self.errorMessage = "Audio enhancement failed: \(error.localizedDescription)"
                }
            }
        }
    }

#endif

    /// Puts back the audio from before the first enhancement or conversion.
    /// On every platform: iOS has no Enhance Audio, but it can convert.
    func revertEnhancement() {
        guard canRevertEnhancement, !isEnhancing, !isConverting else { return }
        do {
            try adoptReplacementAudio(from: preEnhanceBackupURL, keepingBackup: false)
        } catch {
            errorMessage = "Could not restore the original audio: \(error.localizedDescription)"
        }
    }

    // MARK: - Re-encoding

    /// Encodes this episode's audio again at `quality` and swaps the result
    /// in, keeping the audio it replaces so "Revert to Original Audio" can
    /// undo it. Works on whatever the episode holds, an imported MP3 included.
    func convertAudio(to quality: MP3Quality) {
        startReencode(quality: quality, finishingImport: false)
    }

    /// Stops a running re-encode and keeps the audio as it was. Does nothing
    /// for a first conversion from another format: there is no audio to keep.
    func cancelConversion() {
        guard isReencoding else { return }
        conversionCancelledByUser = true
        conversionTask?.cancel()
    }

    /// The tail of an import that waited for its conversion: announce the
    /// episode to sync and start the jobs an import normally starts.
    private func finishImportAfterConversion() {
        notifyEpisodeAndChaptersChanged()
        if waveformLevels == nil { prepareWaveform() }
        maybeStartAutoTranscription()
    }

    /// `finishingImport` is the convert-on-import path: no backup is kept
    /// (the same as importing any other format, where only the MP3 is
    /// stored), and the import's sync announcement and auto-transcription
    /// run once this ends, whether it converted, failed or was cancelled.
    private func startReencode(quality: MP3Quality, finishingImport: Bool) {
        guard episode != nil, !isEnhancing, !isConverting, !isAwaitingRemoteAudio,
              FileManager.default.fileExists(atPath: workingMP3URL.path) else {
            if finishingImport { finishImportAfterConversion() }
            return
        }
        isConverting = true
        isReencoding = true
        conversionProgress = 0
        errorMessage = nil
        conversionCancelledByUser = false
        holdsUploadForImportConversion = finishingImport
        // Same reasoning as enhanceAudio: work from a private snapshot, and
        // only adopt the result if current.mp3 is still the file it came from.
        let startRevision = audioRevision
        let snapshotURL = workingDirectory.appendingPathComponent("reencode-input.mp3")
        let encodedURL = workingDirectory.appendingPathComponent("reencode-output.mp3")
        let taggedURL = workingDirectory.appendingPathComponent("reencode-tagged.mp3")

        conversionTask = Task { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            var tornDown = false
            defer {
                for url in [snapshotURL, encodedURL, taggedURL] { try? fm.removeItem(at: url) }
                if !tornDown {
                    self.isConverting = false
                    self.isReencoding = false
                    self.holdsUploadForImportConversion = false
                    self.conversionTask = nil
                    if finishingImport { self.finishImportAfterConversion() }
                }
            }
            do {
                for url in [snapshotURL, encodedURL, taggedURL] { try? fm.removeItem(at: url) }
                try fm.copyItem(at: self.workingMP3URL, to: snapshotURL)

                try await AudioConversionService.convertToMP3(
                    from: snapshotURL, to: encodedURL, quality: quality
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.setProgress(\.conversionProgress, progress)
                    }
                }
                try Task.checkCancellation()
                guard self.audioRevision == startRevision else {
                    self.errorMessage = "The audio changed while converting. Please try again."
                    return
                }
                let finished = try await ID3Service.carryTag(
                    from: snapshotURL, ontoAudioAt: encodedURL, to: taggedURL)
                try Task.checkCancellation()
                try self.adoptReplacementAudio(
                    from: finished, keepingBackup: !finishingImport, keepingExistingBackup: true)
                self.conversionProgress = 1.0
            } catch {
                if Task.isCancelled || error is CancellationError {
                    // A user cancel keeps the audio and carries on. Anything
                    // else that cancels this task is the document going away,
                    // and its state is no longer ours to touch.
                    tornDown = !self.conversionCancelledByUser
                } else {
                    self.errorMessage = "Conversion failed: \(error.localizedDescription)"
                }
            }
        }
    }

    /// A remote Chapter record landed: upsert it, keep the list sorted, and
    /// stay silent so it is not pushed straight back.
    ///
    /// A fetched chapter with no image never erases a local one. Every chapter
    /// upload is a full record, so any device that lacks the image (a failed
    /// asset download, a chapter that came in from a text import, a stale
    /// copy) would otherwise clear it on the server with its next title edit
    /// and this device would then wipe its own copy on fetch. Keeping the
    /// local bytes means the worst case is an image that outlives an
    /// intentional removal on another device, which the user can redo; the
    /// old behaviour's worst case was losing art with no way to notice.
    func applyRemoteChapter(_ chapter: Chapter) {
        guard var ep = episode else { return }
        if let index = ep.chapters.firstIndex(where: { $0.id == chapter.id }) {
            var merged = chapter
            if merged.imageData == nil {
                merged.imageData = ep.chapters[index].imageData
            }
            ep.chapters[index] = merged
        } else {
            ep.chapters.append(chapter)
        }
        ep.chapters.sortByStartTime()
        episode = ep
        saveSession()
    }

    func applyRemoteChapterDeletion(id chapterID: UUID) {
        guard var ep = episode,
              ep.chapters.contains(where: { $0.id == chapterID }) else { return }
        ep.chapters.removeAll { $0.id == chapterID }
        episode = ep
        saveSession()
    }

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
                try? data.write(to: cacheURL, options: .atomic)
            }
            self?.waveformLevels = bars
        }
    }

    func clearWorkingDirectory() {
        try? FileManager.default.removeItem(at: workingDirectory)
    }

    // MARK: - Subtitles

    func setSubtitles(_ subtitles: [Subtitle]) {
        generatedSubtitles = subtitles
        saveSubtitles()
        // Subtitles ride along on the Episode record as an asset.
        syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.subtitles])
    }

    private func saveSubtitles() {
        guard !generatedSubtitles.isEmpty else { return }

        do {
            let data = try JSONEncoder().encode(generatedSubtitles)
            try data.write(to: subtitlesURL, options: .atomic)
            print("📝 Saved \(generatedSubtitles.count) subtitles to disk")
        } catch {
            print("⚠️ Failed to save subtitles: \(error)")
        }
    }

    private func restoreSubtitles() {
        guard FileManager.default.fileExists(atPath: subtitlesURL.path) else { return }

        do {
            let data = try Data(contentsOf: subtitlesURL)
            generatedSubtitles = try JSONDecoder().decode([Subtitle].self, from: data)
            transcriptionState = .completed
            print("📝 Restored \(generatedSubtitles.count) subtitles from disk")
        } catch {
            print("⚠️ Failed to restore subtitles: \(error)")
        }
    }

    // MARK: - File Loading

    func loadAudioFile(from url: URL, autoTranscribe: Bool = true, applyProfile: (@Sendable (String, inout Episode) -> Void)? = nil) async {
        isLoading = true
        autoTranscribeOnLoad = autoTranscribe
        errorMessage = nil
        isConverting = false
        isReencoding = false
        holdsUploadForImportConversion = false
        conversionCancelledByUser = false
        conversionProgress = 0
        conversionTask?.cancel()
        conversionTask = nil
        waveformTask?.cancel()
        waveformLevels = nil
        // Belt-and-suspenders: this path is normally unreachable for a
        // document that is enhancing (the UI gates loading a new file behind
        // the same guards enhanceAudio checks), but nothing else clears
        // workingDirectory out from under a live enhancement quite like this
        // does, so cancel defensively rather than rely on that invariant.
        cancelEnhancement()

        clearWorkingDirectory()
        // Re-create the working directory after clearing
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

        do {
            let accessGranted = url.startAccessingSecurityScopedResource()

            let format = AudioFormat(from: url)
            let originalName = url.deletingPathExtension().lastPathComponent
            originalFileName = originalName

            if format.needsConversion {
                let metadata = try await AudioConversionService.readMetadata(from: url)

                var ep = Episode(
                    title: metadata.title,
                    duration: metadata.duration,
                    chapters: metadata.chapters,
                    sourceURL: nil
                )
                if ep.title == "current" {
                    ep.title = originalName
                }

                if !metadata.chapters.isEmpty {
                    print("📖 [AudioConversion] Found \(metadata.chapters.count) chapters in source file")
                }

                episode = ep
                hasUnsavedChanges = false
                isLoading = false
                isConverting = true

                conversionTask = Task { [weak self] in
                    await self?.performBackgroundConversion(
                        from: url,
                        fileName: originalName,
                        accessGranted: accessGranted,
                        applyProfile: applyProfile
                    )
                }
            } else {
                defer {
                    if accessGranted {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                try FileManager.default.copyItem(at: url, to: stagingAudioURL)
                try installAudio(from: stagingAudioURL)

                var ep = try id3Service.readEpisode(from: workingMP3URL)
                if ep.title == workingMP3URL.deletingPathExtension().lastPathComponent ||
                   ep.title == "current" {
                    ep.title = originalName
                }
                applyProfile?(originalName, &ep)
                episode = ep

                hasUnsavedChanges = false
                isLoading = false
                isAwaitingRemoteAudio = false

                saveSession(originalFileName: originalName)

                // "Convert MP3s when importing": encode it again at the
                // quality from Settings, but only when the file is larger
                // than that quality would make it. The sync announcement and
                // auto-transcription wait for the conversion, so the original
                // is never uploaded just to be replaced a minute later.
                if let quality = importConversionQuality(),
                   ReencodePolicy.shouldReencode(
                    sourceKbps: await AudioConversionService.bitrate(of: workingMP3URL), target: quality),
                   episode != nil {
                    startReencode(quality: quality, finishingImport: true)
                } else {
                    notifyEpisodeAndChaptersChanged()
                    prepareWaveform()
                    maybeStartAutoTranscription()
                }
            }
        } catch {
            errorMessage = "Failed to load audio: \(error.localizedDescription)"
            isConverting = false
            isLoading = false
        }
    }

    private func performBackgroundConversion(
        from sourceURL: URL,
        fileName: String,
        accessGranted: Bool,
        applyProfile: (@Sendable (String, inout Episode) -> Void)? = nil
    ) async {
        defer {
            if accessGranted {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let quality = MP3Quality.current

            // Convert into a staging file and move it into place only once it
            // is complete, so an interrupted conversion never leaves a partial
            // current.mp3 for the next launch to mistake for the episode.
            let stagingURL = stagingAudioURL
            try? FileManager.default.removeItem(at: stagingURL)
            try await AudioConversionService.convertToMP3(
                from: sourceURL,
                to: stagingURL,
                quality: quality
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.setProgress(\.conversionProgress, progress)
                }
            }
            try installAudio(from: stagingURL)

            var ep = try id3Service.readEpisode(from: workingMP3URL)
            if ep.title == workingMP3URL.deletingPathExtension().lastPathComponent ||
               ep.title == "current" {
                ep.title = fileName
            }

            // Preserve any chapters the user may have added while converting
            if let existingChapters = episode?.chapters, !existingChapters.isEmpty {
                ep.chapters = existingChapters
            }

            applyProfile?(fileName, &ep)
            episode = ep

            isConverting = false
            conversionProgress = 1.0
            isAwaitingRemoteAudio = false

            saveSession(originalFileName: fileName)
            // The audio is final now, so the whole episode can upload.
            notifyEpisodeAndChaptersChanged()
            prepareWaveform()
            maybeStartAutoTranscription()
            print("🔄 [AudioConversion] Background conversion complete, UI updated")
        } catch {
            if !Task.isCancelled {
                errorMessage = "Conversion failed: \(error.localizedDescription)"
            }
            isConverting = false
        }
    }

    // MARK: - Export

    func exportMP3(to url: URL) async {
        guard let ep = episode else { return }

        do {
            try id3Service.writeEpisode(ep, to: url)
            hasUnsavedChanges = false
            saveSession()
        } catch {
            errorMessage = "Failed to export: \(error.localizedDescription)"
        }
    }

    // MARK: - Chapter Import

    func importChaptersFromText(_ text: String) {
        guard var ep = episode else { return }

        do {
            let chapters = try TextChapterService.parseChapters(from: text)
            let replacedIDs = ep.chapters.map(\.id)
            ep.chapters = chapters
            episode = ep
            hasUnsavedChanges = true
            saveSession()
            notifyChaptersReplaced(previousIDs: replacedIDs, newChapters: chapters)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importChaptersFromJSON(url: URL) async {
        guard var ep = episode else { return }

        do {
            let accessGranted = url.startAccessingSecurityScopedResource()
            defer {
                if accessGranted {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let chapters = try await JSONChapterService.parseChapters(from: url)
            let replacedIDs = ep.chapters.map(\.id)
            ep.chapters = chapters
            episode = ep
            hasUnsavedChanges = true
            saveSession(originalFileName: ep.title)
            notifyChaptersReplaced(previousIDs: replacedIDs, newChapters: chapters)
        } catch {
            errorMessage = "Failed to import chapters: \(error.localizedDescription)"
        }
    }

    // MARK: - SRT Import

    func importSRTFile(from url: URL) {
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer {
            if accessGranted {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let subtitles = try [Subtitle].fromSRTString(content)

            transcriptionTask?.cancel()
            transcriptionTask = nil

            generatedSubtitles = subtitles
            transcriptionState = .completed
            transcriptionProgress = 1.0
            saveSubtitles()
            syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.subtitles])
        } catch {
            errorMessage = "Failed to import SRT: \(error.localizedDescription)"
        }
    }

    /// Sets the episode's show name without linking a show record. Used for CLI
    /// inbox drops whose `--show` name matched no existing show: the name is
    /// still applied as a label. Mirrors `AppState.associate` minus the showID.
    func applyImportedShowName(_ name: String) {
        guard var ep = episode else { return }
        ep.showName = name
        episode = ep
        saveSession()
        // Part of an import: the record is this device's to declare in full.
        syncNotifier?.episodeChanged(id, keys: nil)
    }

    // MARK: - Sync notification helpers

    /// The episode and every chapter it currently owns need uploading (a fresh
    /// import, or audio that just finished converting).
    private func notifyEpisodeAndChaptersChanged() {
        guard let notifier = syncNotifier else { return }
        // A whole new episode: every field is this device's to declare.
        notifier.episodeChanged(id, keys: nil)
        for chapter in episode?.chapters ?? [] {
            notifier.chapterChanged(chapter.id)
        }
    }

    /// Sets the whole chapter list in one step. Used by editors that keep
    /// their own undo history (the Mac interface records the list before an
    /// edit and restores it on undo). Sync stays sparse: only chapters that
    /// were added or actually changed are sent, and vanished ones deleted, so
    /// an undo of one title edit is still one chapter record on the wire.
    func replaceChapters(_ chapters: [Chapter]) {
        guard var ep = episode else { return }
        var sorted = chapters
        sorted.sortByStartTime()
        let previous = ep.chapters
        guard previous != sorted else { return }

        ep.chapters = sorted
        episode = ep
        hasUnsavedChanges = true
        saveSession()

        guard let notifier = syncNotifier else { return }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let survivingIDs = Set(sorted.map(\.id))
        for old in previous where !survivingIDs.contains(old.id) {
            notifier.chapterDeleted(old.id)
        }
        for chapter in sorted where previousByID[chapter.id] != chapter {
            notifier.chapterChanged(chapter.id)
        }
    }

    /// Chapter imports replace the whole list rather than editing it, so the
    /// records that vanished have to be deleted and the new ones created.
    private func notifyChaptersReplaced(previousIDs: [UUID], newChapters: [Chapter]) {
        guard let notifier = syncNotifier else { return }
        let survivingIDs = Set(newChapters.map(\.id))
        for oldID in previousIDs where !survivingIDs.contains(oldID) {
            notifier.chapterDeleted(oldID)
        }
        for chapter in newChapters {
            notifier.chapterChanged(chapter.id)
        }
    }

    // MARK: - Clip Export

    func startClipExport(subtitles: [Subtitle], config: VideoConfiguration) {
        guard let ep = episode, let sourceURL = ep.sourceURL else {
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
                    episode: ep,
                    subtitles: subtitles,
                    configuration: config,
                    audioSourceURL: sourceURL,
                    destinationURL: outputURL
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        if progress > (self?.clipExportProgress ?? 0) {
                            self?.setProgress(\.clipExportProgress, progress)
                        }
                    }
                }
                clipExportState = .completed(outputURL)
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

    // MARK: - Transcription

    /// Starts a background transcription for a just-imported document when the
    /// user's setting and all gates allow it. Silently does nothing otherwise.
    private func maybeStartAutoTranscription() {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }

        let isIdle: Bool
        if case .idle = transcriptionState { isIdle = true } else { isIdle = false }

        guard AutoTranscribeDecision.shouldStart(
            settingEnabled: UserDefaults.standard.bool(forKey: "autoTranscribeOnImport"),
            requested: autoTranscribeOnLoad,
            hasSource: episode?.sourceURL != nil,
            subtitlesEmpty: generatedSubtitles.isEmpty,
            isIdle: isIdle
        ) else { return }

        startBackgroundTranscription()
    }

    func startBackgroundTranscription() {
        guard #available(iOS 26.0, macOS 26.0, *) else {
            transcriptionState = .failed(SRTGenerationServiceUnavailable.unavailableMessage)
            return
        }

        guard let sourceURL = episode?.sourceURL else {
            transcriptionState = .failed("No audio file loaded")
            return
        }

        transcriptionTask?.cancel()

        transcriptionState = .transcribing
        transcriptionProgress = 0
        generatedSubtitles = []

        transcriptionTask = Task {
            await performBackgroundTranscription(from: sourceURL)
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private func performBackgroundTranscription(from url: URL) async {
        do {
            let duration = episode?.duration ?? 0

            let result = try await SRTGenerationService.generateSubtitles(
                from: url
            ) { [weak self] progressUpdate in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if duration > 0 {
                        self.setProgress(\.transcriptionProgress, progressUpdate.currentTime / duration)
                    }
                }
            }

            // Cancelled, or the episode was removed, while the last of the
            // audio was being read: the result has nowhere to go.
            guard !Task.isCancelled else { return }
            generatedSubtitles = result
            transcriptionState = .completed
            saveSubtitles()
            syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.subtitles])
        } catch {
            if Task.isCancelled {
                transcriptionState = .idle
            } else {
                transcriptionState = .failed(error.localizedDescription)
            }
        }
    }

    func cancelTranscription() {
        transcriptionTask?.cancel()
        transcriptionTask = nil
        transcriptionState = .idle
        transcriptionProgress = 0
        // Regenerating cleared the transcript on screen but not the one on
        // disk. Cancelling puts it back, so what is showing matches what a
        // relaunch would show.
        if generatedSubtitles.isEmpty { restoreSubtitles() }
    }

    func resetTranscription() {
        transcriptionTask?.cancel()
        transcriptionTask = nil
        transcriptionState = .idle
        transcriptionProgress = 0
        generatedSubtitles = []
        try? FileManager.default.removeItem(at: subtitlesURL)
        // The subtitles asset is gone; the record has to drop it too.
        if episode != nil {
            syncNotifier?.episodeChanged(id, keys: [SyncSchema.EpisodeKey.subtitles])
        }
    }

    // MARK: - Magic Chapters

    /// Generates chapters from the transcript with Apple's cloud model, or the
    /// on-device model when the cloud one cannot run, and replaces the
    /// chapter list. Callers confirm the replacement first when
    /// there are chapters to lose; this just does the work.
    func generateMagicChapters() {
        guard !generatedSubtitles.isEmpty else {
            magicChaptersState = .failed("No transcript available")
            return
        }
        guard magicChaptersState != .generating else { return }

        magicChaptersTask?.cancel()
        magicChaptersState = .generating
        magicChaptersProgress = 0

        magicChaptersTask = Task {
            await performMagicChapterGeneration()
        }
    }

    func cancelMagicChapters() {
        magicChaptersTask?.cancel()
        magicChaptersTask = nil
        magicChaptersState = .idle
        magicChaptersProgress = 0
    }

    private func performMagicChapterGeneration() async {
        do {
            let result = try await MagicChapterService.generateChapters(
                from: generatedSubtitles,
                duration: episode?.duration ?? 0
            ) { [weak self] fraction in
                self?.setProgress(\.magicChaptersProgress, fraction)
            }
            let chapters = result.chapters

            guard !Task.isCancelled else { return }
            guard episode != nil else {
                magicChaptersState = .failed("No episode loaded")
                return
            }
            applyGeneratedChapters(chapters)

            try? await Task.sleep(for: .seconds(2))
            if magicChaptersState == .completed {
                magicChaptersState = .idle
            }
        } catch is CancellationError {
            magicChaptersState = .idle
            magicChaptersProgress = 0
        } catch {
            if Task.isCancelled {
                magicChaptersState = .idle
            } else {
                magicChaptersState = .failed(error.localizedDescription)
            }
            magicChaptersProgress = 0
        }
    }

    /// Replaces the chapter list with a finished AI run's chapters. The list
    /// they replace is kept in `chaptersReplacedByMagic` until an editor
    /// turns it into an undo step, so Undo works even when no screen for
    /// this episode was showing when the run finished.
    func applyGeneratedChapters(_ chapters: [Chapter]) {
        guard var ep = episode else { return }
        let previous = ep.chapters
        ep.chapters = chapters
        episode = ep
        hasUnsavedChanges = true
        magicChaptersProgress = 1
        chaptersReplacedByMagic = previous
        magicChaptersState = .completed
        saveSession()
        notifyChaptersReplaced(previousIDs: previous.map(\.id), newChapters: chapters)
    }

    /// The chapter list the last AI run replaced, handed over once.
    private(set) var chaptersReplacedByMagic: [Chapter]?

    func takeChaptersReplacedByMagic() -> [Chapter]? {
        defer { chaptersReplacedByMagic = nil }
        return chaptersReplacedByMagic
    }

    func resetMagicChaptersState() {
        magicChaptersState = .idle
    }
}
