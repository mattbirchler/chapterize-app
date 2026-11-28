//
//  AppStateMultiDocTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 3/29/26.
//

import XCTest
@testable import Chapterize

@MainActor
final class AppStateMultiDocTests: XCTestCase {

    func testInitStartsWithOneEmptyDocument() {
        let appState = AppState(restoreSessions: false)
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertNotNil(appState.selectedDocumentID)
        XCTAssertNotNil(appState.selectedDocument)
        XCTAssertFalse(appState.selectedDocument!.hasEpisode)
    }

    func testAddEmptyDocument() {
        let appState = AppState(restoreSessions: false)
        let initialCount = appState.documents.count
        appState.addEmptyDocument()
        XCTAssertEqual(appState.documents.count, initialCount + 1)
        XCTAssertEqual(appState.selectedDocumentID, appState.documents.last?.id)
    }

    func testCloseDocumentSelectsNeighbor() {
        let appState = AppState(restoreSessions: false)
        appState.addEmptyDocument()
        appState.addEmptyDocument()
        XCTAssertEqual(appState.documents.count, 3)

        let middleDoc = appState.documents[1]
        appState.selectDocument(id: middleDoc.id)
        appState.closeDocument(id: middleDoc.id)

        XCTAssertEqual(appState.documents.count, 2)
        XCTAssertNotNil(appState.selectedDocumentID)
        XCTAssertTrue(appState.documents.contains(where: { $0.id == appState.selectedDocumentID }))
    }

    func testCloseLastDocumentLeavesNoSelection() {
        let appState = AppState(restoreSessions: false)
        XCTAssertEqual(appState.documents.count, 1)
        let onlyDoc = appState.documents[0]

        appState.closeDocument(id: onlyDoc.id)
        XCTAssertTrue(appState.documents.isEmpty)
        XCTAssertNil(appState.selectedDocumentID)
    }

    func testRequestCloseEmptyDocumentClosesImmediately() {
        let appState = AppState(restoreSessions: false)
        let onlyDoc = appState.documents[0]

        appState.requestCloseDocument(id: onlyDoc.id)

        XCTAssertNil(appState.pendingCloseDocumentID)
        XCTAssertTrue(appState.documents.isEmpty)
    }

    func testRequestCloseLoadedDocumentAsksForConfirmation() {
        let appState = AppState(restoreSessions: false)
        let doc = appState.documents[0]
        doc.episode = Episode(title: "Episode 42", duration: 60)

        appState.requestCloseDocument(id: doc.id)

        XCTAssertEqual(appState.pendingCloseDocumentID, doc.id)
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertEqual(appState.pendingCloseEpisodeTitle, "Episode 42")

        appState.cancelPendingClose()
        XCTAssertNil(appState.pendingCloseDocumentID)
        XCTAssertEqual(appState.documents.count, 1)
    }

    func testConfirmPendingCloseRemovesDocument() {
        let appState = AppState(restoreSessions: false)
        let doc = appState.documents[0]
        doc.episode = Episode(title: "Episode 42", duration: 60)

        appState.requestCloseDocument(id: doc.id)
        appState.confirmPendingClose()

        XCTAssertNil(appState.pendingCloseDocumentID)
        XCTAssertTrue(appState.documents.isEmpty)
    }

    func testSelectDocument() {
        let appState = AppState(restoreSessions: false)
        appState.addEmptyDocument()
        let firstDoc = appState.documents[0]

        appState.selectDocument(id: firstDoc.id)
        XCTAssertEqual(appState.selectedDocumentID, firstDoc.id)
    }

    func testSmartOpenReplacesEmptyTab() {
        let appState = AppState(restoreSessions: false)
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertFalse(appState.selectedDocument!.hasEpisode)

        let oldID = appState.selectedDocumentID
        let newDoc = appState.addDocumentSmartly()
        XCTAssertEqual(appState.documents.count, 1)
        XCTAssertNotEqual(appState.documents[0].id, oldID)
        XCTAssertEqual(appState.selectedDocumentID, newDoc.id)
    }

    func testSmartOpenAddsTabWhenCurrentHasEpisode() {
        let appState = AppState(restoreSessions: false)
        appState.selectedDocument?.episode = Episode(title: "Existing", duration: 120, chapters: [])

        let newDoc = appState.addDocumentSmartly()
        XCTAssertEqual(appState.documents.count, 2)
        XCTAssertEqual(appState.selectedDocumentID, newDoc.id)
    }

    // MARK: - Sync

    /// CloudKit batches are unordered and the change token advances either way,
    /// so a chapter that arrives before its episode has to be held: an
    /// unchanged episode record is never redelivered.
    func testChaptersArrivingBeforeTheirEpisodeAreBuffered() {
        let appState = AppState(restoreSessions: false)
        let episodeID = UUID()
        defer { appState.documents.forEach { $0.clearWorkingDirectory() } }

        let early = Chapter(startTime: 30, title: "Early Bird")
        appState.applyRemoteChapter(early, episodeID: episodeID)
        XCTAssertNil(appState.documents.first { $0.id == episodeID })

        appState.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Late Episode", showName: nil,
            showID: nil, originalFileName: "late", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        let doc = appState.documents.first { $0.id == episodeID }
        XCTAssertEqual(doc?.episode?.chapters.map(\.title), ["Early Bird"])
        XCTAssertTrue(appState.pendingRemoteChapters.chapters(for: episodeID).isEmpty)
    }

    /// The buffer used to live only in memory, so a relaunch between the
    /// chapter fetch and the episode fetch lost the chapter for good: the
    /// change token had already moved past it. It is staged on disk now, so a
    /// second AppState (a fresh launch) still finds it.
    func testChaptersBufferedBeforeTheirEpisodeSurviveRelaunch() {
        let episodeID = UUID()
        let stagingDir = AppState.workingCopyRoot.appendingPathComponent(episodeID.uuidString)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let art = Data([0xFF, 0xD8, 0xFF, 1, 2, 3])
        let firstLaunch = AppState(restoreSessions: false)
        defer { firstLaunch.documents.forEach { $0.clearWorkingDirectory() } }
        let early = Chapter(startTime: 30, title: "Early Bird", imageData: art, linkURL: URL(string: "https://example.com"))
        let doomed = Chapter(startTime: 60, title: "Deleted before its episode")
        firstLaunch.applyRemoteChapter(early, episodeID: episodeID)
        firstLaunch.applyRemoteChapter(doomed, episodeID: episodeID)
        firstLaunch.applyRemoteChapterDeletion(id: doomed.id)
        XCTAssertEqual(firstLaunch.pendingRemoteChapters.chapters(for: episodeID).map(\.id), [early.id])

        let secondLaunch = AppState(restoreSessions: false)
        defer { secondLaunch.documents.forEach { $0.clearWorkingDirectory() } }
        secondLaunch.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Late Episode", showName: nil,
            showID: nil, originalFileName: "late", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        let doc = secondLaunch.documents.first { $0.id == episodeID }
        XCTAssertEqual(doc?.episode?.chapters.map(\.title), ["Early Bird"])
        XCTAssertEqual(doc?.episode?.chapters.first?.imageData, art)
        XCTAssertEqual(doc?.episode?.chapters.first?.linkURL?.absoluteString, "https://example.com")
        XCTAssertTrue(secondLaunch.pendingRemoteChapters.chapters(for: episodeID).isEmpty)
    }

    // MARK: - Persistence

    /// A corrupt tabs.json used to drop every tab even though each document
    /// directory was intact. The tab list is rebuilt from the directories
    /// that hold a session, and the bad file is kept as tabs.json.corrupt.
    func testCorruptTabsFileIsRebuiltFromDocumentsOnDisk() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChapterPodTests-\(UUID().uuidString)")
        AppState.workingCopyRootOverride = root
        defer {
            AppState.workingCopyRootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }

        let demo = try XCTUnwrap(Bundle.main.url(forResource: "DemoEpisode-rebooted", withExtension: "mp3"))
        let older = DocumentState()
        try FileManager.default.copyItem(at: demo, to: older.workingMP3URL)
        older.episode = Episode(title: "Older", duration: 10)
        older.saveSession()
        let newer = DocumentState()
        try FileManager.default.copyItem(at: demo, to: newer.workingMP3URL)
        newer.episode = Episode(title: "Newer", duration: 10)
        newer.saveSession()
        // Staged audio for an episode that never arrived is not a document.
        let stagedOnly = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: stagedOnly, withIntermediateDirectories: true)
        try Data("mp3".utf8).write(to: stagedOnly.appendingPathComponent("current.mp3"))
        try Data("{ not tabs".utf8).write(to: root.appendingPathComponent("tabs.json"))

        let appState = AppState(restoreSessions: false)
        appState.restoreAllSessions()

        XCTAssertEqual(Set(appState.documents.map(\.id)), [older.id, newer.id])
        XCTAssertEqual(appState.documents.map { $0.episode?.title }, ["Older", "Newer"])
        XCTAssertNotNil(appState.selectedDocumentID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("tabs.json.corrupt").path))
    }

    /// Deleting an episode that never arrived must also discard the chapters
    /// staged for it, or they would be applied to a resurrected record later.
    func testRemoteEpisodeDeletionDiscardsStagedChapters() {
        let episodeID = UUID()
        let appState = AppState(restoreSessions: false)
        defer { appState.documents.forEach { $0.clearWorkingDirectory() } }
        appState.applyRemoteChapter(Chapter(startTime: 0, title: "Orphan"), episodeID: episodeID)
        appState.applyRemoteEpisodeDeletion(id: episodeID)
        XCTAssertTrue(appState.pendingRemoteChapters.chapters(for: episodeID).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: AppState.workingCopyRoot.appendingPathComponent(episodeID.uuidString).path))
    }

    /// Audio and metadata are separate records, so the MP3 can arrive first.
    /// The CKAsset's temp file is not ours to keep, so it is staged into the
    /// working directory the episode will use rather than held as a URL.
    func testAudioArrivingBeforeItsEpisodeIsStagedAndAdopted() throws {
        let appState = AppState(restoreSessions: false)
        let episodeID = UUID()
        defer {
            appState.documents.forEach { $0.clearWorkingDirectory() }
            try? FileManager.default.removeItem(
                at: AppState.workingCopyRoot.appendingPathComponent(episodeID.uuidString)
            )
        }

        let asset = FileManager.default.temporaryDirectory
            .appendingPathComponent("early-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }

        appState.applyRemoteEpisodeAudio(episodeID: episodeID, fileURL: asset, revision: 0)
        XCTAssertNil(appState.documents.first { $0.id == episodeID })

        appState.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Late Episode", showName: nil,
            showID: nil, originalFileName: "late", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        let doc = try XCTUnwrap(appState.documents.first { $0.id == episodeID })
        XCTAssertFalse(doc.isAwaitingRemoteAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: doc.workingMP3URL.path))
    }

    /// The revision that came with audio staged ahead of its Episode record
    /// must not be lost once a document exists to track `audioRevision`:
    /// otherwise a later legitimate replacement could be silently dropped by
    /// the `revision > audioRevision` guard in `applyRemoteAudio`.
    func testAudioRevisionStagedBeforeItsEpisodeSurvivesOntoTheDocument() throws {
        let appState = AppState(restoreSessions: false)
        let episodeID = UUID()
        defer {
            appState.documents.forEach { $0.clearWorkingDirectory() }
            try? FileManager.default.removeItem(
                at: AppState.workingCopyRoot.appendingPathComponent(episodeID.uuidString)
            )
        }

        let asset = FileManager.default.temporaryDirectory
            .appendingPathComponent("early-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }

        appState.applyRemoteEpisodeAudio(episodeID: episodeID, fileURL: asset, revision: 2)
        XCTAssertNil(appState.documents.first { $0.id == episodeID })

        appState.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Late Episode", showName: nil,
            showID: nil, originalFileName: "late", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        let doc = try XCTUnwrap(appState.documents.first { $0.id == episodeID })
        XCTAssertEqual(doc.audioRevision, 2)
    }

    /// The other order: the episode is already open as a placeholder when its
    /// audio record lands.
    func testAudioArrivingAfterItsEpisodeUnblocksTheDocument() throws {
        let appState = AppState(restoreSessions: false)
        let episodeID = UUID()
        defer { appState.documents.forEach { $0.clearWorkingDirectory() } }

        appState.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Waiting", showName: nil,
            showID: nil, originalFileName: "waiting", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))
        let doc = try XCTUnwrap(appState.documents.first { $0.id == episodeID })
        XCTAssertTrue(doc.isAwaitingRemoteAudio)

        let asset = FileManager.default.temporaryDirectory
            .appendingPathComponent("later-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }

        appState.applyRemoteEpisodeAudio(episodeID: episodeID, fileURL: asset, revision: 0)

        XCTAssertFalse(doc.isAwaitingRemoteAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: doc.workingMP3URL.path))
    }

    func testBufferedChapterDeletedBeforeItsEpisodeArrives() {
        let appState = AppState(restoreSessions: false)
        let episodeID = UUID()
        defer { appState.documents.forEach { $0.clearWorkingDirectory() } }

        let chapter = Chapter(startTime: 30, title: "Doomed")
        appState.applyRemoteChapter(chapter, episodeID: episodeID)
        appState.applyRemoteChapterDeletion(id: chapter.id)

        appState.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Late Episode", showName: nil,
            showID: nil, originalFileName: "late", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        let doc = appState.documents.first { $0.id == episodeID }
        XCTAssertEqual(doc?.episode?.chapters.count, 0)
    }
}
