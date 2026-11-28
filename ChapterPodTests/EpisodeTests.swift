//
//  EpisodeTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 1/1/26.
//

import Testing
import Foundation
@testable import Chapterize

struct EpisodeTests {

    // MARK: - Initialization

    @Test func initWithRequiredFields() {
        let episode = Episode(title: "Test Episode")

        #expect(episode.title == "Test Episode")
        #expect(episode.showName == nil)
        #expect(episode.artwork == nil)
        #expect(episode.duration == 0)
        #expect(episode.chapters.isEmpty)
        #expect(episode.sourceURL == nil)
    }

    @Test func initWithAllFields() {
        let artwork = Data([0x89, 0x50, 0x4E, 0x47]) // PNG magic bytes
        let url = URL(fileURLWithPath: "/path/to/file.mp3")
        let chapters = [
            Chapter(startTime: 0, title: "Intro"),
            Chapter(startTime: 300, title: "Main")
        ]

        let episode = Episode(
            title: "Full Episode",
            showName: "My Podcast",
            artwork: artwork,
            duration: 3600,
            chapters: chapters,
            sourceURL: url
        )

        #expect(episode.title == "Full Episode")
        #expect(episode.showName == "My Podcast")
        #expect(episode.artwork == artwork)
        #expect(episode.duration == 3600)
        #expect(episode.chapters.count == 2)
        #expect(episode.sourceURL == url)
    }

    // MARK: - Chapters

    @Test func canAddChapter() {
        var episode = Episode(title: "Test")
        let chapter = Chapter(startTime: 0, title: "New Chapter")

        episode.chapters.append(chapter)

        #expect(episode.chapters.count == 1)
        #expect(episode.chapters[0].title == "New Chapter")
    }

    @Test func canRemoveChapter() {
        var episode = Episode(
            title: "Test",
            chapters: [
                Chapter(startTime: 0, title: "One"),
                Chapter(startTime: 60, title: "Two")
            ]
        )

        episode.chapters.removeFirst()

        #expect(episode.chapters.count == 1)
        #expect(episode.chapters[0].title == "Two")
    }

    @Test func canSortChaptersByTime() {
        var episode = Episode(
            title: "Test",
            chapters: [
                Chapter(startTime: 300, title: "Third"),
                Chapter(startTime: 0, title: "First"),
                Chapter(startTime: 120, title: "Second")
            ]
        )

        episode.chapters.sort { $0.startTime < $1.startTime }

        #expect(episode.chapters[0].title == "First")
        #expect(episode.chapters[1].title == "Second")
        #expect(episode.chapters[2].title == "Third")
    }

    // MARK: - Mutation

    @Test func canUpdateTitle() {
        var episode = Episode(title: "Original")
        episode.title = "Updated"

        #expect(episode.title == "Updated")
    }

    @Test func canUpdateShowName() {
        var episode = Episode(title: "Test")
        episode.showName = "New Show"

        #expect(episode.showName == "New Show")
    }

    @Test func canUpdateDuration() {
        var episode = Episode(title: "Test")
        episode.duration = 1800

        #expect(episode.duration == 1800)
    }

    @Test func canSetArtwork() {
        var episode = Episode(title: "Test")
        let artwork = Data([0x00, 0x01, 0x02])

        episode.artwork = artwork

        #expect(episode.artwork == artwork)
    }

    @Test func canClearArtwork() {
        var episode = Episode(title: "Test", artwork: Data([0x00]))
        episode.artwork = nil

        #expect(episode.artwork == nil)
    }
}
