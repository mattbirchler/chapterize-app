//
//  RemoteChapterServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct RemoteChapterServiceTests {

    // MARK: - ID3 tag length

    /// A 10-byte ID3v2 header with a sync-safe size and optional footer flag.
    private func header(size: Int, footer: Bool = false, identifier: [UInt8] = [0x49, 0x44, 0x33]) -> Data {
        var bytes = identifier
        bytes.append(0x03)                       // major version
        bytes.append(0x00)                       // revision
        bytes.append(footer ? 0x10 : 0x00)       // flags
        bytes.append(UInt8((size >> 21) & 0x7F))
        bytes.append(UInt8((size >> 14) & 0x7F))
        bytes.append(UInt8((size >> 7) & 0x7F))
        bytes.append(UInt8(size & 0x7F))
        return Data(bytes)
    }

    @Test func decodesSyncSafeTagLength() {
        // 10-byte header + declared tag body.
        #expect(RemoteChapterService.id3TagLength(fromHeader: header(size: 1000)) == 1010)
        #expect(RemoteChapterService.id3TagLength(fromHeader: header(size: 0)) == 10)
    }

    /// Sync-safe sizes carry 7 bits per byte, so a naive 8-bit decode of a
    /// large tag would come out far too small and truncate the chapters.
    @Test func decodesLargeSyncSafeTagLength() {
        let size = (0x02 << 21) | (0x11 << 14) | (0x40 << 7) | 0x33
        #expect(RemoteChapterService.id3TagLength(fromHeader: header(size: size)) == size + 10)
    }

    @Test func addsFooterLengthWhenFlagged() {
        #expect(RemoteChapterService.id3TagLength(fromHeader: header(size: 500, footer: true)) == 520)
    }

    @Test func rejectsNonID3Header() {
        let notATag = header(size: 100, identifier: [0xFF, 0xFB, 0x90])
        #expect(RemoteChapterService.id3TagLength(fromHeader: notATag) == nil)
    }

    @Test func rejectsShortHeader() {
        #expect(RemoteChapterService.id3TagLength(fromHeader: Data([0x49, 0x44, 0x33])) == nil)
    }

    /// A size byte with the high bit set is not sync-safe, so the header is
    /// malformed and the length cannot be trusted.
    @Test func rejectsNonSyncSafeSizeBytes() {
        var bytes = [UInt8](header(size: 100))
        bytes[7] = 0xFF
        #expect(RemoteChapterService.id3TagLength(fromHeader: Data(bytes)) == nil)
    }

    // MARK: - Podcasting 2.0 chapters JSON

    @Test func parsesChaptersJSON() throws {
        let json = """
        {
          "version": "1.2.0",
          "chapters": [
            { "startTime": 0, "title": "Intro" },
            { "startTime": 63.5, "title": "Main Topic", "url": "https://example.com/topic" }
          ]
        }
        """
        let chapters = try RemoteChapterService.parseChaptersJSON(Data(json.utf8))
        #expect(chapters.count == 2)
        #expect(chapters[0].title == "Intro")
        #expect(chapters[0].startTime == 0)
        #expect(chapters[1].startTime == 63.5)
        #expect(chapters[1].linkURL?.absoluteString == "https://example.com/topic")
    }

    @Test func sortsChaptersByStartTime() throws {
        let json = """
        { "chapters": [
            { "startTime": 120, "title": "Second" },
            { "startTime": 10, "title": "First" }
        ] }
        """
        let chapters = try RemoteChapterService.parseChaptersJSON(Data(json.utf8))
        #expect(chapters.map(\.title) == ["First", "Second"])
    }

    /// `toc: false` marks a segment the publisher does not want listed, such as
    /// an ad break.
    @Test func skipsEntriesExcludedFromTableOfContents() throws {
        let json = """
        { "chapters": [
            { "startTime": 0, "title": "Intro" },
            { "startTime": 30, "title": "Ad", "toc": false },
            { "startTime": 90, "title": "Topic", "toc": true }
        ] }
        """
        let chapters = try RemoteChapterService.parseChaptersJSON(Data(json.utf8))
        #expect(chapters.map(\.title) == ["Intro", "Topic"])
    }

    @Test func fallsBackToPlaceholderForMissingOrEmptyTitles() throws {
        let json = """
        { "chapters": [
            { "startTime": 0 },
            { "startTime": 30, "title": "   " }
        ] }
        """
        let chapters = try RemoteChapterService.parseChaptersJSON(Data(json.utf8))
        #expect(chapters.map(\.title) == ["Untitled", "Untitled"])
    }

    @Test func toleratesEmptyChapterList() throws {
        #expect(try RemoteChapterService.parseChaptersJSON(Data(#"{"chapters": []}"#.utf8)).isEmpty)
    }

    @Test func throwsOnMalformedDocument() {
        #expect(throws: (any Error).self) {
            try RemoteChapterService.parseChaptersJSON(Data(#"{"nope": true}"#.utf8))
        }
    }
}
