//
//  DocumentSessionStoreTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@MainActor
struct DocumentSessionStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocSessionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func roundTripsSnapshotWithImages() {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        let chapterWithImage = Chapter(startTime: 30, title: "Intro", imageData: Data([9, 9, 9]))
        let chapterPlain = Chapter(startTime: 90, title: "Topic", linkURL: URL(string: "https://example.com"))
        let snapshot = DocumentSessionSnapshot(
            originalFileName: "ep42",
            episodeTitle: "Episode 42",
            showName: "A Better Computer",
            showID: UUID(),
            hasUnsavedChanges: true,
            chapters: [chapterWithImage, chapterPlain],
            artwork: Data([1, 2, 3, 4])
        )
        store.save(snapshot)

        let loaded = store.load()
        #expect(loaded?.episodeTitle == "Episode 42")
        #expect(loaded?.showName == "A Better Computer")
        #expect(loaded?.showID == snapshot.showID)
        #expect(loaded?.hasUnsavedChanges == true)
        #expect(loaded?.artwork == Data([1, 2, 3, 4]))
        #expect(loaded?.chapters.count == 2)
        #expect(loaded?.chapters[0].imageData == Data([9, 9, 9]))
        #expect(loaded?.chapters[1].linkURL?.absoluteString == "https://example.com")
    }

    @Test func sessionJSONContainsNoImageBytes() throws {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        let bigImage = Data(repeating: 7, count: 50_000)
        let snapshot = DocumentSessionSnapshot(
            originalFileName: "f", episodeTitle: "t", showName: nil, showID: nil,
            hasUnsavedChanges: false,
            chapters: [Chapter(startTime: 0, title: "c", imageData: bigImage)],
            artwork: bigImage
        )
        store.save(snapshot)
        let sessionData = try Data(contentsOf: dir.appendingPathComponent("session.json"))
        // The whole point: session.json stays tiny because images live in files.
        #expect(sessionData.count < 2_000)
    }

    @Test func positionSavesWithoutTouchingSession() throws {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        store.save(DocumentSessionSnapshot(
            originalFileName: "f", episodeTitle: "t", showName: nil, showID: nil,
            hasUnsavedChanges: false, chapters: [], artwork: nil
        ))
        let sessionURL = dir.appendingPathComponent("session.json")
        let before = try FileManager.default.attributesOfItem(atPath: sessionURL.path)[.modificationDate] as? Date

        store.savePlaybackPosition(123.5)
        let loaded = store.loadPlaybackPosition()
        #expect(loaded?.position == 123.5)
        #expect(loaded?.modifiedAt != nil)

        let after = try FileManager.default.attributesOfItem(atPath: sessionURL.path)[.modificationDate] as? Date
        #expect(before == after)
    }

    @Test func migratesLegacyV1Session() throws {
        let dir = makeTempDir()
        let artwork = Data([5, 5, 5])
        let chapterImage = Data([8, 8])
        let chapterID = UUID()
        // Hand-built v1 session.json exactly as the old SessionData encoded it.
        let v1JSON = """
        {"originalFileName": "old-file",
         "chapters": [{"id": "\(chapterID.uuidString)", "startTime": 12, "title": "Old",
                       "imageData": "\(chapterImage.base64EncodedString())"}],
         "hasUnsavedChanges": true,
         "playbackPosition": 45.5,
         "showName": "Cozy Zone",
         "artworkBase64": "\(artwork.base64EncodedString())",
         "episodeTitle": "Old Episode"}
        """
        try Data(v1JSON.utf8).write(to: dir.appendingPathComponent("session.json"))

        let store = DocumentSessionStore(directory: dir)
        let loaded = store.load()
        #expect(loaded?.episodeTitle == "Old Episode")
        #expect(loaded?.originalFileName == "old-file")
        #expect(loaded?.showName == "Cozy Zone")
        #expect(loaded?.artwork == artwork)
        #expect(loaded?.chapters.first?.imageData == chapterImage)
        #expect(loaded?.hasUnsavedChanges == true)
        // v1 playbackPosition carries over even though position.json does not exist yet.
        #expect(store.loadPlaybackPosition()?.position == 45.5)
    }

    @Test func loadReturnsNilWhenNoSession() {
        let store = DocumentSessionStore(directory: makeTempDir())
        #expect(store.load() == nil)
        #expect(store.loadPlaybackPosition() == nil)
    }

    @Test func audioRevisionSurvivesSessionRoundTrip() {
        let dir = makeTempDir()
        let store = DocumentSessionStore(directory: dir)
        var snapshot = DocumentSessionSnapshot(
            originalFileName: "ep", episodeTitle: "Ep", showName: nil, showID: nil,
            hasUnsavedChanges: false, chapters: [], artwork: nil
        )
        snapshot.audioRevision = 3
        store.save(snapshot)

        let loaded = store.load()
        #expect(loaded?.audioRevision == 3)
    }
}
