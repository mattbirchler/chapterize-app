//
//  ChapterTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 1/1/26.
//

import Testing
import Foundation
@testable import Chapterize

struct ChapterTests {

    // MARK: - Initialization

    @Test func initWithRequiredFields() {
        let chapter = Chapter(startTime: 60, title: "Introduction")

        #expect(chapter.startTime == 60)
        #expect(chapter.title == "Introduction")
        #expect(chapter.imageData == nil)
        #expect(chapter.linkURL == nil)
    }

    @Test func initWithAllFields() {
        let imageData = Data([0x00, 0x01, 0x02])
        let url = URL(string: "https://example.com")!

        let chapter = Chapter(
            startTime: 120,
            title: "Main Content",
            imageData: imageData,
            linkURL: url
        )

        #expect(chapter.startTime == 120)
        #expect(chapter.title == "Main Content")
        #expect(chapter.imageData == imageData)
        #expect(chapter.linkURL == url)
    }

    @Test func chapterHasUniqueId() {
        let chapter1 = Chapter(startTime: 0, title: "One")
        let chapter2 = Chapter(startTime: 60, title: "Two")

        #expect(chapter1.id != chapter2.id)
    }

    // MARK: - Equatable

    @Test func chaptersWithSameIdAreEqual() {
        let id = UUID()
        let chapter1 = Chapter(id: id, startTime: 0, title: "Test")
        let chapter2 = Chapter(id: id, startTime: 0, title: "Test")

        #expect(chapter1 == chapter2)
    }

    @Test func chaptersWithDifferentIdsAreNotEqual() {
        let chapter1 = Chapter(startTime: 0, title: "Test")
        let chapter2 = Chapter(startTime: 0, title: "Test")

        #expect(chapter1 != chapter2)
    }

    // MARK: - Mutation

    @Test func canUpdateTitle() {
        var chapter = Chapter(startTime: 0, title: "Original")
        chapter.title = "Updated"

        #expect(chapter.title == "Updated")
    }

    @Test func canUpdateStartTime() {
        var chapter = Chapter(startTime: 0, title: "Test")
        chapter.startTime = 300

        #expect(chapter.startTime == 300)
    }

    @Test func canSetImageData() {
        var chapter = Chapter(startTime: 0, title: "Test")
        let imageData = Data([0xFF, 0xD8, 0xFF]) // JPEG magic bytes

        chapter.imageData = imageData

        #expect(chapter.imageData == imageData)
    }

    @Test func canClearImageData() {
        var chapter = Chapter(
            startTime: 0,
            title: "Test",
            imageData: Data([0x00])
        )

        chapter.imageData = nil

        #expect(chapter.imageData == nil)
    }

    @Test func canSetLinkURL() {
        var chapter = Chapter(startTime: 0, title: "Test")

        chapter.linkURL = URL(string: "https://example.com/page")

        #expect(chapter.linkURL?.absoluteString == "https://example.com/page")
    }

    // MARK: - Ordering

    @Test func sortingOrdersByStartTime() {
        let chapters = [
            Chapter(startTime: 120, title: "Second"),
            Chapter(startTime: 0, title: "First"),
            Chapter(startTime: 300, title: "Third")
        ]

        #expect(chapters.sortedByStartTime().map(\.title) == ["First", "Second", "Third"])
    }

    /// Swift's sort is not stable, so two chapters on the same second used to
    /// be free to swap places on every edit. Re-sorting a list that is already
    /// in order has to be a no-op however many times it runs.
    @Test func sortingKeepsTheOrderOfChaptersSharingAStartTime() {
        var chapters = [
            Chapter(startTime: 69, title: "Tiny topic: Dia is turning back into Arc"),
            Chapter(startTime: 69, title: "Dia becomes Arc"),
            Chapter(startTime: 189, title: "Listener feedback"),
            Chapter(startTime: 189, title: "Why is AI code better than AI art?"),
            Chapter(startTime: 0, title: "Intro")
        ]
        chapters.sortByStartTime()
        let firstPass = chapters.map(\.id)

        for _ in 0..<20 {
            chapters.sortByStartTime()
            #expect(chapters.map(\.id) == firstPass)
        }
    }

    @Test func sortingIsStableForAWholeRunOfEqualTimes() {
        let titles = (0..<12).map { "Chapter \($0)" }
        let chapters = titles.map { Chapter(startTime: 42, title: $0) }

        #expect(chapters.sortedByStartTime().map(\.title) == titles)
    }
}
