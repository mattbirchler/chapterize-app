//
//  TranscriptSearchTests.swift
//  ChapterPodTests
//

import Testing
import SwiftUI
@testable import Chapterize

struct TranscriptSearchTests {

    // MARK: - matchRanges

    @Test func emptyQueryHasNoMatches() {
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "").isEmpty)
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "   ").isEmpty)
    }

    @Test func matchesAreCaseInsensitive() {
        let ranges = TranscriptSearch.matchRanges(in: "Hello HELLO hello", query: "hello")
        #expect(ranges.count == 3)
    }

    @Test func noMatchReturnsEmpty() {
        #expect(TranscriptSearch.matchRanges(in: "hello world", query: "xyz").isEmpty)
    }

    @Test func queryIsTrimmedBeforeMatching() {
        let ranges = TranscriptSearch.matchRanges(in: "hello world", query: "  world ")
        #expect(ranges.count == 1)
    }

    @Test func adjacentMatchesDoNotOverlap() {
        let ranges = TranscriptSearch.matchRanges(in: "aaaa", query: "aa")
        #expect(ranges.count == 2)
    }

    @Test func matchesIgnoreDiacritics() {
        #expect(TranscriptSearch.matchRanges(in: "A café story", query: "cafe").count == 1)
    }

    // MARK: - highlighted

    @Test func highlightedMarksEveryMatch() {
        let attr = TranscriptSearch.highlighted("Hello hello world", query: "hello", tint: .blue, emphasized: false)
        let highlightedRuns = attr.runs.filter { $0.backgroundColor != nil }.count
        #expect(highlightedRuns == 2)
    }

    @Test func highlightedWithoutMatchesHasNoBackgrounds() {
        let attr = TranscriptSearch.highlighted("Hello world", query: "xyz", tint: .blue, emphasized: false)
        #expect(attr.runs.allSatisfy { $0.backgroundColor == nil })
    }

    @Test func highlightedPreservesFullText() {
        let attr = TranscriptSearch.highlighted("Hello hello world", query: "hello", tint: .blue, emphasized: true)
        #expect(String(attr.characters) == "Hello hello world")
    }
}
