//
//  AppIntentsHelperTests.swift
//  ChapterPodTests
//
//  The pure pieces behind the App Intents: time resolution for Add Chapter,
//  chapter id round-tripping, and the show-notes text format.
//

import Testing
import Foundation
@testable import Chapterize

@Suite("App Intents helpers")
struct AppIntentsHelperTests {

    // MARK: IntentTimeResolver

    @Test("Blank time falls back to the playhead minus the chapter offset")
    func blankTimeUsesPlayhead() throws {
        let time = try IntentTimeResolver.startTime(from: nil, playhead: 125, chapterOffset: 2)
        #expect(time == 123)
        let whitespace = try IntentTimeResolver.startTime(from: "   ", playhead: 125, chapterOffset: 0)
        #expect(whitespace == 125)
    }

    @Test("Playhead offset never goes below zero and no playhead means 0:00")
    func playheadClampsAtZero() throws {
        #expect(try IntentTimeResolver.startTime(from: nil, playhead: 1, chapterOffset: 3) == 0)
        #expect(try IntentTimeResolver.startTime(from: nil, playhead: nil, chapterOffset: 3) == 0)
    }

    @Test("A typed time is parsed and never offset")
    func typedTimeIsParsedVerbatim() throws {
        #expect(try IntentTimeResolver.startTime(from: "1:02:03", playhead: 500, chapterOffset: 3) == 3723)
        #expect(try IntentTimeResolver.startTime(from: " 12:34 ", playhead: nil, chapterOffset: 3) == 754)
    }

    @Test("An unparseable time throws a descriptive error")
    func invalidTimeThrows() {
        #expect(throws: ChapterizeIntentError.self) {
            try IntentTimeResolver.startTime(from: "twelve", playhead: nil, chapterOffset: 0)
        }
    }

    // MARK: ChapterEntity ids

    @Test("Chapter ids round-trip through the composite form")
    func chapterIDRoundTrip() {
        let documentID = UUID()
        let chapterID = UUID()
        let id = ChapterEntity.makeID(documentID: documentID.uuidString, chapterID: chapterID)
        let parsed = ChapterEntity.parseID(id)
        #expect(parsed?.documentID == documentID)
        #expect(parsed?.chapterID == chapterID)
    }

    @Test("Malformed chapter ids parse as nil")
    func malformedChapterID() {
        #expect(ChapterEntity.parseID("not-an-id") == nil)
        #expect(ChapterEntity.parseID("\(UUID().uuidString)/nope") == nil)
        #expect(ChapterEntity.parseID("") == nil)
    }

    // MARK: ChapterTextFormatter

    @Test("Chapters format as sorted TIME - Title lines")
    func chapterTextFormat() {
        let chapters = [
            Chapter(startTime: 600, title: "Second"),
            Chapter(startTime: 0, title: "Intro"),
            Chapter(startTime: 3725, title: "Late")
        ]
        let text = ChapterTextFormatter.text(for: chapters)
        #expect(text == "0:00 - Intro\n10:00 - Second\n1:02:05 - Late")
    }

    @Test("No chapters formats as an empty string")
    func emptyChapterText() {
        #expect(ChapterTextFormatter.text(for: []) == "")
    }

    // MARK: Entities

    @Test("An empty document has no episode entity")
    @MainActor
    func emptyDocumentHasNoEntity() {
        let document = DocumentState()
        #expect(EpisodeEntity(document: document) == nil)
    }

    @Test("Show entity mirrors the show")
    func showEntityMirrorsShow() {
        var show = Show(title: "Comfort Zone")
        show.artistName = "Relay"
        show.episodes = [FeedEpisode(title: "One"), FeedEpisode(title: "Two")]
        let entity = ShowEntity(show: show)
        #expect(entity.id == show.id.uuidString)
        #expect(entity.showID == show.id)
        #expect(entity.title == "Comfort Zone")
        #expect(entity.artistName == "Relay")
        #expect(entity.episodeCount == 2)
    }
}
