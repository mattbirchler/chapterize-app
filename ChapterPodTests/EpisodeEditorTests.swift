//
//  EpisodeEditorTests.swift
//  ChapterPodTests
//
//  The undo editor every front end shares. The cases that matter most are the
//  ones where the chapter list changed underneath it: a chapter synced in from
//  another device, one added by Siri, an AI run that finished off screen.
//

import XCTest
@testable import Chapterize

@MainActor
final class EpisodeEditorTests: XCTestCase {

    private var doc: DocumentState!
    private var editor: EpisodeEditor!
    private var spy: DocumentStateTests.EpisodeSyncSpy!

    override func setUp() async throws {
        doc = DocumentState()
        doc.episode = Episode(title: "T", duration: 600)
        doc.addChapter(startTime: 10, title: "One")
        doc.addChapter(startTime: 20, title: "Two")
        doc.addChapter(startTime: 30, title: "Three")
        editor = EpisodeEditor(document: doc)
        spy = DocumentStateTests.EpisodeSyncSpy()
        doc.syncNotifier = spy
    }

    override func tearDown() async throws {
        doc.clearWorkingDirectory()
    }

    /// The undo manager groups everything registered in one pass of the run
    /// loop into one step, as it does for one user action in the app.
    private func endEvent() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }

    private var titles: [String] { editor.chapters.map(\.title) }
    private func id(_ title: String) -> UUID { editor.chapters.first { $0.title == title }!.id }

    // MARK: - Plain undo and redo

    func testUndoAndRedoARename() {
        editor.setTitle(id("Two"), "Second")
        endEvent()
        XCTAssertEqual(titles, ["One", "Second", "Three"])

        editor.undoManager.undo()
        endEvent()
        XCTAssertEqual(titles, ["One", "Two", "Three"])
        XCTAssertTrue(editor.undoManager.canRedo)

        editor.undoManager.redo()
        XCTAssertEqual(titles, ["One", "Second", "Three"])
    }

    func testUndoADeleteBringsTheChapterBackWithItsID() {
        let two = id("Two")
        editor.deleteChapters([two])
        endEvent()
        XCTAssertEqual(titles, ["One", "Three"])

        editor.undoManager.undo()
        XCTAssertEqual(titles, ["One", "Two", "Three"])
        XCTAssertEqual(id("Two"), two)
    }

    func testUndoAnAddRemovesOnlyThatChapter() {
        editor.addChapter(at: 15, title: "New")
        endEvent()
        editor.undoManager.undo()
        XCTAssertEqual(titles, ["One", "Two", "Three"])
    }

    func testSeveralEditsInOneActionAreOneUndoStep() {
        let two = id("Two")
        editor.setTitle(two, "Second")
        editor.setStart(two, 25)
        endEvent()
        editor.undoManager.undo()
        XCTAssertEqual(editor.chapters.first { $0.id == two }?.title, "Two")
        XCTAssertEqual(editor.chapters.first { $0.id == two }?.startTime, 20)
        XCTAssertFalse(editor.undoManager.canUndo)
    }

    func testAnEditThatChangesNothingLeavesNoUndoStep() {
        XCTAssertFalse(editor.commit(editor.chapters, action: "Nothing"))
        editor.setTitle(id("Two"), "Two")
        XCTAssertFalse(editor.undoManager.canUndo)
    }

    // MARK: - The list changed underneath

    /// The bug this file exists for: undo used to put the whole old list
    /// back, which deleted anything that had arrived since, on every device.
    func testUndoKeepsChaptersThatSyncedInAfterTheEdit() {
        editor.setTitle(id("Two"), "Second")
        endEvent()

        let remote = Chapter(startTime: 40, title: "From the phone")
        doc.applyRemoteChapter(remote)
        spy.chapterDeletes = []
        spy.chapterChanges = []

        editor.undoManager.undo()

        XCTAssertEqual(titles, ["One", "Two", "Three", "From the phone"])
        XCTAssertTrue(spy.chapterDeletes.isEmpty, "undo must not delete another device's chapter")
        XCTAssertEqual(spy.chapterChanges, [id("Two")], "only the renamed chapter goes back to sync")
    }

    func testUndoKeepsAChapterAddedOutsideTheEditor() {
        editor.setTitle(id("One"), "First")
        endEvent()
        doc.addChapter(startTime: 50, title: "From Siri")

        editor.undoManager.undo()
        XCTAssertEqual(titles, ["One", "Two", "Three", "From Siri"])
    }

    func testUndoKeepsRemoteEditsToOtherChapters() {
        editor.deleteChapters([id("Three")])
        endEvent()

        var one = editor.chapters.first { $0.title == "One" }!
        one.title = "One, renamed elsewhere"
        doc.applyRemoteChapter(one)

        editor.undoManager.undo()
        XCTAssertEqual(titles, ["One, renamed elsewhere", "Two", "Three"])
    }

    func testUndoDoesNotResurrectAChapterDeletedElsewhere() {
        let two = id("Two")
        editor.setTitle(two, "Second")
        endEvent()
        doc.applyRemoteChapterDeletion(id: two)

        editor.undoManager.undo()
        XCTAssertEqual(titles, ["One", "Three"])
    }

    func testRedoAfterARemoteChangeKeepsIt() {
        editor.setTitle(id("Two"), "Second")
        endEvent()
        editor.undoManager.undo()
        endEvent()
        doc.applyRemoteChapter(Chapter(startTime: 40, title: "From the phone"))

        editor.undoManager.redo()
        XCTAssertEqual(titles, ["One", "Second", "Three", "From the phone"])
    }

    // MARK: - Replacing the whole list

    func testUndoATextImportRestoresTheOldList() {
        let before = editor.chapters
        editor.replaceAll([Chapter(startTime: 0, title: "Intro"), Chapter(startTime: 100, title: "Main")], action: "Import Chapters")
        endEvent()
        XCTAssertEqual(titles, ["Intro", "Main"])

        editor.undoManager.undo()
        XCTAssertEqual(editor.chapters, before)
    }

    func testRecordExternalReplacementMakesItUndoable() {
        let before = editor.chapters
        doc.replaceChapters([Chapter(startTime: 0, title: "Elsewhere")])
        editor.recordExternalReplacement(previous: before, action: "Import Chapters")
        endEvent()

        editor.undoManager.undo()
        XCTAssertEqual(editor.chapters, before)
    }

    // MARK: - AI chapters

    func testAIChaptersAreUndoableWhenTheEditorWasAlive() {
        let before = editor.chapters
        doc.magicChaptersState = .generating
        doc.applyGeneratedChapters([Chapter(startTime: 0, title: "Introduction"), Chapter(startTime: 200, title: "AI")])
        endEvent()
        XCTAssertEqual(titles, ["Introduction", "AI"])
        XCTAssertEqual(editor.undoManager.undoActionName, "Generate Chapters")

        editor.undoManager.undo()
        XCTAssertEqual(editor.chapters, before)
    }

    /// A run started from Shortcuts, or one that finished after the user left
    /// the screen: no editor was watching, and the old list must still be
    /// recoverable from the next editor that opens the episode.
    func testAIChaptersAreUndoableFromAnEditorCreatedAfterwards() {
        let other = DocumentState()
        defer { other.clearWorkingDirectory() }
        other.episode = Episode(title: "T", duration: 600)
        other.addChapter(startTime: 10, title: "Mine")
        let before = other.episode!.chapters

        other.magicChaptersState = .generating
        other.applyGeneratedChapters([Chapter(startTime: 0, title: "AI")])
        other.magicChaptersState = .idle

        let late = EpisodeEditor(document: other)
        XCTAssertTrue(late.undoManager.canUndo)
        late.undoManager.undo()
        XCTAssertEqual(late.chapters, before)
    }

    func testEditsAreRefusedWhileAIChaptersGenerate() {
        doc.magicChaptersState = .generating
        XCTAssertTrue(editor.isLocked)
        XCTAssertFalse(editor.commit([], action: "Delete Chapters"))
        XCTAssertEqual(titles, ["One", "Two", "Three"])
        XCTAssertFalse(editor.undoManager.canUndo)
    }

    // MARK: - Diffing

    func testChangesAndRevertingRoundTrip() {
        let a = Chapter(startTime: 1, title: "A")
        let b = Chapter(startTime: 2, title: "B")
        var b2 = b
        b2.title = "B2"
        let c = Chapter(startTime: 3, title: "C")

        let changes = EpisodeEditor.changes(from: [a, b], to: [b2, c])
        XCTAssertEqual(changes.count, 3)
        XCTAssertEqual(EpisodeEditor.reverting(changes, in: [b2, c]), [a, b])
    }
}
