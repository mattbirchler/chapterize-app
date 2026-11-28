//
//  DocumentStateTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 3/29/26.
//

import XCTest
@testable import Chapterize

@MainActor
final class DocumentStateTests: XCTestCase {

    func testInitCreatesUniqueIDAndWorkingDirectory() {
        let doc = DocumentState()
        XCTAssertNotNil(doc.id)
        XCTAssertNil(doc.episode)
        XCTAssertNil(doc.originalFileName)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertFalse(doc.isLoading)
        XCTAssertFalse(doc.isConverting)
        XCTAssertEqual(doc.conversionProgress, 0)
        XCTAssertFalse(doc.isExporting)
        XCTAssertEqual(doc.savedPlaybackPosition, 0)
        XCTAssertTrue(doc.workingDirectory.lastPathComponent == doc.id.uuidString)
    }

    func testInitWithExistingID() {
        let existingID = UUID()
        let doc = DocumentState(id: existingID)
        XCTAssertEqual(doc.id, existingID)
        XCTAssertTrue(doc.workingDirectory.lastPathComponent == existingID.uuidString)
    }

    func testHasEpisode() {
        let doc = DocumentState()
        XCTAssertFalse(doc.hasEpisode)
        doc.episode = Episode(title: "Test", duration: 120, chapters: [])
        XCTAssertTrue(doc.hasEpisode)
    }

    func testDisplayName() {
        let doc = DocumentState()
        XCTAssertEqual(doc.displayName, "Untitled")
        doc.originalFileName = "Episode 42.mp3"
        XCTAssertEqual(doc.displayName, "Episode 42.mp3")
    }

    func testAddChapter() {
        let doc = DocumentState()
        doc.episode = Episode(title: "Test", duration: 600, chapters: [])
        doc.addChapter(startTime: 0, title: "Intro")
        XCTAssertEqual(doc.episode?.chapters.count, 1)
        XCTAssertEqual(doc.episode?.chapters.first?.title, "Intro")
        XCTAssertEqual(doc.episode?.chapters.first?.startTime, 0)
        XCTAssertTrue(doc.hasUnsavedChanges)
    }

    func testDeleteChapter() {
        let chapter = Chapter(startTime: 0, title: "Intro")
        let doc = DocumentState()
        doc.episode = Episode(title: "Test", duration: 600, chapters: [chapter])
        doc.deleteChapter(chapter)
        XCTAssertEqual(doc.episode?.chapters.count, 0)
        XCTAssertTrue(doc.hasUnsavedChanges)
    }

    func testUpdateChapter() {
        let chapter = Chapter(startTime: 0, title: "Intro")
        let doc = DocumentState()
        doc.episode = Episode(title: "Test", duration: 600, chapters: [chapter])
        var updated = chapter
        updated.title = "New Intro"
        doc.updateChapter(updated)
        XCTAssertEqual(doc.episode?.chapters.first?.title, "New Intro")
        XCTAssertTrue(doc.hasUnsavedChanges)
    }

    func testUpdateEpisodeTitle() {
        let doc = DocumentState()
        doc.episode = Episode(title: "Old Title", duration: 600, chapters: [])
        doc.updateEpisodeTitle("New Title")
        XCTAssertEqual(doc.episode?.title, "New Title")
        XCTAssertTrue(doc.hasUnsavedChanges)
    }

    /// The edited episode title must survive a relaunch. Previously session.json
    /// only stored originalFileName, so restoreSession reset the title to the
    /// imported file's name.
    func testSaveSessionPersistsEditedTitleSeparatelyFromFileName() throws {
        let doc = DocumentState()
        defer { try? FileManager.default.removeItem(at: doc.workingDirectory) }

        doc.originalFileName = "original-file.mp3"
        doc.episode = Episode(title: "original-file.mp3", duration: 600, chapters: [])
        doc.updateEpisodeTitle("My Real Episode Title")

        let sessionURL = doc.workingDirectory.appendingPathComponent("session.json")
        let data = try Data(contentsOf: sessionURL)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual(json?["episodeTitle"] as? String, "My Real Episode Title")
        XCTAssertEqual(json?["originalFileName"] as? String, "original-file.mp3")
    }

    func testChaptersStaySorted() {
        let doc = DocumentState()
        doc.episode = Episode(title: "Test", duration: 600, chapters: [])
        doc.addChapter(startTime: 120, title: "Second")
        doc.addChapter(startTime: 0, title: "First")
        doc.addChapter(startTime: 60, title: "Middle")
        let titles = doc.episode?.chapters.map(\.title)
        XCTAssertEqual(titles, ["First", "Middle", "Second"])
    }

    @MainActor
    func testArtworkTintTracksEpisodeArtwork() async throws {
        let doc = DocumentState()

        doc.episode = Episode(title: "No Art")
        XCTAssertNil(doc.artworkTint)

        var withArt = doc.episode!
        withArt.artwork = TestImages.solidPNG(red: 0.1, green: 0.3, blue: 0.9)
        doc.episode = withArt
        // The tint computes off the main actor; poll briefly for it to land.
        for _ in 0..<200 where doc.artworkTint == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(doc.artworkTint)

        var artRemoved = doc.episode!
        artRemoved.artwork = nil
        doc.episode = artRemoved
        XCTAssertNil(doc.artworkTint)
    }

    @MainActor
    func testTitleEditKeepsArtworkTint() async throws {
        let doc = DocumentState()
        var ep = Episode(title: "Before")
        ep.artwork = TestImages.solidPNG(red: 0.9, green: 0.2, blue: 0.1)
        doc.episode = ep
        for _ in 0..<200 where doc.artworkTint == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let tintBefore = doc.artworkTint
        XCTAssertNotNil(tintBefore)

        var renamed = doc.episode!
        renamed.title = "After"
        doc.episode = renamed
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(doc.artworkTint, tintBefore)
    }

    func testSessionRoundTripSurvivesStoreRewrite() throws {
        // Write a legacy v1 session by hand into a fresh document directory,
        // then confirm restoreSession still surfaces title, chapters, and position.
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let v1JSON = """
        {"originalFileName": "legacy", "chapters": [{"id": "\(UUID().uuidString)",
         "startTime": 5, "title": "One"}], "hasUnsavedChanges": true,
         "playbackPosition": 60.0, "episodeTitle": "Legacy Title"}
        """
        try Data(v1JSON.utf8).write(to: doc.workingDirectory.appendingPathComponent("session.json"))
        // restoreSession requires current.mp3 to exist; give it a stub so the
        // guard passes. ID3 read of a stub fails, which is the restore-failure
        // path, so instead only assert the store-level read here:
        let store = DocumentSessionStore(directory: doc.workingDirectory)
        let snapshot = store.load()
        XCTAssertEqual(snapshot?.episodeTitle, "Legacy Title")
        XCTAssertEqual(snapshot?.chapters.count, 1)
        XCTAssertEqual(store.loadPlaybackPosition()?.position, 60.0)
    }

    /// A crash mid-write (or any other corruption) can leave session.json
    /// present but undecodable. This used to "self-heal" by deleting the whole
    /// working directory, audio included. Now the audio is kept, the document
    /// is rebuilt from the file's own tag, the unreadable files are set aside
    /// in a Recovery folder, and the user is told.
    func testRestoreSessionRecoversAudioWhenSessionJSONIsCorrupt() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let workingDirectory = doc.workingDirectory
        let fm = FileManager.default

        let demo = try XCTUnwrap(Bundle.main.url(forResource: "DemoEpisode-rebooted", withExtension: "mp3"))
        try fm.copyItem(at: demo, to: doc.workingMP3URL)
        let audioBytes = try Data(contentsOf: doc.workingMP3URL)
        try Data("{ this is not valid json".utf8).write(
            to: workingDirectory.appendingPathComponent("session.json")
        )
        let images = workingDirectory.appendingPathComponent("chapter-images")
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: images.appendingPathComponent("orphan.img"))
        let artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 1, 2])
        try artwork.write(to: workingDirectory.appendingPathComponent("artwork.img"))
        try Data(#"[{"id":"\#(UUID().uuidString)","startTime":0,"endTime":1,"text":"hi"}]"#.utf8)
            .write(to: workingDirectory.appendingPathComponent("subtitles.json"))

        doc.restoreSession()

        // Audio untouched, document rebuilt around it.
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), audioBytes)
        XCTAssertNotNil(doc.episode)
        XCTAssertEqual(doc.episode?.sourceURL, doc.workingMP3URL)
        XCTAssertEqual(doc.episode?.artwork, artwork, "artwork.img is unambiguous and should survive")
        XCTAssertEqual(doc.generatedSubtitles.count, 1)
        XCTAssertTrue(doc.hasUnsavedChanges)
        XCTAssertEqual(doc.errorMessage, DocumentState.recoveredSessionMessage)

        // The unreadable files were moved, not deleted, and a fresh session
        // was written so the next launch is ordinary.
        let recovery = try XCTUnwrap(try fm.contentsOfDirectory(atPath: workingDirectory.path)
            .first { $0.hasPrefix("Recovery-") })
        let recoveryDir = workingDirectory.appendingPathComponent(recovery)
        XCTAssertTrue(fm.fileExists(atPath: recoveryDir.appendingPathComponent("session.json").path))
        XCTAssertTrue(fm.fileExists(atPath: recoveryDir.appendingPathComponent("chapter-images/orphan.img").path))
        XCTAssertNotNil(DocumentSessionStore(directory: workingDirectory).load())
    }

    /// An interrupted conversion or import leaves its partial output under the
    /// staging name, never as current.mp3, and the next launch clears it.
    func testRestoreSessionDiscardsStagedPartialAudio() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 10)
        doc.saveSession()
        try Data("partial".utf8).write(to: doc.stagingAudioURL)

        doc.restoreSession()

        XCTAssertFalse(FileManager.default.fileExists(atPath: doc.stagingAudioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: doc.workingMP3URL.path))
    }

    /// The session store never promises an image it did not manage to write.
    func testSessionStoreRecordsHasImageOnlyWhenBytesReachedDisk() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let art = Data([9, 9, 9])
        doc.episode = Episode(title: "T", duration: 10, chapters: [Chapter(startTime: 0, title: "A", imageData: art)])
        doc.saveSession()
        let restored = DocumentSessionStore(directory: doc.workingDirectory).load()
        XCTAssertEqual(restored?.chapters.first?.imageData, art)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: doc.workingDirectory.appendingPathComponent("chapter-images").path))
    }

    // MARK: - Sync

    @MainActor
    final class EpisodeSyncSpy: EpisodeSyncNotifying {
        var episodeChanges: [UUID] = []
        /// Changed-key set per episodeChanged call; nil means "whole record".
        var episodeChangedKeys: [Set<String>?] = []
        var chapterChanges: [UUID] = []
        var chapterDeletes: [UUID] = []
        var positionPushes: [(UUID, Bool)] = []
        var audioReplacements: [UUID] = []
        func episodeChanged(_ id: UUID, keys: Set<String>?) {
            episodeChanges.append(id)
            episodeChangedKeys.append(keys)
        }
        func chapterChanged(_ id: UUID) { chapterChanges.append(id) }
        func chapterDeleted(_ id: UUID) { chapterDeletes.append(id) }
        func playbackPositionChanged(episodeID: UUID, force: Bool) { positionPushes.append((episodeID, force)) }
        func episodeAudioReplaced(_ id: UUID) { audioReplacements.append(id) }
    }

    func testChapterMutationsNotifySync() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.addChapter(startTime: 10, title: "One")
        XCTAssertEqual(spy.chapterChanges.count, 1)

        var chapter = doc.episode!.chapters[0]
        chapter.title = "One edited"
        doc.updateChapter(chapter)
        XCTAssertEqual(spy.chapterChanges.count, 2)

        doc.deleteChapter(chapter)
        XCTAssertEqual(spy.chapterDeletes, [chapter.id])
    }

    /// Swipe-to-delete removes by offset, so the IDs have to be captured before
    /// the removal or there is nothing left to tell the cloud about.
    func testDeleteChaptersAtOffsetsNotifiesDeletedIDs() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 600)
        doc.addChapter(startTime: 10, title: "One")
        doc.addChapter(startTime: 20, title: "Two")
        doc.addChapter(startTime: 30, title: "Three")
        let ids = doc.episode!.chapters.map(\.id)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.deleteChapters(at: IndexSet([0, 2]))

        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["Two"])
        XCTAssertEqual(Set(spy.chapterDeletes), Set([ids[0], ids[2]]))
    }

    func testMetadataEditsNotifyEpisodeChanged() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.updateEpisodeTitle("New Title")
        doc.setEpisodeArtwork(Data([1]))
        XCTAssertEqual(spy.episodeChanges.count, 2)
    }

    /// Each edit must name exactly the fields it touched. A title edit that
    /// claimed the whole record would upload `subtitles = nil` from a device
    /// with no transcript and delete another device's transcript everywhere.
    func testMetadataEditsReportOnlyTheFieldsTheyTouched() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.updateEpisodeTitle("New Title")
        doc.updateShowName("A Show")
        doc.setEpisodeArtwork(Data([1]))
        doc.setSubtitles([Subtitle(startTime: 0, endTime: 1, text: "hi")])

        XCTAssertEqual(spy.episodeChangedKeys, [
            ["episodeTitle"], ["showName"], ["artwork"], ["subtitles"]
        ])
    }

    /// Transcript removal is the one case that has to send `subtitles` as nil,
    /// and it still must not claim any other field.
    func testResetTranscriptionReportsOnlySubtitles() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        doc.setSubtitles([Subtitle(startTime: 0, endTime: 1, text: "hi")])
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.resetTranscription()

        XCTAssertEqual(spy.episodeChangedKeys, [["subtitles"]])
    }

    /// The Mac editor undoes by putting the previous list back. Only the
    /// chapters that actually differ may reach sync, or one undo would
    /// re-upload every chapter in the episode.
    func testReplaceChaptersNotifiesOnlyWhatChanged() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 600)
        doc.addChapter(startTime: 10, title: "One")
        doc.addChapter(startTime: 20, title: "Two")
        doc.addChapter(startTime: 30, title: "Three")
        let before = doc.episode!.chapters
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        var edited = before
        edited[1].title = "Two edited"
        edited.remove(at: 2)
        let added = Chapter(startTime: 5, title: "Zero")
        edited.append(added)
        doc.replaceChapters(edited)

        XCTAssertEqual(doc.episode!.chapters.map(\.title), ["Zero", "One", "Two edited"], "kept sorted")
        XCTAssertEqual(spy.chapterDeletes, [before[2].id])
        XCTAssertEqual(Set(spy.chapterChanges), [before[1].id, added.id])
        XCTAssertTrue(doc.hasUnsavedChanges)

        // Undo: restoring the old list touches exactly the same three records.
        spy.chapterChanges = []
        spy.chapterDeletes = []
        doc.replaceChapters(before)
        XCTAssertEqual(doc.episode!.chapters, before)
        XCTAssertEqual(spy.chapterDeletes, [added.id])
        XCTAssertEqual(Set(spy.chapterChanges), [before[1].id, before[2].id])
    }

    func testReplaceChaptersWithSameListDoesNothing() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 600)
        doc.addChapter(startTime: 10, title: "One")
        doc.hasUnsavedChanges = false
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.replaceChapters(doc.episode!.chapters)
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertTrue(spy.chapterChanges.isEmpty)
    }

    /// Saving after a title edit must not lose chapter art, now that unchanged
    /// image files are skipped instead of rewritten.
    func testSessionSaveKeepsArtWhenImageWriteIsSkipped() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let art = Data([1, 2, 3, 4])
        doc.episode = Episode(title: "T", artwork: Data([7, 7]), duration: 10,
                              chapters: [Chapter(startTime: 0, title: "A", imageData: art)])
        doc.saveSession()
        doc.updateEpisodeTitle("T2")
        let restored = DocumentSessionStore(directory: doc.workingDirectory).load()
        XCTAssertEqual(restored?.chapters.first?.imageData, art)
        XCTAssertEqual(restored?.artwork, Data([7, 7]))
    }

    func testTextImportNotifiesReplacedChapters() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 3600)
        doc.addChapter(startTime: 5, title: "Old")
        let oldChapterID = doc.episode!.chapters[0].id
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.importChaptersFromText("0:10 First\n0:20 Second")
        // Replacement = old chapters deleted, new ones created.
        XCTAssertEqual(spy.chapterDeletes, [oldChapterID])
        XCTAssertEqual(spy.chapterChanges.count, 2)
    }

    func testApplyRemoteChapterUpsertsWithoutNotifying() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        let remote = Chapter(startTime: 50, title: "From iPhone")
        doc.applyRemoteChapter(remote)
        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["From iPhone"])
        XCTAssertTrue(spy.chapterChanges.isEmpty)

        var edited = remote
        edited.title = "From iPhone v2"
        doc.applyRemoteChapter(edited)
        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["From iPhone v2"])

        doc.applyRemoteChapterDeletion(id: remote.id)
        XCTAssertEqual(doc.episode?.chapters.count, 0)
        XCTAssertTrue(spy.chapterDeletes.isEmpty)
    }

    /// A row that commits a title from a render-time copy of the chapter used
    /// to hand the whole struct back, erasing an image that was set after the
    /// copy was taken. Editing by id touches only the field being changed.
    func testUpdateChapterByIDKeepsFieldsTheEditDidNotTouch() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let chapter = Chapter(startTime: 10, title: "Before", linkURL: URL(string: "https://a.b"))
        doc.episode = Episode(title: "T", duration: 100, chapters: [chapter])
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        // A stale copy: the row was built before the image landed.
        let staleCopy = chapter
        let art = Data([0xFF, 0xD8, 0xFF, 7])
        doc.setChapterImage(chapter, imageData: art)

        doc.updateChapter(id: staleCopy.id) { $0.title = "After" }

        let stored = doc.episode!.chapters[0]
        XCTAssertEqual(stored.title, "After")
        XCTAssertEqual(stored.imageData, art, "the image set after the copy was taken must survive a title edit")
        XCTAssertEqual(stored.linkURL?.absoluteString, "https://a.b")
        XCTAssertEqual(spy.chapterChanges.count, 2)

        // A no-op edit changes nothing and notifies nobody.
        doc.hasUnsavedChanges = false
        doc.updateChapter(id: staleCopy.id) { $0.title = "After" }
        XCTAssertFalse(doc.hasUnsavedChanges)
        XCTAssertEqual(spy.chapterChanges.count, 2)

        // Time edits keep the list sorted.
        doc.addChapter(startTime: 5, title: "Earlier")
        doc.updateChapter(id: staleCopy.id) { $0.startTime = 1 }
        XCTAssertEqual(doc.episode?.chapters.map(\.title), ["After", "Earlier"])

        // Unknown ids are ignored.
        doc.updateChapter(id: UUID()) { $0.title = "Ghost" }
        XCTAssertEqual(doc.episode?.chapters.count, 2)
    }

    /// Every chapter upload is a full record, so a device that lacks the image
    /// (failed asset download, text import, stale copy) would clear it on the
    /// server and every other device would then wipe its own copy on fetch. A
    /// fetched chapter with no image must never erase a local one.
    func testApplyRemoteChapterKeepsLocalImageWhenRemoteHasNone() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)

        let art = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let local = Chapter(startTime: 10, title: "Art", imageData: art)
        doc.applyRemoteChapter(local)
        XCTAssertEqual(doc.episode?.chapters.first?.imageData, art)

        var strippedRename = local
        strippedRename.imageData = nil
        strippedRename.title = "Art (renamed elsewhere)"
        doc.applyRemoteChapter(strippedRename)
        XCTAssertEqual(doc.episode?.chapters.first?.title, "Art (renamed elsewhere)")
        XCTAssertEqual(doc.episode?.chapters.first?.imageData, art, "a nil remote image must not erase the local one")

        // The session on disk keeps the image too, so a relaunch agrees.
        let restored = DocumentSessionStore(directory: doc.workingDirectory).load()
        XCTAssertEqual(restored?.chapters.first?.imageData, art)

        // A remote image that is present still wins.
        let newArt = Data([0x89, 0x50, 0x4E, 0x47, 9])
        var replaced = strippedRename
        replaced.imageData = newArt
        doc.applyRemoteChapter(replaced)
        XCTAssertEqual(doc.episode?.chapters.first?.imageData, newArt)
    }

    /// A remote episode with no audio asset yet becomes a placeholder document
    /// that gates playback and export until the file lands.
    func testApplyRemoteEpisodeWithoutAudioIsPlaceholder() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: doc.id,
            episodeTitle: "Remote Episode",
            showName: "Remote Show",
            showID: nil,
            originalFileName: "remote-file",
            createdAt: Date(),
            playbackPosition: 42,
            positionModifiedAt: Date(),
            artwork: nil,
            audioFileURL: nil,
            subtitlesFileURL: nil
        ))

        XCTAssertEqual(doc.episode?.title, "Remote Episode")
        XCTAssertEqual(doc.episode?.showName, "Remote Show")
        XCTAssertEqual(doc.originalFileName, "remote-file")
        XCTAssertTrue(doc.isAwaitingRemoteAudio)
        XCTAssertEqual(doc.savedPlaybackPosition, 42)
        XCTAssertTrue(spy.episodeChanges.isEmpty)
        XCTAssertTrue(spy.positionPushes.isEmpty)
    }

    /// The MP3 travels on its own record, so it lands separately from the
    /// metadata placeholder and has to unblock it when it does.
    func testApplyRemoteAudioCompletesThePlaceholder() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: doc.id, episodeTitle: "Remote Episode", showName: nil,
            showID: nil, originalFileName: "remote", createdAt: Date(),
            playbackPosition: 0, positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))
        XCTAssertTrue(doc.isAwaitingRemoteAudio)

        let asset = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }

        doc.applyRemoteAudio(fileURL: asset, revision: 0)

        XCTAssertFalse(doc.isAwaitingRemoteAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: doc.workingMP3URL.path))
        XCTAssertEqual(doc.episode?.sourceURL, doc.workingMP3URL)
        // Applying a fetched change must never echo back as an upload.
        XCTAssertTrue(spy.episodeChanges.isEmpty)

        // The placeholder flag is persisted, so a relaunch does not go back to
        // waiting for audio that has already arrived.
        let session = DocumentSessionStore(directory: doc.workingDirectory).load()
        XCTAssertEqual(session?.awaitingRemoteAudio, false)
    }

    /// A record with a newer audioRevision means the file was enhanced on
    /// another device; that replacement should overwrite what is here. A
    /// record at the same revision is a no-op so a fetch echo never clobbers
    /// a file that is already current.
    func testRemoteAudioWithNewerRevisionReplacesLocalFile() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        try Data("OLD".utf8).write(to: doc.workingMP3URL)
        doc.audioRevision = 1

        let incoming = FileManager.default.temporaryDirectory
            .appendingPathComponent("incoming-\(UUID().uuidString).mp3")
        try Data("NEW".utf8).write(to: incoming)
        defer { try? FileManager.default.removeItem(at: incoming) }

        // Same revision: ignored.
        doc.applyRemoteAudio(fileURL: incoming, revision: 1)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), Data("OLD".utf8))

        // Newer revision: replaces and records the revision.
        doc.applyRemoteAudio(fileURL: incoming, revision: 2)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), Data("NEW".utf8))
        XCTAssertEqual(doc.audioRevision, 2)
    }

    /// An older remote position must not clobber a newer local one.
    func testApplyRemoteEpisodeKeepsNewerLocalPosition() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        doc.savePlaybackPosition(90)

        doc.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: doc.id,
            episodeTitle: "T",
            showName: nil,
            showID: nil,
            originalFileName: "T",
            createdAt: Date(),
            playbackPosition: 5,
            positionModifiedAt: Date(timeIntervalSince1970: 0),
            artwork: nil,
            audioFileURL: nil,
            subtitlesFileURL: nil
        ))

        XCTAssertEqual(doc.savedPlaybackPosition, 90)
    }

    /// An audio-less placeholder is only recorded in session.json, and the
    /// cloud never redelivers an unchanged record, so restoreSession has to
    /// bring it back rather than leaving an empty tab to be swept away.
    func testPlaceholderSurvivesRestoreSession() {
        let episodeID = UUID()
        let doc = DocumentState(id: episodeID)
        defer { doc.clearWorkingDirectory() }

        doc.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: episodeID,
            episodeTitle: "Awaiting Audio",
            showName: "Remote Show",
            showID: nil,
            originalFileName: "awaiting",
            createdAt: Date(),
            playbackPosition: 30,
            positionModifiedAt: Date(),
            artwork: nil,
            audioFileURL: nil,
            subtitlesFileURL: nil
        ))
        doc.applyRemoteChapter(Chapter(startTime: 5, title: "From iPhone"))
        XCTAssertTrue(doc.isAwaitingRemoteAudio)

        // Relaunch: a fresh DocumentState over the same working directory.
        let restored = DocumentState(id: episodeID)
        restored.restoreSession()

        XCTAssertTrue(restored.hasEpisode)
        XCTAssertEqual(restored.episode?.title, "Awaiting Audio")
        XCTAssertEqual(restored.episode?.showName, "Remote Show")
        XCTAssertEqual(restored.episode?.chapters.map(\.title), ["From iPhone"])
        XCTAssertEqual(restored.originalFileName, "awaiting")
        XCTAssertTrue(restored.isAwaitingRemoteAudio)
        XCTAssertEqual(restored.savedPlaybackPosition, 30)
    }

    /// A transcript deleted on another device has to disappear here too, or
    /// this device keeps re-uploading it.
    func testApplyRemoteEpisodeRemovesDeletedTranscript() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.setSubtitles([Subtitle(startTime: 0, endTime: 1, text: "hello")])
        doc.syncNotifier = spy
        let subtitlesURL = doc.workingDirectory.appendingPathComponent("subtitles.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: subtitlesURL.path))

        doc.applyRemoteEpisode(EpisodeSyncSnapshot(
            episodeID: doc.id, episodeTitle: "T", showName: nil, showID: nil,
            originalFileName: "T", createdAt: Date(), playbackPosition: 0,
            positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ))

        XCTAssertTrue(doc.generatedSubtitles.isEmpty)
        XCTAssertEqual(doc.transcriptionState, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: subtitlesURL.path))
        XCTAssertTrue(spy.episodeChanges.isEmpty)
    }

    func testSavePlaybackPositionNotifiesThrottleAware() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.episode = Episode(title: "T", duration: 100)
        let spy = EpisodeSyncSpy()
        doc.syncNotifier = spy

        doc.savePlaybackPosition(10)
        XCTAssertEqual(spy.positionPushes.count, 1)
        XCTAssertFalse(spy.positionPushes[0].1)   // periodic saves are not forced

        doc.pushPlaybackPositionNow()
        XCTAssertTrue(spy.positionPushes.last?.1 == true)   // pause/background forces
    }

    /// syncSnapshot is what the uploader serializes; without audio on disk it
    /// must report no asset rather than a URL to a missing file.
    func testSyncSnapshotReflectsLocalState() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        XCTAssertNil(doc.syncSnapshot())

        doc.episode = Episode(title: "T", duration: 100)
        doc.originalFileName = "file-name"
        doc.savePlaybackPosition(12)

        let snapshot = doc.syncSnapshot()
        XCTAssertEqual(snapshot?.episodeID, doc.id)
        XCTAssertEqual(snapshot?.episodeTitle, "T")
        XCTAssertEqual(snapshot?.originalFileName, "file-name")
        XCTAssertEqual(snapshot?.playbackPosition, 12)
        XCTAssertNil(snapshot?.audioFileURL)
        XCTAssertNil(snapshot?.subtitlesFileURL)
    }

    // MARK: - Audio Enhancement Hardening

    /// `cancelEnhancement` must be safe to call whether or not anything is
    /// actually running (every teardown call site calls it unconditionally).
    func testCancelEnhancementIsSafeWhenNothingIsRunning() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        XCTAssertFalse(doc.isEnhancing)
        doc.cancelEnhancement()
        XCTAssertFalse(doc.isEnhancing)
    }

    /// The state-reset half of cancelEnhancement (task cancel is exercised by
    /// the ffmpeg-backed test below): a stuck `isEnhancing = true` would leave
    /// export/enhance menu items disabled forever after a teardown.
    func testCancelEnhancementResetsIsEnhancingFlag() {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        doc.isEnhancing = true
        doc.cancelEnhancement()
        XCTAssertFalse(doc.isEnhancing)
    }

    /// A local audio swap (revert, or a remote replacement landing) has to
    /// wake up any editor showing this document so it reloads the player;
    /// nothing else does, since the file's URL does not change across a swap.
    func testApplyRemoteAudioPostsAudioFileWasReplacedNotification() throws {
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }
        try Data("OLD".utf8).write(to: doc.workingMP3URL)
        doc.episode = Episode(title: "T", duration: 100)
        doc.audioRevision = 1

        let incoming = FileManager.default.temporaryDirectory
            .appendingPathComponent("incoming-\(UUID().uuidString).mp3")
        try Data("NEW".utf8).write(to: incoming)
        defer { try? FileManager.default.removeItem(at: incoming) }

        var receivedIDs: [UUID] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .audioFileWasReplaced, object: nil, queue: nil
        ) { note in
            if let id = note.object as? UUID { receivedIDs.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Same revision: no swap, so no notification.
        doc.applyRemoteAudio(fileURL: incoming, revision: 1)
        XCTAssertTrue(receivedIDs.isEmpty)

        // Newer revision: swaps the file and must announce it.
        doc.applyRemoteAudio(fileURL: incoming, revision: 2)
        XCTAssertEqual(receivedIDs, [doc.id])
    }

#if os(macOS)
    /// Simulates the teardown race directly: a document is closed (or its
    /// remote deletion arrives) while `enhanceAudio` is mid-run. Cancelling
    /// must stop the run, leave current.mp3 untouched (never adopted), clean
    /// up the private snapshot, and must NOT surface a scary error message
    /// (CancellationError is expected housekeeping, not a user-facing
    /// failure).
    func testCancelEnhancementDuringRunSkipsErrorAndLeavesAudioUntouched() async throws {
        guard AudioEnhancementService.isAvailable else { throw XCTSkip("ffmpeg not installed") }
        let doc = DocumentState()
        defer { doc.clearWorkingDirectory() }

        // A short but real MP3 so the pipeline has something to probe/measure.
        let ffmpeg = Process()
        let brewPath = "/opt/homebrew/bin/ffmpeg"
        ffmpeg.executableURL = URL(fileURLWithPath:
            FileManager.default.fileExists(atPath: brewPath) ? brewPath : "/usr/local/bin/ffmpeg")
        ffmpeg.arguments = ["-hide_banner", "-nostdin", "-y",
                            "-f", "lavfi", "-i", "sine=frequency=220:duration=4",
                            "-af", "volume=0.05", "-ar", "44100",
                            "-c:a", "libmp3lame", "-b:a", "128k", doc.workingMP3URL.path]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        XCTAssertEqual(ffmpeg.terminationStatus, 0)
        let originalAudio = try Data(contentsOf: doc.workingMP3URL)

        doc.episode = Episode(title: "T", duration: 4, sourceURL: doc.workingMP3URL)

        doc.enhanceAudio()
        XCTAssertTrue(doc.isEnhancing)

        // Mirror what closeDocument / applyRemoteEpisodeDeletion do: cancel
        // before the working directory would otherwise be torn down.
        doc.cancelEnhancement()
        XCTAssertFalse(doc.isEnhancing)

        // Give the cancelled Task's defers a moment to run.
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertNil(doc.errorMessage, "cancellation must not surface a user-facing error")
        let snapshotURL = doc.workingDirectory.appendingPathComponent("enhance-input.mp3")
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path),
                        "the private snapshot must be cleaned up")
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), originalAudio,
                        "a cancelled run must never be adopted")
        XCTAssertFalse(doc.canRevertEnhancement,
                        "no backup should exist: adoptReplacementAudio never ran")
    }
#endif
}
