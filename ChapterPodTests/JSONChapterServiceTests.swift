//
//  JSONChapterServiceTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 1/1/26.
//

import Testing
import Foundation
@testable import Chapterize

struct JSONChapterServiceTests {

    // MARK: - Valid JSON Parsing

    @Test func parseValidChaptersJSON() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": [
                {"startTime": 0, "title": "Introduction"},
                {"startTime": 180, "title": "Main Topic"},
                {"startTime": 600, "title": "Conclusion"}
            ]
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters.count == 3)
        #expect(chapters[0].title == "Introduction")
        #expect(chapters[0].startTime == 0)
        #expect(chapters[1].title == "Main Topic")
        #expect(chapters[1].startTime == 180)
        #expect(chapters[2].title == "Conclusion")
        #expect(chapters[2].startTime == 600)
    }

    @Test func parseChaptersWithURLs() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": [
                {"startTime": 0, "title": "Sponsor", "url": "https://sponsor.com"},
                {"startTime": 60, "title": "Content"}
            ]
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters[0].linkURL?.absoluteString == "https://sponsor.com")
        #expect(chapters[1].linkURL == nil)
    }

    @Test func parseChaptersAreSortedByTime() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": [
                {"startTime": 300, "title": "Third"},
                {"startTime": 0, "title": "First"},
                {"startTime": 150, "title": "Second"}
            ]
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters[0].startTime == 0)
        #expect(chapters[1].startTime == 150)
        #expect(chapters[2].startTime == 300)
    }

    @Test func parseChaptersSkipsTocFalse() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": [
                {"startTime": 0, "title": "Visible"},
                {"startTime": 60, "title": "Hidden", "toc": false},
                {"startTime": 120, "title": "Also Visible", "toc": true}
            ]
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters.count == 2)
        #expect(chapters[0].title == "Visible")
        #expect(chapters[1].title == "Also Visible")
    }

    @Test func parseChaptersWithMissingTitle() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": [
                {"startTime": 0},
                {"startTime": 60, "title": "Has Title"}
            ]
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters[0].title == "Untitled")
        #expect(chapters[1].title == "Has Title")
    }

    @Test func parseEmptyChaptersArray() async throws {
        let json = """
        {
            "version": "1.2.0",
            "chapters": []
        }
        """

        let url = try createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        let chapters = try await JSONChapterService.parseChapters(from: url)

        #expect(chapters.isEmpty)
    }

    // MARK: - Invalid JSON

    @Test func parseInvalidJSONThrows() async {
        let json = "not valid json"

        let url = try! createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: JSONChapterService.ImportError.self) {
            _ = try await JSONChapterService.parseChapters(from: url)
        }
    }

    @Test func parseMissingChaptersArrayThrows() async {
        let json = """
        {
            "version": "1.2.0"
        }
        """

        let url = try! createTempJSONFile(content: json)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: Error.self) {
            _ = try await JSONChapterService.parseChapters(from: url)
        }
    }

    // MARK: - Helpers

    private func createTempJSONFile(content: String) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent(UUID().uuidString + ".json")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}
