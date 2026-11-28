//
//  AppState+Sync.swift
//  ChapterPod
//

import Foundation
import CloudKit

extension CloudSyncService: ShowSyncNotifying {}
extension CloudSyncService: EpisodeSyncNotifying {}

extension AppState: SyncDataSource {
    func show(id: UUID) -> Show? { showStore.show(id: id) }
    func allShowIDs() -> [UUID] { showStore.shows.map(\.id) }

    func episodeSnapshot(id: UUID) -> EpisodeSyncSnapshot? {
        documents.first { $0.id == id }?.syncSnapshot()
    }

    func chapter(id: UUID) -> (chapter: Chapter, episodeID: UUID)? {
        for doc in documents {
            if let chapter = doc.episode?.chapters.first(where: { $0.id == id }) {
                return (chapter, doc.id)
            }
        }
        return nil
    }

    func allEpisodeIDs() -> [UUID] {
        documents.filter(\.hasEpisode).map(\.id)
    }

    func allChapterIDs(episodeID: UUID) -> [UUID] {
        documents.first { $0.id == episodeID }?.episode?.chapters.map(\.id) ?? []
    }
}

extension AppState: SyncChangeApplier {
    /// Feed-identity dedupe runs on every fetched show, not just at first
    /// sync: two devices that enable sync at roughly the same time each upload
    /// their own copy of a show before either has fetched the other's, and
    /// first-sync-only dedupe would leave that pair duplicated forever.
    ///
    /// The survivor is whichever of the two has the lexicographically smaller
    /// record name, so both devices independently pick the same winner and the
    /// loser's record is deleted once from each side rather than each device
    /// deleting the record the other kept.
    func applyRemoteShow(_ show: Show) {
        guard let localTwin = showStore.shows.first(where: {
            $0.id != show.id && ShowDeduplicator.isFeedTwin($0, show)
        }) else {
            showStore.applyRemote(show)
            return
        }

        let resolution = ShowDeduplicator.resolveRemoteTwin(local: localTwin, remote: show)
        showStore.mergeRemoteTwin(localID: localTwin.id, remoteID: show.id, merged: resolution.merged)
        remapDocuments(showID: resolution.loserID, to: resolution.survivorID)
        if resolution.survivorNeedsUpload {
            syncService.showChanged(resolution.survivorID)
        }
        // Both devices delete the same record, and a record that was never
        // uploaded is a harmless no-op delete.
        syncService.showDeleted(resolution.loserID)
        print("📝 [Sync] Merged duplicate show '\(resolution.merged.title)'")
    }

    func applyRemoteShowDeletion(id: UUID) { showStore.applyRemoteDeletion(id: id) }

    func applyRemoteEpisode(_ snapshot: EpisodeSyncSnapshot) {
        let doc: DocumentState
        if let existing = documents.first(where: { $0.id == snapshot.episodeID }) {
            doc = existing
            doc.applyRemoteEpisode(snapshot)
        } else {
            doc = DocumentState(id: snapshot.episodeID)
            doc.syncNotifier = syncService
            observeDocument(doc)
            doc.applyRemoteEpisode(snapshot)

            // A brand new episode should not evict the empty tab the user is
            // looking at, so append and only take the selection if nothing is
            // selected yet.
            documents.append(doc)
            if selectedDocumentID == nil { selectedDocumentID = doc.id }
            saveTabState()
            print("📝 [Sync] New episode arrived from iCloud: '\(snapshot.episodeTitle)'")
        }

        // Chapters that arrived ahead of this episode now have a home.
        for chapter in pendingRemoteChapters.drain(episodeID: snapshot.episodeID) {
            doc.applyRemoteChapter(chapter)
        }
    }

    /// The MP3 for an episode arrived, or was replaced. When its Episode
    /// record has not been applied yet (CloudKit batches are unordered), the
    /// file is staged straight into the working directory that episode will
    /// use: the CKAsset lives in a temp location the system may reclaim, so
    /// holding the URL until later is not an option, and `applyRemoteEpisode`
    /// already treats an MP3 sitting in the working directory as "the audio
    /// is here". A newer revision overwrites whatever is already staged, the
    /// same way an open document adopts a replacement.
    ///
    /// There is no `DocumentState` yet to hold `audioRevision` on, so the
    /// revision is written alongside the staged file as a sidecar; the
    /// document that eventually opens for this episode reads it back via
    /// `consumeStagedAudioRevision()` so a fetch that lands the audio ahead
    /// of its Episode record does not leave `audioRevision` stuck at 0.
    @discardableResult
    func applyRemoteEpisodeAudio(episodeID: UUID, fileURL: URL, revision: Int) -> Bool {
        if let doc = documents.first(where: { $0.id == episodeID }) {
            return doc.applyRemoteAudio(fileURL: fileURL, revision: revision)
        }
        let fm = FileManager.default
        let directory = AppState.workingCopyRoot.appendingPathComponent(episodeID.uuidString)
        let destination = directory.appendingPathComponent("current.mp3")
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            let staged = directory.appendingPathComponent("remote-replacement.mp3")
            try? fm.removeItem(at: staged)
            do {
                try fm.copyItem(at: fileURL, to: staged)
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
                DocumentState.stageAudioRevision(revision, in: directory)
                print("📝 [Sync] Replaced staged audio for an episode that is not open")
            } catch {
                print("⚠️ [Sync] Failed to replace staged audio from iCloud: \(error)")
                return false
            }
        } else {
            do {
                try fm.copyItem(at: fileURL, to: destination)
                DocumentState.stageAudioRevision(revision, in: directory)
                print("📝 [Sync] Staged audio for an episode that has not arrived yet")
            } catch {
                print("⚠️ [Sync] Failed to stage audio from iCloud: \(error)")
                return false
            }
        }
        return true
    }

    func applyRemoteEpisodeDeletion(id: UUID) {
        pendingRemoteChapters.removeAll(for: id)
        guard let index = documents.firstIndex(where: { $0.id == id }) else {
            // Deleted before its Episode record ever arrived: any staged audio
            // is orphaned, so clear the directory it was staged into.
            try? FileManager.default.removeItem(
                at: AppState.workingCopyRoot.appendingPathComponent(id.uuidString)
            )
            return
        }
        let doc = documents[index]
        stopObservingDocument(id: id)
        // Stop any ffmpeg pipeline still writing into this document's working
        // directory before the directory disappears out from under it.
        doc.cancelAllJobs()
        doc.clearWorkingDirectory()
        documents.remove(at: index)
        if selectedDocumentID == id {
            selectedDocumentID = documents.isEmpty
                ? nil
                : documents[min(index, documents.count - 1)].id
        }
        saveTabState()
    }

    func applyRemoteChapter(_ chapter: Chapter, episodeID: UUID) {
        if let doc = documents.first(where: { $0.id == episodeID }) {
            doc.applyRemoteChapter(chapter)
            return
        }
        // The episode record has not been applied yet (CloudKit batches are
        // unordered). Stage the chapter on disk until it is: the change token
        // moves on regardless, so an unchanged episode record is never sent
        // again and a dropped chapter would be lost permanently.
        pendingRemoteChapters.stage(chapter, episodeID: episodeID)
    }

    func applyRemoteChapterDeletion(id: UUID) {
        for doc in documents { doc.applyRemoteChapterDeletion(id: id) }
        // A chapter can be deleted while still waiting on its episode.
        pendingRemoteChapters.remove(chapterID: id)
    }

    func syncDidReportQuotaExceeded() {}                              // Task 12

    /// First fetch ever finished: reconcile pre-sync local shows with the
    /// cloud, then push everything the cloud has never seen.
    func initialFetchDidComplete() {
        runFirstSyncReconciliation()
    }

    func runFirstSyncReconciliation() {
        // At this point applyRemoteShow has already upserted every cloud show
        // into showStore, so "remote" shows are the ones the sync catalog
        // knows, and purely-local shows are the rest.
        let knownNames = syncService.knownRecordNamesForDedupe()
        let remote = showStore.shows.filter { knownNames.contains(SyncRecordMapper.recordID(forShow: $0.id).recordName) }
        let local = showStore.shows.filter { !knownNames.contains(SyncRecordMapper.recordID(forShow: $0.id).recordName) }
        let resolution = ShowDeduplicator.resolve(localShows: local, remoteShows: remote)

        for pair in resolution.merged {
            showStore.replaceForDedupe(localID: pair.localID, with: pair.merged)
            remapDocuments(showID: pair.localID, to: pair.merged.id)
            if pair.mergedNeedsUpload {
                syncService.showChanged(pair.merged.id)
            }
        }
        // Uploads: shows the cloud has never seen.
        for show in resolution.toUpload {
            syncService.showChanged(show.id)
        }
        // Deduped local shows are gone; their record was never uploaded, so
        // nothing to delete cloud-side.

        // Episodes and audio the cloud is missing are handled by the sweep
        // that runs after every fetch pass. It covers strictly more than the
        // old loop here did: that one only considered episodes whose Episode
        // record was unknown, so an episode whose metadata reached iCloud but
        // whose MP3 did not was invisible to it, and no amount of resyncing
        // would ever repair one.
        syncService.reconcileMissingUploads()
        print("📝 [Sync] First-sync reconciliation: \(resolution.merged.count) merged, \(resolution.toUpload.count) uploaded")
    }

    private func remapDocuments(showID oldID: UUID, to newID: UUID) {
        for doc in documents where doc.showID == oldID {
            doc.showID = newID
            doc.saveSession()
            // The Episode record still points at the show that just lost the
            // dedupe. Without this push, the next fetch of that record would
            // apply the dead showID back over the remap and undo it.
            syncService.episodeChanged(doc.id, keys: [SyncSchema.EpisodeKey.showID])
        }
    }
}
