//
//  TranscriptChapterMappingTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

/// Which chapters the transcript draws on which line. This used to be one
/// chapter per subtitle id, so two chapters inside the same segment gap
/// overwrote each other and one of them stopped being drawn entirely: the
/// chapter was still in the episode and still in iCloud, but the transcript
/// showed no trace of it (BIR-427).
@MainActor
struct TranscriptChapterMappingTests {

    /// Roughly the shape of a real transcript: short segments, a few seconds apart.
    private func subtitles(count: Int, spacing: TimeInterval = 8) -> [Subtitle] {
        (0..<count).map { index in
            Subtitle(
                startTime: Double(index) * spacing,
                endTime: Double(index) * spacing + spacing,
                text: "Segment \(index)"
            )
        }
    }

    @Test func aChapterLandsOnTheFirstLineAtOrAfterIt() {
        let subs = subtitles(count: 5)          // 0, 8, 16, 24, 32
        let chapter = Chapter(startTime: 10, title: "Topic")

        let mapping = TranscriptChapterView.chapterMapping(for: [chapter], subtitles: subs)

        #expect(mapping[subs[2].id]?.map(\.title) == ["Topic"])
        #expect(mapping.count == 1)
    }

    /// The regression: both chapters resolve to segment 2, and both have to be
    /// drawn there rather than the later one silently replacing the earlier.
    @Test func twoChaptersInOneSegmentGapAreBothKept() {
        let subs = subtitles(count: 5)
        let existing = Chapter(startTime: 10, title: "Tiny topic: Dia is turning back into Arc")
        let added = Chapter(startTime: 14, title: "Dia becomes Arc")

        let mapping = TranscriptChapterView.chapterMapping(for: [existing, added], subtitles: subs)

        #expect(mapping[subs[2].id]?.count == 2)
        #expect(mapping[subs[2].id]?.map(\.title)
            == ["Tiny topic: Dia is turning back into Arc", "Dia becomes Arc"])
    }

    /// Two chapters on the exact same second are the case that actually bit:
    /// re-adding a chapter that appeared to have vanished leaves a pair.
    @Test func chaptersOnTheSameSecondAreBothKept() {
        let subs = subtitles(count: 5)
        let first = Chapter(startTime: 9, title: "First")
        let second = Chapter(startTime: 9, title: "Second")

        let mapping = TranscriptChapterView.chapterMapping(for: [first, second], subtitles: subs)

        #expect(mapping[subs[2].id]?.map(\.title) == ["First", "Second"])
    }

    /// Order within a line comes from the stable chapter sort, so the markers
    /// do not shuffle every time an unrelated chapter is edited.
    @Test func markersOnOneLineKeepAStableOrder() {
        let subs = subtitles(count: 5)
        let chapters = [
            Chapter(startTime: 14, title: "Later"),
            Chapter(startTime: 10, title: "Earlier"),
            Chapter(startTime: 10, title: "Same second as Earlier")
        ]

        let mapping = TranscriptChapterView.chapterMapping(for: chapters, subtitles: subs)

        #expect(mapping[subs[2].id]?.map(\.title)
            == ["Earlier", "Same second as Earlier", "Later"])
    }

    @Test func aChapterPastTheEndOfTheTranscriptHasNoLine() {
        let subs = subtitles(count: 3)          // last starts at 16
        let chapter = Chapter(startTime: 600, title: "Beyond the transcript")

        let mapping = TranscriptChapterView.chapterMapping(for: [chapter], subtitles: subs)

        #expect(mapping.isEmpty)
    }

    @Test func noSubtitlesMeansNoMarkers() {
        let mapping = TranscriptChapterView.chapterMapping(
            for: [Chapter(startTime: 0, title: "Intro")],
            subtitles: []
        )

        #expect(mapping.isEmpty)
    }
}
