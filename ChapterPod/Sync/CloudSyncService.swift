//
//  CloudSyncService.swift
//  ChapterPod
//

import Foundation
import Combine
import CloudKit

/// What the app gives the engine when it needs full records to upload.
@MainActor protocol SyncDataSource: AnyObject {
    func show(id: UUID) -> Show?
    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot?
    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)?
    /// Everything that should exist in CloudKit, for first-sync upload.
    func allShowIDs() -> [UUID]
    func allEpisodeIDs() -> [UUID]
    func allChapterIDs(episodeID: UUID) -> [UUID]
}

/// How fetched remote changes land in the app.
@MainActor protocol SyncChangeApplier: AnyObject {
    func applyRemoteShow(_ show: Show)
    func applyRemoteShowDeletion(id: UUID)
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot)
    func applyRemoteEpisodeDeletion(id: UUID)
    /// The MP3 for an episode landed, possibly before its Episode record did.
    /// Returns whether the audio is now on this device's disk: the change
    /// token advances regardless, so the caller must only mark the asset
    /// delivered on true and queue a re-fetch on false.
    @discardableResult
    func applyRemoteEpisodeAudio(episodeID: UUID, fileURL: URL, revision: Int) -> Bool
    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID)
    func applyRemoteChapterDeletion(id: UUID)
    /// Called once after the first-ever fetch completes so the applier can run
    /// ShowDeduplicator and enqueue the initial library upload.
    func initialFetchDidComplete()
    func syncDidReportQuotaExceeded()
}

/// Where an episode stands relative to iCloud, for the per-row indicator.
/// The audio asset is the long pole (a full MP3 vs a few KB of metadata), so
/// "synced" deliberately means the server holds the audio too: it answers
/// "can I close this Mac and pick the episode up on my phone?"
enum EpisodeSyncState: Equatable {
    /// Sync is off, no iCloud account, or the engine has not started.
    case unavailable
    /// Nothing queued yet but the audio is not on the server either
    /// (typically an import still converting; the upload follows).
    case waiting
    /// One or more of this episode's records is queued or in flight.
    case uploading
    /// A save for this episode gave up after exhausting its retries. The user
    /// can retry it by hand. This state exists because the alternative was
    /// worse than useless: a terminally failed save used to be removed from
    /// the pending set, which made a broken episode render as `.synced`.
    case failed
    /// The server holds this episode's metadata and its audio asset, and
    /// nothing is queued. The "safe to close this device" signal.
    case synced
}

/// A transfer the UI can describe while it is happening. CloudKit exposes no
/// byte progress through CKSyncEngine (`perRecordProgressBlock` exists only on
/// CKModifyRecordsOperation / CKFetchRecordsOperation, which the engine does
/// not surface), so this carries what is genuinely known - which way the bytes
/// are going, how many of them there are, and when it started - rather than a
/// fabricated percentage.
struct SyncTransfer: Equatable {
    enum Direction: Equatable { case upload, download }

    var direction: Direction
    /// Total size of the audio being moved, 0 when not yet known.
    var byteCount: Int64
    var startedAt: Date

    var formattedSize: String? {
        guard byteCount > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

/// Thin wrapper around CKSyncEngine. All policy lives in SyncRecordMapper,
/// SyncConflictResolver, ShowDeduplicator, and SyncCatalog; this class only
/// moves records between them and the engine.
final class CloudSyncService: ObservableObject {
    static let syncEnabledKey = "iCloudSyncEnabled"

    @Published private(set) var accountStatus: CKAccountStatus = .couldNotDetermine
    @Published private(set) var isQuotaExceeded = false

    /// Record names with a save queued, buffered, or in flight. Drives the
    /// per-episode sync indicator; removal happens only on a confirmed send
    /// (or when the record is dropped/deleted), so an in-flight asset upload
    /// still reads as uploading even though the engine has already consumed
    /// the pending change.
    @Published private(set) var pendingUploadRecordNames: Set<String> = []

    /// Records whose save exhausted `SyncRetryPolicy.maxAttempts`, or failed
    /// with a genuinely terminal error. Mirrored into the catalog so the
    /// failed row survives a relaunch: the pending change is gone from the
    /// engine by then, and without this the record read back as an eternal
    /// "waiting" with nothing telling the user it needs their attention. A
    /// fresh local edit or a manual Retry clears it, and the reconciliation
    /// sweep deliberately skips failed records so a deterministic failure
    /// does not retry itself forever.
    @Published private(set) var failedRecordNames: Set<String> = []

    /// Audio transfers currently in flight, keyed by episode ID, so a row can
    /// say "Uploading 127 MB" instead of just "Uploading".
    @Published private(set) var audioTransfers: [UUID: SyncTransfer] = [:]

    weak var dataSource: SyncDataSource?
    weak var applier: SyncChangeApplier?

    /// Durable sync memory: engine state, server change tags, and the
    /// conflict-resolved playback positions and changed-key sets awaiting
    /// their retry. Those deliberately live there rather than in memory on
    /// this class: a pending .saveRecord survives relaunch, so everything that
    /// describes it has to as well, and reading through the catalog leaves no
    /// second copy to diverge.
    private let catalog: SyncCatalog
    private var engine: CKSyncEngine?
    private var container: CKContainer { CKContainer(identifier: SyncSchema.containerIdentifier) }

    /// Last time each episode's position was pushed, for the 30s throttle.
    private var lastPositionPush: [UUID: Date] = [:]
    /// Episode records whose in-flight save carries the audio asset. Promoted
    /// to the catalog only once the save succeeds, so a failure retries with
    /// the asset still attached. In-memory on purpose: losing it to a relaunch
    /// costs one extra upload, whereas persisting it too early could strand an
    /// episode in the cloud with no audio.
    private var audioUploadsInFlight: Set<String> = []
    /// True once this engine instance has completed its first fetch.
    private var didCompleteInitialFetch = false
    /// Consecutive failed save attempts per record, for the retry budget.
    /// Cleared on success and on any fresh local edit to that record.
    private var saveAttempts: [String: Int] = [:]
    /// How many times a batch build has deferred a record because its payload
    /// was not on disk yet. Bounded so a record that can never be built does
    /// not wedge the send loop, but generous enough that a file being swapped
    /// or converted gets several passes to settle.
    private var deferredBuilds: [String: Int] = [:]
    private static let maxDeferredBuilds = 4

    /// Local changes raised while no engine exists (launch gap, signed-out
    /// account, sync toggled off), replayed once one starts.
    private var bufferedChanges: [CKSyncEngine.PendingRecordZoneChange] = []
    /// Set when sync is switched back on: edits made while it was off never
    /// reached the engine, so the whole local library is re-enqueued once.
    private var needsFullLibraryUpload = false
    private var accountObserver: NSObjectProtocol?

    /// The catalog default is built inside the initializer rather than as a
    /// default argument: default argument expressions are evaluated in a
    /// nonisolated context, and SyncCatalog is @MainActor.
    init(catalog: SyncCatalog? = nil) {
        self.catalog = catalog ?? SyncCatalog()
        failedRecordNames = self.catalog.failedRecordNames()
        observeAccountChanges()
    }

    /// The two failure-set mutators; every change goes through these so the
    /// @Published set and its persisted copy cannot drift apart.
    private func rememberFailure(_ name: String) {
        failedRecordNames.insert(name)
        catalog.rememberFailedRecord(recordName: name)
    }

    private func clearFailure(_ name: String) {
        failedRecordNames.remove(name)
        catalog.forgetFailedRecord(recordName: name)
    }

    /// An account arriving later (sign-in, or iCloud switched on in Settings)
    /// is the only thing that can rescue a start() that bailed. The weak self
    /// is unwrapped before the Task: a weak capture is a var, and referencing a
    /// captured var from concurrent code is an error in the Swift 6 language mode.
    private func observeAccountChanges() {
        accountObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.accountDidChange() }
        }
    }

    deinit {
        if let accountObserver {
            NotificationCenter.default.removeObserver(accountObserver)
        }
    }

    // MARK: - Lifecycle

    /// True when this process is a test run. Unit tests are hosted by the app,
    /// so `ChapterPodApp` builds a full `AppState()` and starts a **real**
    /// engine against the developer's own iCloud, sharing the one on-disk
    /// catalog with the copy of the app they have open. Two engines writing
    /// the same `engine-state.bin` can persist a change token for records the
    /// other never applied, which skips those records permanently, and a test
    /// run could push or delete real records besides. Nothing about a test
    /// should touch CloudKit.
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    var isEnabled: Bool {
        if ScreenshotDemo.isActive { return false }
        return UserDefaults.standard.object(forKey: Self.syncEnabledKey) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.syncEnabledKey)
        if enabled {
            // Anything edited while sync was off never reached the engine, and
            // a populated catalog suppresses the first-sync upload, so push the
            // whole library once. Rare enough that the cost does not matter.
            needsFullLibraryUpload = true
            if engine != nil {
                uploadFullLibraryIfNeeded()
            } else {
                startIfEnabled()
            }
        } else {
            engine = nil
            // Nothing uploads while sync is off; re-enabling re-enqueues the
            // whole library, which rebuilds this set from scratch. The
            // changed-key entries describe pending saves that no longer
            // exist, so they go too.
            pendingUploadRecordNames.removeAll()
            failedRecordNames.removeAll()
            catalog.clearFailedRecords()
            catalog.clearAllChangedKeys()
            audioTransfers.removeAll()
            attemptedAudioRefetches.removeAll()
            saveAttempts.removeAll()
            deferredBuilds.removeAll()
            print("📝 [Sync] Stopped by user toggle")
        }
    }

    /// Gated on `isRunningTests` rather than `isEnabled` so the queueing and
    /// bookkeeping stay exercisable by unit tests, while nothing in a test run
    /// can ever reach CloudKit.
    func startIfEnabled() {
        guard isEnabled, engine == nil, !Self.isRunningTests else { return }
        Task { await start() }
    }

    /// Recovery hatch: throw away every change token and start over. The
    /// fresh engine re-fetches the entire zone, and because the catalog is
    /// empty afterwards, initialFetchDidComplete runs the same reconciliation
    /// as a first sync, re-uploading anything local the cloud turns out to
    /// lack. Local data is never touched.
    func resyncFromScratch() {
        guard isEnabled else { return }
        engine = nil
        catalog.removeAll()
        bufferedChanges.removeAll()
        lastPositionPush.removeAll()
        audioUploadsInFlight.removeAll()
        pendingUploadRecordNames.removeAll()
        failedRecordNames.removeAll()
        audioTransfers.removeAll()
        saveAttempts.removeAll()
        deferredBuilds.removeAll()
        attemptedAudioRefetches.removeAll()
        didCompleteInitialFetch = false
        print("📝 [Sync] Resync from scratch requested; state cleared")
        startIfEnabled()
    }

    /// Re-attempt every abandoned save for one episode. Backs the Retry action
    /// on a failed row: clears the retry budget so the records get a full fresh
    /// set of attempts, then re-enqueues whatever the cloud is still missing.
    func retryFailedUploads(episodeID: UUID, chapterIDs: [UUID]) {
        var names = [SyncRecordMapper.recordID(forEpisode: episodeID).recordName,
                     SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName]
        names.append(contentsOf: chapterIDs.map { SyncRecordMapper.recordID(forChapter: $0).recordName })
        for name in names {
            clearFailure(name)
            saveAttempts.removeValue(forKey: name)
            deferredBuilds.removeValue(forKey: name)
        }
        // Re-declare the whole episode: a record that failed may have failed
        // part-way through a sparse save, so narrow keys are not trustworthy.
        episodeChanged(episodeID, keys: nil)
        for chapterID in chapterIDs { chapterChanged(chapterID) }
        print("📝 [Sync] Manual retry requested for episode \(episodeID)")
    }

    private func accountDidChange() {
        guard isEnabled else { return }
        if engine == nil {
            startIfEnabled()
        } else {
            Task { accountStatus = (try? await container.accountStatus()) ?? .couldNotDetermine }
        }
    }

    private func start() async {
        accountStatus = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard accountStatus == .available else {
            print("📝 [Sync] iCloud account unavailable (\(accountStatus.rawValue)); staying local only")
            return
        }
        guard engine == nil else { return }

        // A catalog written against the other CloudKit environment is foreign
        // state; using it here is how a false tombstone deletes local data.
        // Must run before the engine state is read: the change tokens inside
        // it are per-environment too.
        catalog.validateEnvironment(SyncEnvironment.current)

        // CKSyncEngine.State.Serialization conforms to Codable.
        var stateSerialization: CKSyncEngine.State.Serialization?
        if let data = catalog.engineState {
            stateSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }

        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: stateSerialization,
            delegate: self
        )
        let engine = CKSyncEngine(configuration)
        self.engine = engine

        didCompleteInitialFetch = !catalog.knownRecordNames().isEmpty

        // Make sure our zone exists before anything saves into it.
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncSchema.zoneID))])

        // Pending changes ride inside the engine's serialized state, so a save
        // queued before the process died is still queued now: reflect it in
        // the indicator the same as a fresh enqueue.
        for change in engine.state.pendingRecordZoneChanges {
            if case .saveRecord(let recordID) = change {
                pendingUploadRecordNames.insert(recordID.recordName)
            }
        }

        // Replay anything the app changed before the engine was ready.
        if !bufferedChanges.isEmpty {
            engine.state.add(pendingRecordZoneChanges: bufferedChanges)
            print("📝 [Sync] Replayed \(bufferedChanges.count) buffered change(s)")
            bufferedChanges.removeAll()
        }
        uploadFullLibraryIfNeeded()
        let known = catalog.knownRecordNames()
        let breakdown = "\(known.filter { $0.hasPrefix("show-") }.count) shows, "
            + "\(known.filter { $0.hasPrefix("episode-") }.count) episodes, "
            + "\(known.filter { $0.hasPrefix("chapter-") }.count) chapters, "
            + "\(known.filter { $0.hasPrefix("audio-") }.count) audio"
        print("📝 [Sync] Engine started (\(stateSerialization == nil ? "fresh state" : "restored state"), \(known.count) known: \(breakdown))")
    }

    /// Re-enqueues every local record. Only used when sync is switched back on;
    /// the flag survives a nil data source so a later start still covers it.
    private func uploadFullLibraryIfNeeded() {
        guard needsFullLibraryUpload, let dataSource else { return }
        needsFullLibraryUpload = false
        // This re-declares the library; it is not a fresh edit to any one
        // record, so it must not displace a conflict-resolved position whose
        // retry is still outstanding.
        for showID in dataSource.allShowIDs() {
            enqueueSave(SyncRecordMapper.recordID(forShow: showID), clearsPositionOverlay: false)
        }
        for episodeID in dataSource.allEpisodeIDs() {
            enqueueSave(SyncRecordMapper.recordID(forEpisode: episodeID), clearsPositionOverlay: false)
            enqueueAudioIfNeeded(episodeID: episodeID)
            for chapterID in dataSource.allChapterIDs(episodeID: episodeID) {
                enqueueSave(SyncRecordMapper.recordID(forChapter: chapterID), clearsPositionOverlay: false)
            }
        }
    }

    /// Re-enqueues anything the cloud is missing that this device can supply.
    ///
    /// This exists because every other path that uploads audio is incidental:
    /// `enqueueAudioIfNeeded` is only reachable from `episodeChanged`, so once
    /// an audio save was lost - a dropped batch build, a save abandoned by the
    /// old failure policy - nothing retried it unless the user happened to
    /// edit or play that episode again. Episodes sat with their metadata and
    /// chapters in iCloud and no MP3, and no amount of resyncing fixed them,
    /// because the resync path keyed off the Episode record and never looked
    /// at the audio record at all.
    ///
    /// Runs after every fetch pass, so it also covers the case where another
    /// device tells us about an episode whose audio we hold locally. Cheap: a
    /// loop over open documents plus set lookups, and it enqueues nothing in
    /// the steady state.
    func reconcileMissingUploads() {
        guard isEnabled, let dataSource else { return }
        let known = catalog.knownRecordNames()
        var requeuedMetadata = 0
        var requeuedAudio = 0

        for episodeID in dataSource.allEpisodeIDs() {
            let episodeName = SyncRecordMapper.recordID(forEpisode: episodeID).recordName
            let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName

            // Metadata the server has never confirmed. Full save: if the cloud
            // has no copy, every field is ours to declare.
            if !known.contains(episodeName),
               !pendingUploadRecordNames.contains(episodeName),
               !failedRecordNames.contains(episodeName),
               dataSource.episodeSnapshot(id: episodeID) != nil {
                episodeChanged(episodeID, keys: nil)
                for chapterID in dataSource.allChapterIDs(episodeID: episodeID) {
                    chapterChanged(chapterID)
                }
                requeuedMetadata += 1
                continue   // episodeChanged already covers the audio record
            }

            // Audio the server does not hold but this device does.
            if !catalog.hasUploadedAudio(recordName: audioName),
               !pendingUploadRecordNames.contains(audioName),
               !failedRecordNames.contains(audioName),
               let snapshot = dataSource.episodeSnapshot(id: episodeID),
               snapshot.audioFileURL != nil {
                enqueueSave(SyncRecordMapper.recordID(forEpisodeAudio: episodeID),
                            clearsPositionOverlay: false)
                requeuedAudio += 1
            }
        }

        if requeuedMetadata > 0 || requeuedAudio > 0 {
            print("📝 [Sync] Reconciliation re-queued \(requeuedMetadata) episode(s) and \(requeuedAudio) audio asset(s)")
        }
    }

    /// Audio record names this run has already tried to re-fetch, so a
    /// persistently failing asset costs one request per launch, not one per
    /// fetch pass.
    private var attemptedAudioRefetches: Set<String> = []

    /// Which audio records this device should pull down directly: explicit
    /// failed applies, plus any local episode with no MP3 whose audio record
    /// the server is known to hold. Split out from the network step so tests
    /// can exercise the decision without CloudKit.
    func audioRefetchCandidates() -> Set<String> {
        var wanted = catalog.refetchNeededRecordNames()
        guard let dataSource else { return wanted }
        for episodeID in dataSource.allEpisodeIDs() {
            let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName
            if let snapshot = dataSource.episodeSnapshot(id: episodeID),
               snapshot.audioFileURL == nil,
               catalog.hasUploadedAudio(recordName: audioName)
                || catalog.hasServerRecord(forRecordName: audioName) {
                wanted.insert(audioName)
            }
        }
        return wanted
    }

    /// The download-side counterpart of `reconcileMissingUploads`. CKSyncEngine
    /// never redelivers an unchanged record, so an asset whose one delivery
    /// was lost (a failed copy mid-apply, or bookkeeping that marked it
    /// delivered when it was not) has no path back through the engine; this
    /// fetches the record directly and routes it through the normal apply.
    /// Runs after every fetch pass; enqueues nothing in the steady state.
    func reconcileMissingDownloads() {
        guard isEnabled, engine != nil, applier != nil else { return }
        let toFetch = audioRefetchCandidates().subtracting(attemptedAudioRefetches)
        guard !toFetch.isEmpty else { return }
        attemptedAudioRefetches.formUnion(toFetch)
        print("📝 [Sync] Re-fetching \(toFetch.count) audio record(s) whose delivery was lost")
        let database = container.privateCloudDatabase
        Task { [weak self] in
            // One at a time: each record carries a whole MP3 asset.
            for name in toFetch.sorted() {
                let recordID = CKRecord.ID(recordName: name, zoneID: SyncSchema.zoneID)
                do {
                    let record = try await database.record(for: recordID)
                    guard let self else { return }
                    self.apply(record: record)
                } catch let error as CKError where error.code == .unknownItem {
                    // The server genuinely does not hold it; stop pretending
                    // it does, so the row reads waiting rather than synced
                    // and the source device's sweep can re-upload.
                    print("⚠️ [Sync] Server no longer holds \(name); clearing its delivery bookkeeping")
                    self?.catalog.forgetRecord(recordName: name)
                } catch {
                    // Transient (network, rate limit): the next launch's
                    // first fetch pass tries again.
                    print("⚠️ [Sync] Audio re-fetch failed for \(name): \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Episode sync state

    /// Where one episode stands relative to iCloud, for its row indicator.
    func episodeSyncState(episodeID: UUID, chapterIDs: [UUID]) -> EpisodeSyncState {
        guard isEnabled, accountStatus == .available else { return .unavailable }
        let episodeName = SyncRecordMapper.recordID(forEpisode: episodeID).recordName
        return Self.episodeSyncState(
            episodeID: episodeID,
            chapterIDs: chapterIDs,
            pendingUploads: pendingUploadRecordNames,
            failedRecords: failedRecordNames,
            audioUploaded: catalog.hasUploadedAudio(
                recordName: SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName),
            metadataUploaded: catalog.hasServerRecord(forRecordName: episodeName)
        )
    }

    /// The pure derivation, split out so tests can exercise it without an
    /// engine or an iCloud account.
    ///
    /// - Parameter metadataUploaded: whether the server is known to hold the
    ///   Episode record itself. Required for `.synced`, because "nothing is
    ///   queued" is not the same as "everything landed": an abandoned save is
    ///   also not queued, and reporting that as synced is exactly how an
    ///   episode came to show a checkmark while being absent on every other
    ///   device.
    static func episodeSyncState(episodeID: UUID,
                                 chapterIDs: [UUID],
                                 pendingUploads: Set<String>,
                                 failedRecords: Set<String> = [],
                                 audioUploaded: Bool,
                                 metadataUploaded: Bool) -> EpisodeSyncState {
        var names = [SyncRecordMapper.recordID(forEpisode: episodeID).recordName,
                     SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName]
        names.append(contentsOf: chapterIDs.map { SyncRecordMapper.recordID(forChapter: $0).recordName })
        // A live retry outranks a past failure: if anything is queued, the
        // episode is still moving.
        if names.contains(where: pendingUploads.contains) { return .uploading }
        if names.contains(where: failedRecords.contains) { return .failed }
        return (audioUploaded && metadataUploaded) ? .synced : .waiting
    }

    /// The in-flight audio transfer for an episode, if any, for the row label.
    func audioTransfer(episodeID: UUID) -> SyncTransfer? { audioTransfers[episodeID] }

    // MARK: - Local change intake

    /// For first-sync dedupe: which record names the catalog already knows.
    func knownRecordNamesForDedupe() -> Set<String> { catalog.knownRecordNames() }

    func showChanged(_ id: UUID) { enqueueSave(SyncRecordMapper.recordID(forShow: id)) }
    func showDeleted(_ id: UUID) { enqueueDelete(SyncRecordMapper.recordID(forShow: id)) }
    func chapterChanged(_ id: UUID) { enqueueSave(SyncRecordMapper.recordID(forChapter: id)) }
    func chapterDeleted(_ id: UUID) { enqueueDelete(SyncRecordMapper.recordID(forChapter: id)) }

    /// - Parameter keys: the Episode fields this change touched, or nil for a
    ///   full-record save. Keyed changes union with each other; once a full
    ///   save is queued for a record it stays full, because a later narrow
    ///   change cannot un-declare the fields the full save was queued to send.
    func episodeChanged(_ id: UUID, keys: Set<String>?) {
        // While sync is off, intake is a complete no-op: enqueueSave would
        // drop the change anyway, and recording changed keys for a save that
        // will never exist leaves stale bookkeeping behind (re-enabling
        // declares the whole library in full instead).
        guard isEnabled else { return }
        let recordID = SyncRecordMapper.recordID(forEpisode: id)
        if let keys {
            markChangedKeys(recordID, keys: keys)
            // A metadata edit says nothing about playback position, so a
            // conflict-resolved position still has to survive into the retry;
            // only a change that actually touches the position outranks it.
            enqueueSave(recordID,
                        trackAllKeys: false,
                        clearsPositionOverlay: keys.contains(SyncSchema.EpisodeKey.playbackPosition))
        } else {
            enqueueSave(recordID)
        }
        // Queued after the episode save: the audio record references it, so
        // sending the audio first risks a .referenceViolation whose retry
        // would re-upload the whole MP3.
        enqueueAudioIfNeeded(episodeID: id)
    }

    func episodeDeleted(_ id: UUID) {
        // Chapters and the audio record cascade server-side via their
        // .deleteSelf reference, but we still forget any catalog entries for
        // them on this device, including the write-once audio bookkeeping.
        let audioRecordName = SyncRecordMapper.recordID(forEpisodeAudio: id).recordName
        audioUploadsInFlight.remove(audioRecordName)
        pendingUploadRecordNames.remove(audioRecordName)
        clearFailure(audioRecordName)
        saveAttempts.removeValue(forKey: audioRecordName)
        deferredBuilds.removeValue(forKey: audioRecordName)
        audioTransfers.removeValue(forKey: id)
        catalog.forgetRecord(recordName: audioRecordName)
        enqueueDelete(SyncRecordMapper.recordID(forEpisode: id))
    }

    /// Queues the episode's MP3 as its own record, once. The catalog flag is
    /// only set after a save carrying the asset actually succeeded, so a
    /// failed upload retries with the file still attached; a snapshot with no
    /// audio yet (an import still converting) simply does nothing, and the
    /// save that follows conversion picks it up.
    private func enqueueAudioIfNeeded(episodeID: UUID) {
        let audioRecordID = SyncRecordMapper.recordID(forEpisodeAudio: episodeID)
        guard !catalog.hasUploadedAudio(recordName: audioRecordID.recordName),
              let snapshot = dataSource?.episodeSnapshot(id: episodeID),
              snapshot.audioFileURL != nil else { return }
        enqueueSave(audioRecordID, clearsPositionOverlay: false)
    }

    func playbackPositionChanged(episodeID: UUID, force: Bool) {
        let now = Date()
        if !force, let last = lastPositionPush[episodeID], now.timeIntervalSince(last) < 30 { return }
        lastPositionPush[episodeID] = now
        episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.playbackPosition,
                                         SyncSchema.EpisodeKey.positionModifiedAt])
    }

    /// current.mp3 was replaced locally (enhance or revert). Clears the
    /// write-once bookkeeping so the new asset uploads as an update of the
    /// same audio-<episodeID> record; the revision on the record lets other
    /// devices see it is new content.
    func episodeAudioReplaced(_ id: UUID) {
        let audioRecordID = SyncRecordMapper.recordID(forEpisodeAudio: id)
        catalog.forgetAudioUploaded(recordName: audioRecordID.recordName)
        enqueueSave(audioRecordID, clearsPositionOverlay: false)
    }

    /// - Parameter clearsPositionOverlay: pass false for saves that merely
    ///   re-declare existing local state (the full-library re-upload). Only a
    ///   genuine new local edit outranks a conflict-resolved position.
    private func enqueueSave(_ recordID: CKRecord.ID,
                             trackAllKeys: Bool = true,
                             clearsPositionOverlay: Bool = true) {
        // Sync off means no save will ever exist for this change; writing any
        // bookkeeping for it would only go stale.
        guard isEnabled else { return }
        // A new local edit is a new chance: it may well be the change that
        // makes the record valid again, so it gets a fresh retry budget.
        clearFailure(recordID.recordName)
        saveAttempts.removeValue(forKey: recordID.recordName)
        deferredBuilds.removeValue(forKey: recordID.recordName)
        if clearsPositionOverlay {
            // A fresh local change outranks any position a past conflict
            // resolved: the data source is now the newer truth for this record.
            catalog.forgetPositionOverlay(recordName: recordID.recordName)
        }
        if trackAllKeys {
            // "All keys" conflict policy: re-apply every field we serialize.
            // Simpler than per-field dirty tracking, correct because each
            // record type's fields all come from one local source of truth.
            // .all is sticky: once a full save is queued, a later
            // position-only change must not narrow it.
            catalog.rememberChangedKeys(.all, forRecordName: recordID.recordName)
        }
        guard let engine else {
            print("📝 [Sync] Buffered save for \(recordID.recordName) (no engine yet)")
            buffer(.saveRecord(recordID))
            // buffer() drops the change when sync is disabled; mirror that so
            // the indicator never claims an upload that will not happen.
            if isEnabled { pendingUploadRecordNames.insert(recordID.recordName) }
            return
        }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        pendingUploadRecordNames.insert(recordID.recordName)
        print("📝 [Sync] Queued save for \(recordID.recordName) (\(engine.state.pendingRecordZoneChanges.count) pending)")
    }

    /// Holds a change until an engine exists. Last intent per record wins, so a
    /// delete supersedes a queued save and vice versa.
    private func buffer(_ change: CKSyncEngine.PendingRecordZoneChange) {
        guard isEnabled else { return }
        let recordID: CKRecord.ID
        switch change {
        case .saveRecord(let id): recordID = id
        case .deleteRecord(let id): recordID = id
        @unknown default: return
        }
        bufferedChanges.removeAll { $0 == .saveRecord(recordID) || $0 == .deleteRecord(recordID) }
        bufferedChanges.append(change)
    }

    /// Which keys a pending save should put on the wire, or nil for "all of
    /// them" (either a full save is queued or this device has no record of
    /// what changed, and a complete upload is the safe reading of both).
    /// Internal so the sparse-save bookkeeping is directly testable.
    func pendingChangedKeys(forRecordName name: String) -> Set<String>? {
        switch catalog.changedKeys(forRecordName: name) {
        case .only(let keys): return keys
        case .all, nil: return nil
        }
    }

    private func markChangedKeys(_ recordID: CKRecord.ID, keys: Set<String>) {
        switch catalog.changedKeys(forRecordName: recordID.recordName) {
        case .all:
            break   // already covers everything
        case .only(let existing):
            catalog.rememberChangedKeys(.only(existing.union(keys)), forRecordName: recordID.recordName)
        case nil:
            catalog.rememberChangedKeys(.only(keys), forRecordName: recordID.recordName)
        }
    }

    private func enqueueDelete(_ recordID: CKRecord.ID) {
        guard isEnabled else { return }
        // A delete supersedes any queued save of the same record.
        pendingUploadRecordNames.remove(recordID.recordName)
        catalog.forgetPositionOverlay(recordName: recordID.recordName)
        guard let engine else {
            buffer(.deleteRecord(recordID))
            return
        }
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
    }

    // MARK: - Record building

    /// Why a queued save could not be turned into a record right now. The
    /// distinction matters: `.gone` means the user deleted the thing and the
    /// save should be discarded, while `.notReady` means the payload simply is
    /// not on disk yet (an import still converting, an enhancement mid-swap).
    /// Collapsing the two is how audio saves were being thrown away: a queued
    /// upload that happened to be built during the `replaceItemAt` window read
    /// as "this episode no longer exists" and was removed forever.
    private enum RecordBuildResult {
        case ready(CKRecord)
        case notReady
        case gone
    }

    private func record(for recordID: CKRecord.ID) -> RecordBuildResult {
        guard let parsed = SyncRecordMapper.entityID(fromRecordName: recordID.recordName),
              let dataSource else { return .gone }
        let existing = catalog.serverRecord(forRecordName: recordID.recordName)
        switch parsed.type {
        case SyncSchema.RecordType.show:
            guard let show = dataSource.show(id: parsed.id) else { return .gone }
            return .ready(SyncRecordMapper.record(for: show, existing: existing))
        case SyncSchema.RecordType.episode:
            guard let snapshot = dataSource.episodeSnapshot(id: parsed.id) else { return .gone }
            return .ready(episodeRecord(recordID: recordID, snapshot: snapshot, existing: existing))
        case SyncSchema.RecordType.chapter:
            guard let pair = dataSource.chapter(id: parsed.id) else { return .gone }
            return .ready(SyncRecordMapper.record(for: pair.chapter, episodeID: pair.episodeID, existing: existing))
        case SyncSchema.RecordType.episodeAudio:
            guard let snapshot = dataSource.episodeSnapshot(id: parsed.id) else { return .gone }
            // The episode is here but its MP3 is not on disk yet. Keep the
            // save queued rather than discarding it.
            guard let audioURL = snapshot.audioFileURL else { return .notReady }
            // Promoted to the catalog only once this save succeeds, so a
            // failure rebuilds the record with the asset still attached.
            audioUploadsInFlight.insert(recordID.recordName)
            audioTransfers[parsed.id] = SyncTransfer(
                direction: .upload,
                byteCount: snapshot.audioByteCount,
                startedAt: Date()
            )
            return .ready(SyncRecordMapper.record(
                forEpisodeAudio: parsed.id, fileURL: audioURL,
                revision: snapshot.audioRevision, existing: existing))
        default:
            return .gone
        }
    }

    /// Clears the in-flight audio transfer for a record name, if it names one.
    private func clearAudioTransfer(forRecordName name: String) {
        guard let parsed = SyncRecordMapper.entityID(fromRecordName: name),
              parsed.type == SyncSchema.RecordType.episodeAudio else { return }
        audioTransfers.removeValue(forKey: parsed.id)
    }

    /// Builds an Episode save. Every value is mapped onto a throwaway record
    /// first so this can pick exactly which keys go on the wire: a
    /// position-only push must upload two scalars, and a title edit must not
    /// touch the transcript the server holds.
    private func episodeRecord(recordID: CKRecord.ID,
                               snapshot: EpisodeSyncSnapshot,
                               existing: CKRecord?) -> CKRecord {
        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: pendingChangedKeys(forRecordName: recordID.recordName),
            isFirstUpload: existing == nil
        )

        // Mapping an asset writes a temp file, so drop the ones this save is
        // not going to copy across anyway.
        var source = snapshot
        if !keys.contains(SyncSchema.EpisodeKey.artwork) { source.artwork = nil }
        if !keys.contains(SyncSchema.EpisodeKey.subtitles) { source.subtitlesFileURL = nil }

        let mapped = SyncRecordMapper.record(for: source, existing: nil)
        // A conflict may have decided another device's position is newer.
        // Carry that decision into the retry instead of re-uploading ours.
        if let overlay = catalog.positionOverlay(forRecordName: recordID.recordName) {
            mapped[SyncSchema.EpisodeKey.playbackPosition] = overlay.position
            mapped[SyncSchema.EpisodeKey.positionModifiedAt] = overlay.modifiedAt
        }

        let target = existing ?? CKRecord(recordType: SyncSchema.RecordType.episode, recordID: recordID)
        SyncRecordMapper.copy(keys: keys, from: mapped, to: target)
        return target
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudSyncService: CKSyncEngineDelegate {
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        // Without a data source every record build returns nil, and the
        // provider treats nil as "this entity is gone, drop the save". Defer
        // the whole batch instead of silently emptying the queue.
        guard dataSource != nil else {
            print("📝 [Sync] No data source yet; deferring this batch")
            return nil
        }
        let allPending = syncEngine.state.pendingRecordZoneChanges
        let pending = allPending.filter {
            context.options.scope.contains($0)
        }
        if !allPending.isEmpty {
            print("📝 [Sync] Send batch: \(pending.count) of \(allPending.count) pending change(s) in scope")
        }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            switch await self.record(for: recordID) {
            case .ready(let record):
                await MainActor.run { self.deferredBuilds.removeValue(forKey: recordID.recordName) }
                return record

            case .notReady:
                // The entity is here, its payload is not on disk yet. Leaving
                // the change pending is the whole point: it will be built on a
                // later pass. Bounded so a record that can never be built does
                // not wedge the send loop forever.
                let exhausted = await MainActor.run { () -> Bool in
                    let attempts = (self.deferredBuilds[recordID.recordName] ?? 0) + 1
                    self.deferredBuilds[recordID.recordName] = attempts
                    return attempts > Self.maxDeferredBuilds
                }
                if exhausted {
                    print("⚠️ [Sync] Giving up building \(recordID.recordName): payload still not on disk after \(Self.maxDeferredBuilds) passes")
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                    await MainActor.run {
                        self.deferredBuilds.removeValue(forKey: recordID.recordName)
                        self.pendingUploadRecordNames.remove(recordID.recordName)
                        self.rememberFailure(recordID.recordName)
                        self.clearAudioTransfer(forRecordName: recordID.recordName)
                    }
                } else {
                    print("📝 [Sync] Deferring \(recordID.recordName): payload not ready yet")
                }
                return nil

            case .gone:
                // Entity vanished locally (e.g. deleted while queued): drop the save.
                print("⚠️ [Sync] Dropping queued save for \(recordID.recordName): no local entity for it")
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                await MainActor.run {
                    self.pendingUploadRecordNames.remove(recordID.recordName)
                    self.deferredBuilds.removeValue(forKey: recordID.recordName)
                    self.clearAudioTransfer(forRecordName: recordID.recordName)
                }
                return nil
            }
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // A torn-down engine can still be draining its event stream while its
        // replacement runs. Zombie events must never touch the catalog: an
        // interleaved stateUpdate from a dead engine can overwrite the live
        // engine's change token and silently skip records forever.
        guard syncEngine === engine else {
            print("📝 [Sync] Ignoring event from a replaced engine instance")
            return
        }
        switch event {
        case .stateUpdate(let stateUpdate):
            catalog.engineState = try? JSONEncoder().encode(stateUpdate.stateSerialization)

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signOut, .switchAccounts:
                // Everything queued or remembered belongs to the old account;
                // none of it may leak into the next one. catalog.removeAll()
                // drops the persisted overlays along with state and change tags.
                catalog.removeAll()
                bufferedChanges.removeAll()
                needsFullLibraryUpload = false
                lastPositionPush.removeAll()
                audioUploadsInFlight.removeAll()
                pendingUploadRecordNames.removeAll()
                failedRecordNames.removeAll()
                audioTransfers.removeAll()
                saveAttempts.removeAll()
                deferredBuilds.removeAll()
                attemptedAudioRefetches.removeAll()
                engine = nil
                accountStatus = .noAccount
                print("📝 [Sync] Account signed out or switched; sync stopped, local data kept")
            case .signIn:
                // A fresh engine's state has no account recorded, so its first
                // event on first launch is always .signIn for the CURRENT
                // account. Tearing the engine down here (as this code once did)
                // churns replacement engines whose interleaved state writes can
                // persist a change token for records that were never applied,
                // permanently skipping them. We only ever start an engine when
                // an account is available, so a genuinely different account
                // arrives as .switchAccounts, never .signIn: this event is
                // informational.
                accountStatus = .available
                print("📝 [Sync] Account sign-in reported; engine continues")
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges:
            break   // single zone; zone-level deletions handled implicitly

        case .fetchedRecordZoneChanges(let changes):
            if !changes.modifications.isEmpty || !changes.deletions.isEmpty {
                print("📝 [Sync] Fetched \(changes.modifications.count) change(s), \(changes.deletions.count) deletion(s)")
            }
            for modification in changes.modifications {
                apply(record: modification.record)
            }
            for deletion in changes.deletions {
                applyDeletion(recordID: deletion.recordID)
            }

        case .sentRecordZoneChanges(let sent):
            if !sent.savedRecords.isEmpty || !sent.failedRecordSaves.isEmpty
                || !sent.deletedRecordIDs.isEmpty || !sent.failedRecordDeletes.isEmpty {
                print("📝 [Sync] Sent: \(sent.savedRecords.count) saved, \(sent.deletedRecordIDs.count) deleted, \(sent.failedRecordSaves.count) save failure(s), \(sent.failedRecordDeletes.count) delete failure(s)")
            }
            for failure in sent.failedRecordSaves {
                print("⚠️ [Sync] Save failed for \(failure.record.recordID.recordName): CKError \(failure.error.code.rawValue)")
            }
            for saved in sent.savedRecords {
                let name = saved.recordID.recordName
                pendingUploadRecordNames.remove(name)
                clearFailure(name)
                saveAttempts.removeValue(forKey: name)
                deferredBuilds.removeValue(forKey: name)
                clearAudioTransfer(forRecordName: name)
                catalog.rememberServerRecord(saved)
                catalog.forgetChangedKeys(recordName: name)
                catalog.forgetPositionOverlay(recordName: name)
                if audioUploadsInFlight.remove(name) != nil {
                    catalog.rememberAudioUploaded(recordName: name)
                }
            }
            for deletedID in sent.deletedRecordIDs {
                forgetDeletedRecord(deletedID)
            }
            for failure in sent.failedRecordSaves {
                // The asset did not land, so the rebuilt retry must attach it again.
                audioUploadsInFlight.remove(failure.record.recordID.recordName)
                handleSaveFailure(failure, syncEngine: syncEngine)
            }
            for (recordID, error) in sent.failedRecordDeletes {
                handleDeleteFailure(recordID: recordID, error: error, syncEngine: syncEngine)
            }
            if sent.failedRecordSaves.isEmpty {
                isQuotaExceeded = false
            }

        case .didFetchChanges:
            let known = catalog.knownRecordNames()
            print("📝 [Sync] Fetch pass finished (catalog now \(known.count): "
                + "\(known.filter { $0.hasPrefix("show-") }.count) shows, "
                + "\(known.filter { $0.hasPrefix("episode-") }.count) episodes, "
                + "\(known.filter { $0.hasPrefix("chapter-") }.count) chapters, "
                + "\(known.filter { $0.hasPrefix("audio-") }.count) audio)")
            if !didCompleteInitialFetch {
                didCompleteInitialFetch = true
                applier?.initialFetchDidComplete()
            }
            // Runs on every pass, not just the first: this is what repairs an
            // episode whose audio never made it up, and it is the reason
            // "Resync from iCloud" can now actually fix one. The first-sync
            // path deliberately cannot, since it only considers episodes whose
            // Episode record the cloud has never seen.
            reconcileMissingUploads()
            reconcileMissingDownloads()

        case .willSendChanges:
            print("📝 [Sync] Send pass starting")

        case .didSendChanges:
            print("📝 [Sync] Send pass finished")

        default:
            break
        }
    }

    /// Internal rather than private so tests can drive a fetched record
    /// through the apply path without an engine.
    func apply(record: CKRecord) {
        // A record this device has its own queued save for is not applied
        // over local state: a full zone refetch (an expired change token, a
        // build switch) delivers the server's older copy of exactly the
        // record the user just edited, and overwriting local state with it
        // is how a freshly dragged chapter artwork failed to stick. The
        // cached change tag is deliberately left stale too - refreshing it
        // would let the pending save land without raising a conflict and
        // silently overwrite the remote edit, whereas the stale tag forces
        // .serverRecordChanged and the resolver merges both sides. Audio
        // records are exempt: applyRemoteAudio has its own revision guard,
        // and skipping a delivery would orphan the asset.
        let name = record.recordID.recordName
        if record.recordType != SyncSchema.RecordType.episodeAudio,
           pendingUploadRecordNames.contains(name) {
            print("📝 [Sync] Holding fetched \(name): a local save is pending, the conflict merge reconciles them")
            return
        }
        catalog.rememberServerRecord(record)
        guard let applier else { return }
        switch record.recordType {
        case SyncSchema.RecordType.show:
            applier.applyRemoteShow(SyncRecordMapper.show(from: record))
        case SyncSchema.RecordType.episode:
            applier.applyRemoteEpisode(SyncRecordMapper.episodeSnapshot(from: record))
        case SyncSchema.RecordType.chapter:
            guard let ref = record[SyncSchema.episodeReferenceKey] as? CKRecord.Reference,
                  let parsed = SyncRecordMapper.entityID(fromRecordName: ref.recordID.recordName) else { return }
            applier.applyRemoteChapter(SyncRecordMapper.chapter(from: record), episodeID: parsed.id)
        case SyncSchema.RecordType.episodeAudio:
            // The record name carries the episode ID, so the audio can be
            // placed whether or not its Episode record has arrived yet.
            guard let parsed = SyncRecordMapper.entityID(fromRecordName: record.recordID.recordName),
                  let fileURL = SyncRecordMapper.audioFileURL(from: record) else { return }
            let landed = applier.applyRemoteEpisodeAudio(
                episodeID: parsed.id, fileURL: fileURL,
                revision: SyncRecordMapper.audioRevision(from: record)
            )
            if landed {
                // The server holds this MP3 and now so do we: without the
                // mark, this device would queue its own upload of the same
                // file and make every other device re-download it. Marked
                // only on success - the change token advances regardless of
                // what the applier managed, and marking a failed copy is
                // exactly how a placeholder got stuck downloading forever.
                // The mark lives in the catalog, not a @Published property,
                // so nudge observers: a placeholder can flip straight from
                // waiting to synced on this fetch.
                objectWillChange.send()
                catalog.rememberAudioUploaded(recordName: record.recordID.recordName)
                catalog.forgetRefetchNeeded(recordName: record.recordID.recordName)
            } else {
                print("⚠️ [Sync] Fetched audio for \(record.recordID.recordName) could not be applied; queued for re-fetch")
                catalog.rememberRefetchNeeded(recordName: record.recordID.recordName)
            }
        default:
            break
        }
    }

    private func applyDeletion(recordID: CKRecord.ID) {
        pendingUploadRecordNames.remove(recordID.recordName)
        clearFailure(recordID.recordName)
        saveAttempts.removeValue(forKey: recordID.recordName)
        deferredBuilds.removeValue(forKey: recordID.recordName)
        clearAudioTransfer(forRecordName: recordID.recordName)
        catalog.forgetRecord(recordName: recordID.recordName)
        catalog.forgetPositionOverlay(recordName: recordID.recordName)
        guard let applier,
              let parsed = SyncRecordMapper.entityID(fromRecordName: recordID.recordName) else { return }
        switch parsed.type {
        case SyncSchema.RecordType.show: applier.applyRemoteShowDeletion(id: parsed.id)
        case SyncSchema.RecordType.episode: applier.applyRemoteEpisodeDeletion(id: parsed.id)
        case SyncSchema.RecordType.chapter: applier.applyRemoteChapterDeletion(id: parsed.id)
        case SyncSchema.RecordType.episodeAudio:
            // Audio records only ever die with their episode, whose own
            // deletion removes the document and its working copy.
            break
        default: break
        }
    }

    private func handleSaveFailure(
        _ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave,
        syncEngine: CKSyncEngine
    ) {
        let recordID = failure.record.recordID
        let ckError = failure.error
        let name = recordID.recordName

        switch SyncRetryPolicy.saveDisposition(for: ckError.code) {
        case .resolveConflict:
            guard let serverRecord = ckError.serverRecord else { return }
            // A full save re-applies every field the record type has, not just
            // the ones `allKeys()` reports: a nil value (a cleared show name,
            // removed artwork) is absent from allKeys() but is still an edit
            // this device made and has to win.
            let changedKeys = pendingChangedKeys(forRecordName: recordID.recordName)
                ?? (failure.record.recordType == SyncSchema.RecordType.episode
                    ? Set(SyncRecordMapper.episodeFieldKeys)
                    : Set(failure.record.allKeys()))
            let resolved = SyncConflictResolver.resolve(
                serverRecord: serverRecord,
                localRecord: failure.record,
                locallyChangedKeys: changedKeys
            )
            catalog.rememberServerRecord(resolved)
            // rememberServerRecord keeps system fields only, and the retry
            // rebuilds every value from the data source, so the one merged
            // value that cannot be re-derived locally is carried separately.
            // (Re-applying `resolved` through the applier is not an option:
            // ckError.serverRecord carries no asset payloads and would wipe
            // local audio/artwork URLs.)
            if resolved.recordType == SyncSchema.RecordType.episode,
               let position = resolved["playbackPosition"] as? TimeInterval,
               let modifiedAt = resolved["positionModifiedAt"] as? Date {
                catalog.rememberPositionOverlay(
                    SyncCatalog.PositionOverlay(position: position, modifiedAt: modifiedAt),
                    forRecordName: recordID.recordName
                )
            }
            saveAttempts.removeValue(forKey: name)
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        case .recreate:
            // The server does not hold the record our bookkeeping says it
            // does. Never delete local data off a failed save (fetched
            // deletions are the only deletion signal); instead forget the
            // stale server memory so the retry rebuilds a fresh, full create
            // with no change tag and, for an audio record, its asset
            // re-attached.
            print("📝 [Sync] Server does not know \(name); re-sending as a fresh create")
            catalog.forgetRecord(recordName: name)
            // An episode the server lost implies its audio record is gone
            // too; clearing the upload mark lets the reconciliation sweep
            // re-send the MP3 instead of trusting stale bookkeeping.
            if let parsed = SyncRecordMapper.entityID(fromRecordName: name),
               parsed.type == SyncSchema.RecordType.episode {
                catalog.forgetRecord(
                    recordName: SyncRecordMapper.recordID(forEpisodeAudio: parsed.id).recordName)
            }
            retrySave(recordID, error: ckError, syncEngine: syncEngine)

        case .deletedRemotely:
            // Unreachable for saves (saveDisposition maps unknownItem to
            // .recreate); listed for exhaustiveness over the shared enum.
            applyDeletion(recordID: recordID)

        case .quotaExceeded:
            isQuotaExceeded = true
            applier?.syncDidReportQuotaExceeded()
            // Leave the pending change queued; the engine retries later. Not
            // counted against the retry budget: the user has to free space,
            // and burning through five attempts would only mark it failed.
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        case .recreateZone:
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncSchema.zoneID))])
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])

        case .retry:
            retrySave(recordID, error: ckError, syncEngine: syncEngine)

        case .terminal:
            markFailed(recordID, code: ckError.code, reason: "not retryable")
        }
    }

    /// Re-enqueues a failed save against the attempt budget. The engine has
    /// already consumed the pending change, so without re-enqueueing, the edit
    /// is lost for good. This is the default for any code we do not
    /// specifically recognise: a wasted retry is cheap, an abandoned episode
    /// is not.
    private func retrySave(_ recordID: CKRecord.ID, error: CKError, syncEngine: CKSyncEngine) {
        let name = recordID.recordName
        let attempts: Int
        if SyncRetryPolicy.countsAgainstAttemptBudget(error.code) {
            attempts = (saveAttempts[name] ?? 0) + 1
            saveAttempts[name] = attempts
            guard attempts <= SyncRetryPolicy.maxAttempts else {
                markFailed(recordID, code: error.code,
                           reason: "gave up after \(attempts) attempts")
                return
            }
        } else {
            // An innocent casualty of another record's failed batch; only the
            // guilty record's budget burns down.
            attempts = max(saveAttempts[name] ?? 0, 1)
        }
        let delay = SyncRetryPolicy.retryDelay(for: error, attempt: attempts)
        print("📝 [Sync] Retrying \(name) in \(Int(delay))s "
            + "(attempt \(attempts)/\(SyncRetryPolicy.maxAttempts), CKError \(error.code.rawValue))")
        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
    }

    /// A save that will not be retried. Surfaced rather than swallowed: the
    /// row shows a failed state with a Retry action, so the user is not left
    /// with an episode that silently never leaves this device.
    private func markFailed(_ recordID: CKRecord.ID, code: CKError.Code, reason: String) {
        let name = recordID.recordName
        pendingUploadRecordNames.remove(name)
        rememberFailure(name)
        saveAttempts.removeValue(forKey: name)
        clearAudioTransfer(forRecordName: name)
        print("⚠️ [Sync] Save failed for \(name): CKError \(code.rawValue) (\(reason))")
    }

    /// A delete is an explicit, already-confirmed user action, so a transient
    /// failure must not quietly abandon it: the engine has consumed the
    /// pending change by the time this runs, and without re-enqueueing, the
    /// episode or show would reappear on every other device.
    private func handleDeleteFailure(recordID: CKRecord.ID,
                                     error: CKError,
                                     syncEngine: CKSyncEngine) {
        switch SyncRetryPolicy.disposition(for: error.code) {
        case .deletedRemotely, .recreateZone:
            // Already gone server-side, or there is no zone left to delete
            // from. Either way the record is not there, which is the goal.
            forgetDeletedRecord(recordID)

        case .retry, .quotaExceeded, .resolveConflict, .recreate:
            // Same inversion as saves: anything not provably hopeless is
            // retried, bounded by the same budget. Batch casualties are not
            // counted here either; only the guilty record's budget burns.
            // (.recreate never comes out of disposition(for:); it is listed
            // for exhaustiveness.)
            let name = recordID.recordName
            if SyncRetryPolicy.countsAgainstAttemptBudget(error.code) {
                let attempts = (saveAttempts[name] ?? 0) + 1
                saveAttempts[name] = attempts
                guard attempts <= SyncRetryPolicy.maxAttempts else {
                    print("⚠️ [Sync] Delete failed for \(name): CKError \(error.code.rawValue), gave up after \(attempts) attempts")
                    saveAttempts.removeValue(forKey: name)
                    return
                }
            }
            syncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])

        case .terminal:
            print("⚠️ [Sync] Delete failed for \(recordID.recordName): CKError \(error.code.rawValue) (not retryable)")
        }
    }

    private func forgetDeletedRecord(_ recordID: CKRecord.ID) {
        // forgetRecord drops the changed-key entry and the audio-upload mark.
        catalog.forgetRecord(recordName: recordID.recordName)
        catalog.forgetPositionOverlay(recordName: recordID.recordName)
        audioUploadsInFlight.remove(recordID.recordName)
        pendingUploadRecordNames.remove(recordID.recordName)
        clearFailure(recordID.recordName)
        saveAttempts.removeValue(forKey: recordID.recordName)
        deferredBuilds.removeValue(forKey: recordID.recordName)
        clearAudioTransfer(forRecordName: recordID.recordName)
    }
}
