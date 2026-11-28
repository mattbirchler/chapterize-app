//
//  CloudSyncServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

/// Covers the changed-key bookkeeping that decides which Episode fields a save
/// puts on the wire. No engine is ever started here, so nothing touches
/// CloudKit: the service buffers its pending changes and the assertions read
/// the bookkeeping directly.
@MainActor
struct CloudSyncServiceTests {

    private func makeService(
        prepare: (SyncCatalog) -> Void = { _ in }
    ) -> (service: CloudSyncService, catalog: SyncCatalog, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-catalog-\(UUID().uuidString)")
        let catalog = SyncCatalog(directory: directory)
        prepare(catalog)
        return (CloudSyncService(catalog: catalog), catalog, directory)
    }

    /// Pins the sync-enabled preference for the duration of a test. The test
    /// host is the app itself, so UserDefaults.standard is the user's real
    /// preferences: whatever the Settings toggle happens to say must not leak
    /// into what these tests assert. Returns the restore closure to defer.
    private func pinSyncEnabled(_ value: Bool = true) -> () -> Void {
        let prior = UserDefaults.standard.object(forKey: CloudSyncService.syncEnabledKey)
        UserDefaults.standard.set(value, forKey: CloudSyncService.syncEnabledKey)
        return {
            if let prior {
                UserDefaults.standard.set(prior, forKey: CloudSyncService.syncEnabledKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CloudSyncService.syncEnabledKey)
            }
        }
    }

    @Test func keyedChangesUnionUntilTheSaveLands() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.artwork])

        #expect(service.pendingChangedKeys(forRecordName: name)
                == [SyncSchema.EpisodeKey.title, SyncSchema.EpisodeKey.artwork])
    }

    /// A full save is queued because the whole record is this device's to
    /// declare (a fresh import). A narrow edit arriving before it sends must
    /// not shrink it back down to one field.
    @Test func fullSaveStaysFullAfterALaterKeyedChange() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: nil)
        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])

        #expect(service.pendingChangedKeys(forRecordName: name) == nil)   // nil == all keys
    }

    /// A position tick is a keyed change like any other, so it unions with a
    /// pending metadata edit instead of replacing it.
    @Test func positionPushUnionsWithAPendingMetadataEdit() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        service.playbackPositionChanged(episodeID: episodeID, force: true)

        #expect(service.pendingChangedKeys(forRecordName: name) == [
            SyncSchema.EpisodeKey.title,
            SyncSchema.EpisodeKey.playbackPosition,
            SyncSchema.EpisodeKey.positionModifiedAt
        ])
    }

    /// The relaunch case. An offline title edit queues a durable pending save;
    /// the process dies before it sends. A fresh service over the same catalog
    /// must still know the save is title-only, or it would rebuild a full
    /// record and ship `subtitles = nil` over another device's transcript.
    @Test func keyedChangesSurviveARelaunch() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])

        let afterRelaunch = CloudSyncService(catalog: SyncCatalog(directory: directory))
        #expect(afterRelaunch.pendingChangedKeys(forRecordName: name) == [SyncSchema.EpisodeKey.title])
    }

    // MARK: - Episode sync state (the per-row indicator)

    /// The audio record is the long pole; any pending record for the episode
    /// reads as uploading, including a chapter's.
    @Test func pendingRecordsReadAsUploading() {
        let episodeID = UUID()
        let chapterID = UUID()

        let episodePending = CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [chapterID],
            pendingUploads: [SyncRecordMapper.recordID(forEpisode: episodeID).recordName],
            audioUploaded: false, metadataUploaded: false)
        #expect(episodePending == .uploading)

        let audioPending = CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [],
            pendingUploads: [SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName],
            audioUploaded: false, metadataUploaded: true)
        #expect(audioPending == .uploading)

        let chapterPending = CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [chapterID],
            pendingUploads: [SyncRecordMapper.recordID(forChapter: chapterID).recordName],
            audioUploaded: true, metadataUploaded: true)
        #expect(chapterPending == .uploading)
    }

    /// Synced means the queue is clear AND the server holds the audio; a
    /// clear queue with no audio uploaded yet (an import still converting) is
    /// only waiting. Another episode's pending records are not ours.
    @Test func clearQueueIsSyncedOnlyOnceAudioIsUploaded() {
        let episodeID = UUID()
        let otherPending: Set<String> = [SyncRecordMapper.recordID(forEpisode: UUID()).recordName]

        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [],
            pendingUploads: otherPending,
            audioUploaded: true, metadataUploaded: true) == .synced)
        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [],
            pendingUploads: [],
            audioUploaded: false, metadataUploaded: true) == .waiting)
    }

    /// The regression that made an episode claim it was safely in iCloud while
    /// being absent everywhere else. A save that was abandoned is removed from
    /// the pending set, so "nothing queued" alone must never mean synced: the
    /// server has to be known to hold the Episode record too.
    @Test func audioUploadedWithoutMetadataIsNotSynced() {
        let episodeID = UUID()

        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [],
            pendingUploads: [],
            audioUploaded: true, metadataUploaded: false) == .waiting)
    }

    /// A record that exhausted its retries reads as failed rather than
    /// disappearing into waiting or synced, so the row can offer a Retry.
    @Test func exhaustedRecordsReadAsFailed() {
        let episodeID = UUID()
        let chapterID = UUID()
        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName

        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [chapterID],
            pendingUploads: [], failedRecords: [audioName],
            audioUploaded: false, metadataUploaded: true) == .failed)

        // A chapter's failure counts as the episode's failure too.
        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [chapterID],
            pendingUploads: [],
            failedRecords: [SyncRecordMapper.recordID(forChapter: chapterID).recordName],
            audioUploaded: true, metadataUploaded: true) == .failed)
    }

    /// A queued retry outranks a past failure: the episode is moving again, so
    /// the row should say uploading rather than keep showing an error.
    @Test func aQueuedRetryOutranksAPastFailure() {
        let episodeID = UUID()
        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName

        #expect(CloudSyncService.episodeSyncState(
            episodeID: episodeID, chapterIDs: [],
            pendingUploads: [audioName], failedRecords: [audioName],
            audioUploaded: false, metadataUploaded: true) == .uploading)
    }

    /// A failure recorded before a relaunch is still a failure after it: the
    /// service seeds its failed set from the catalog, so the row keeps its
    /// Retry button instead of reverting to an eternal "waiting".
    @Test func persistedFailuresSurviveARelaunch() {
        let episodeName = SyncRecordMapper.recordID(forEpisode: UUID()).recordName
        let (service, _, directory) = makeService { catalog in
            catalog.rememberFailedRecord(recordName: episodeName)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(service.failedRecordNames.contains(episodeName))
    }

    /// Retrying by hand clears the failure and re-queues the whole episode.
    @Test func manualRetryClearsFailureAndRequeues() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let episodeName = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.retryFailedUploads(episodeID: episodeID, chapterIDs: [])

        #expect(service.failedRecordNames.isEmpty)
        #expect(service.pendingUploadRecordNames.contains(episodeName))
        // A retry re-declares the record in full: a sparse save that failed
        // part-way through is not trustworthy.
        #expect(service.pendingChangedKeys(forRecordName: episodeName) == nil)
    }

    /// The indicator's live bookkeeping: an episode edit marks its record as
    /// pending upload even while the change is only buffered (no engine), and
    /// deleting the episode withdraws both the episode and audio names.
    @Test func pendingUploadNamesTrackBufferedChangesAndDeletion() {
        // Buffering only accepts changes while sync is enabled, so pin the
        // preference for the duration of the test.
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let episodeName = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        #expect(service.pendingUploadRecordNames.contains(episodeName))

        service.episodeDeleted(episodeID)
        #expect(service.pendingUploadRecordNames.isEmpty)
    }

    /// Before the account check has succeeded, the indicator must not claim
    /// anything about the cloud.
    @Test func stateIsUnavailableWithoutAnAvailableAccount() {
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(service.episodeSyncState(episodeID: UUID(), chapterIDs: []) == .unavailable)
    }

    // MARK: - Reconciliation sweep

    /// The self-heal for the episodes this whole change exists to fix: audio
    /// that is on disk locally but was never confirmed uploaded gets
    /// re-queued, without needing the user to edit or play the episode.
    @Test func reconciliationRequeuesAudioTheCloudIsMissing() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }

        let episodeID = UUID()
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("recon-\(UUID().uuidString).mp3")
        try? Data("audio".utf8).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        // The Episode record is already in the cloud; only its audio is not.
        // This is exactly the state a stranded episode is left in, and the
        // state the old first-sync-only reconciliation could never repair.
        let episodeRecord = CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        let (service, _, directory) = makeService { catalog in
            catalog.rememberServerRecord(episodeRecord)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = StubDataSource(episodeID: episodeID, audioFileURL: audioURL)
        service.dataSource = source

        service.reconcileMissingUploads()

        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName
        #expect(service.pendingUploadRecordNames.contains(audioName))
    }

    /// An episode still converting has no MP3 yet, so there is nothing to
    /// re-queue and the sweep must not enqueue a save it cannot build.
    @Test func reconciliationSkipsEpisodesWithNoAudioOnDisk() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let episodeID = UUID()
        let episodeRecord = CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        let (service, _, directory) = makeService { catalog in
            catalog.rememberServerRecord(episodeRecord)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        service.dataSource = StubDataSource(episodeID: episodeID, audioFileURL: nil)
        service.reconcileMissingUploads()

        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName
        #expect(!service.pendingUploadRecordNames.contains(audioName))
    }

    /// Audio the catalog already confirms is on the server is left alone: the
    /// whole point of the upload bookkeeping is never sending an MP3 twice.
    @Test func reconciliationLeavesConfirmedAudioAlone() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let episodeID = UUID()
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("recon-\(UUID().uuidString).mp3")
        try? Data("audio".utf8).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName
        let episodeRecord = CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        let (service, _, directory) = makeService { catalog in
            catalog.rememberServerRecord(episodeRecord)
            catalog.rememberAudioUploaded(recordName: audioName)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        service.dataSource = StubDataSource(episodeID: episodeID, audioFileURL: audioURL)
        service.reconcileMissingUploads()

        #expect(!service.pendingUploadRecordNames.contains(audioName))
    }

    /// A metadata edit must not discard a conflict-resolved position: the
    /// overlay is the only copy of the value the losing device has to send.
    @Test func metadataEditKeepsAConflictResolvedPositionOverlay() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName
        let (service, catalog, directory) = makeService { catalog in
            catalog.rememberPositionOverlay(
                SyncCatalog.PositionOverlay(position: 512, modifiedAt: Date()),
                forRecordName: name
            )
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        #expect(catalog.positionOverlay(forRecordName: name)?.position == 512)

        // A position push is a genuinely newer local truth, so it does clear it.
        service.playbackPositionChanged(episodeID: episodeID, force: true)
        #expect(catalog.positionOverlay(forRecordName: name) == nil)
    }

    // MARK: - Disabled-sync intake

    /// While sync is off, notifier intake is a complete no-op. Changed-key
    /// entries written for saves that will never exist could never be retired
    /// by a confirmed send, and would sit stale on disk forever.
    @Test func intakeIsANoOpWhileSyncIsDisabled() {
        let restoreSyncEnabled = pinSyncEnabled(false)
        defer { restoreSyncEnabled() }
        let (service, catalog, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        service.chapterChanged(UUID())

        #expect(service.pendingUploadRecordNames.isEmpty)
        #expect(catalog.changedKeys(forRecordName: name) == nil)
    }

    /// Turning sync off retires the pending bookkeeping wholesale: the saves
    /// it described are gone, and re-enabling declares the library in full.
    @Test func disablingSyncClearsPendingBookkeeping() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, catalog, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let name = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        #expect(catalog.changedKeys(forRecordName: name) != nil)

        service.setEnabled(false)
        #expect(service.pendingUploadRecordNames.isEmpty)
        #expect(catalog.changedKeys(forRecordName: name) == nil)
    }

    // MARK: - Fetched audio delivery

    private func makeAudioRecord(episodeID: UUID) -> (record: CKRecord, fileURL: URL) {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetched-\(UUID().uuidString).mp3")
        try? Data("remote audio".utf8).write(to: fileURL)
        let record = SyncRecordMapper.record(
            forEpisodeAudio: episodeID, fileURL: fileURL, revision: 1, existing: nil)
        return (record, fileURL)
    }

    /// The delivery mark is written only after the applier lands the file.
    /// The change token advances regardless of what the applier managed, so
    /// marking first is exactly how a placeholder got stuck downloading
    /// forever with the catalog swearing the audio had been delivered.
    @Test func fetchedAudioIsMarkedDeliveredOnlyOnSuccessfulApply() {
        let (service, catalog, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeID = UUID()
        let audioName = SyncRecordMapper.recordID(forEpisodeAudio: episodeID).recordName
        let (record, fileURL) = makeAudioRecord(episodeID: episodeID)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let applier = StubApplier()
        service.applier = applier

        applier.audioApplySucceeds = false
        service.apply(record: record)
        #expect(!catalog.hasUploadedAudio(recordName: audioName))
        #expect(catalog.refetchNeededRecordNames().contains(audioName))

        // The re-fetch path routes the record through apply again; success
        // retires the re-fetch entry and writes the delivery mark.
        applier.audioApplySucceeds = true
        service.apply(record: record)
        #expect(catalog.hasUploadedAudio(recordName: audioName))
        #expect(catalog.refetchNeededRecordNames().isEmpty)
    }

    /// The download sweep's decision: a local episode with no MP3 whose audio
    /// record the server holds is a candidate, alongside explicit failed
    /// applies; an episode whose audio is on disk is not.
    @Test func audioRefetchCandidatesCoverPlaceholdersAndFailedApplies() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let placeholderID = UUID()
        let placeholderAudioName = SyncRecordMapper.recordID(forEpisodeAudio: placeholderID).recordName
        let failedApplyName = "audio-\(UUID().uuidString)"

        let (service, catalog, directory) = makeService { catalog in
            catalog.rememberAudioUploaded(recordName: placeholderAudioName)
            catalog.rememberRefetchNeeded(recordName: failedApplyName)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let placeholderSource = StubDataSource(episodeID: placeholderID, audioFileURL: nil)
        service.dataSource = placeholderSource
        #expect(service.audioRefetchCandidates() == [placeholderAudioName, failedApplyName])

        // Audio on disk: nothing to re-fetch for that episode.
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("present-\(UUID().uuidString).mp3")
        try? Data("audio".utf8).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }
        let presentSource = StubDataSource(episodeID: placeholderID, audioFileURL: audioURL)
        service.dataSource = presentSource
        #expect(service.audioRefetchCandidates() == [failedApplyName])
    }

    // MARK: - Fetch-apply vs pending local saves

    /// A full zone refetch (expired change token, catalog reset) delivers the
    /// server's older copy of exactly the record the user just edited. It
    /// must not stomp the local edit, and the cached change tag must stay
    /// stale so the pending save conflicts and merges instead of silently
    /// overwriting the remote side.
    @Test func fetchedRecordWithAPendingLocalSaveIsHeld() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, catalog, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let applier = StubApplier()
        service.applier = applier
        let episodeID = UUID()
        let episodeName = SyncRecordMapper.recordID(forEpisode: episodeID).recordName

        service.episodeChanged(episodeID, keys: [SyncSchema.EpisodeKey.title])
        #expect(service.pendingUploadRecordNames.contains(episodeName))

        let fetched = CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        service.apply(record: fetched)

        #expect(applier.episodeApplyCount == 0)
        #expect(!catalog.hasServerRecord(forRecordName: episodeName))

        // The same record with nothing pending applies normally.
        let otherID = UUID()
        service.apply(record: CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: SyncRecordMapper.recordID(forEpisode: otherID)))
        #expect(applier.episodeApplyCount == 1)
        #expect(catalog.hasServerRecord(
            forRecordName: SyncRecordMapper.recordID(forEpisode: otherID).recordName))
    }

    /// Audio deliveries are exempt from the hold: applyRemoteAudio has its
    /// own revision guard, and skipping one would orphan the asset (the
    /// engine never redelivers an unchanged record).
    @Test func fetchedAudioAppliesEvenWithAPendingUploadForIt() {
        let restoreSyncEnabled = pinSyncEnabled()
        defer { restoreSyncEnabled() }
        let (service, _, directory) = makeService()
        defer { try? FileManager.default.removeItem(at: directory) }
        let applier = StubApplier()
        service.applier = applier
        let episodeID = UUID()
        let (record, fileURL) = makeAudioRecord(episodeID: episodeID)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        service.episodeAudioReplaced(episodeID)   // queues an audio upload
        service.apply(record: record)

        #expect(applier.audioApplyCount == 1)
    }
}

/// Records what the sync service asked it to apply, and answers the audio
/// apply with a scripted result.
@MainActor
private final class StubApplier: SyncChangeApplier {
    var audioApplySucceeds = true
    private(set) var audioApplyCount = 0

    private(set) var episodeApplyCount = 0
    private(set) var chapterApplyCount = 0

    func applyRemoteShow(_ show: Show) {}
    func applyRemoteShowDeletion(id: UUID) {}
    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) { episodeApplyCount += 1 }
    func applyRemoteEpisodeDeletion(id: UUID) {}
    func applyRemoteEpisodeAudio(episodeID: UUID, fileURL: URL, revision: Int) -> Bool {
        audioApplyCount += 1
        return audioApplySucceeds
    }
    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID) { chapterApplyCount += 1 }
    func applyRemoteChapterDeletion(id: UUID) {}
    func initialFetchDidComplete() {}
    func syncDidReportQuotaExceeded() {}
}

/// Minimal SyncDataSource holding exactly one episode, for the sweep tests.
@MainActor
private final class StubDataSource: SyncDataSource {
    let episodeID: UUID
    let audioFileURL: URL?

    init(episodeID: UUID, audioFileURL: URL?) {
        self.episodeID = episodeID
        self.audioFileURL = audioFileURL
    }

    func show(id: UUID) -> Show? { nil }
    func allShowIDs() -> [UUID] { [] }
    func allEpisodeIDs() -> [UUID] { [episodeID] }
    func allChapterIDs(episodeID: UUID) -> [UUID] { [] }
    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)? { nil }

    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot? {
        guard id == episodeID else { return nil }
        return EpisodeSyncSnapshot(
            episodeID: episodeID,
            episodeTitle: "Episode",
            showName: nil,
            showID: nil,
            originalFileName: "episode",
            createdAt: Date(),
            playbackPosition: 0,
            positionModifiedAt: Date(),
            artwork: nil,
            audioFileURL: audioFileURL,
            audioByteCount: audioFileURL.map { SyncRecordMapper.byteCount(of: $0) } ?? 0
        )
    }
}
