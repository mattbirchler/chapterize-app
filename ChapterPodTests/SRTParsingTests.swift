//
//  SRTParsingTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 2/11/26.
//

import Testing
@testable import Chapterize

@Suite("SRT Parsing")
struct SRTParsingTests {

    @Test("Parses basic SRT content")
    func basicParsing() throws {
        let srt = """
        1
        00:00:00,000 --> 00:00:05,000
        Hello world

        2
        00:00:05,000 --> 00:00:10,000
        Second subtitle
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles.count == 2)
        #expect(subtitles[0].text == "Hello world")
        #expect(subtitles[0].startTime == 0.0)
        #expect(subtitles[0].endTime == 5.0)
        #expect(subtitles[1].text == "Second subtitle")
        #expect(subtitles[1].startTime == 5.0)
        #expect(subtitles[1].endTime == 10.0)
    }

    @Test("Parses multi-line subtitle text joined with space")
    func multiLineText() throws {
        let srt = """
        1
        00:00:00,000 --> 00:00:05,000
        First line
        Second line
        Third line
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles.count == 1)
        #expect(subtitles[0].text == "First line Second line Third line")
    }

    @Test("Handles comma separator in timestamps")
    func commaTimestamp() throws {
        let srt = """
        1
        00:01:30,500 --> 00:01:35,250
        Test
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles[0].startTime == 90.5)
        #expect(subtitles[0].endTime == 95.25)
    }

    @Test("Handles period separator in timestamps")
    func periodTimestamp() throws {
        let srt = """
        1
        00:01:30.500 --> 00:01:35.250
        Test
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles[0].startTime == 90.5)
        #expect(subtitles[0].endTime == 95.25)
    }

    @Test("Strips HTML tags from subtitle text")
    func htmlStripping() throws {
        let srt = """
        1
        00:00:00,000 --> 00:00:05,000
        <i>Italic text</i> and <b>bold</b>

        2
        00:00:05,000 --> 00:00:10,000
        <font color="#ffffff">Colored</font> text
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles[0].text == "Italic text and bold")
        #expect(subtitles[1].text == "Colored text")
    }

    @Test("Handles Windows line endings (\\r\\n)")
    func windowsLineEndings() throws {
        let srt = "1\r\n00:00:00,000 --> 00:00:05,000\r\nHello\r\n\r\n2\r\n00:00:05,000 --> 00:00:10,000\r\nWorld\r\n"

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles.count == 2)
        #expect(subtitles[0].text == "Hello")
        #expect(subtitles[1].text == "World")
    }

    @Test("Throws emptyFile error for empty input")
    func emptyFile() throws {
        #expect(throws: SRTParseError.emptyFile) {
            try [Subtitle].fromSRTString("")
        }
        #expect(throws: SRTParseError.emptyFile) {
            try [Subtitle].fromSRTString("   \n  \n  ")
        }
    }

    @Test("Throws noValidSubtitles for invalid content")
    func noValidSubtitles() throws {
        #expect(throws: SRTParseError.noValidSubtitles) {
            try [Subtitle].fromSRTString("This is not SRT content at all")
        }
    }

    @Test("Sorts out-of-order entries by startTime")
    func outOfOrderSorting() throws {
        let srt = """
        2
        00:00:10,000 --> 00:00:15,000
        Second

        1
        00:00:00,000 --> 00:00:05,000
        First

        3
        00:00:05,000 --> 00:00:10,000
        Middle
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles.count == 3)
        #expect(subtitles[0].text == "First")
        #expect(subtitles[1].text == "Middle")
        #expect(subtitles[2].text == "Second")
    }

    @Test("Skips malformed blocks gracefully")
    func skipsMalformedBlocks() throws {
        let srt = """
        1
        INVALID TIMING LINE
        Some text

        2
        00:00:05,000 --> 00:00:10,000
        Valid subtitle

        3
        00:00:10,000 -->
        Missing end time
        """

        let subtitles = try [Subtitle].fromSRTString(srt)
        #expect(subtitles.count == 1)
        #expect(subtitles[0].text == "Valid subtitle")
    }

    @Test("Round-trip: export then re-import preserves content")
    func roundTrip() throws {
        let original = [
            Subtitle(startTime: 0, endTime: 5, text: "First subtitle"),
            Subtitle(startTime: 5, endTime: 10, text: "Second subtitle"),
            Subtitle(startTime: 10, endTime: 15, text: "Third subtitle"),
        ]

        let srtString = original.toSRTString()
        let parsed = try [Subtitle].fromSRTString(srtString)

        #expect(parsed.count == original.count)
        for (orig, reimported) in zip(original, parsed) {
            #expect(orig.text == reimported.text)
            #expect(abs(orig.startTime - reimported.startTime) < 0.01)
        }
    }

    @Test("Parses timestamp components correctly")
    func timestampParsing() {
        #expect([Subtitle].parseSRTTimestamp("00:00:00,000") == 0.0)
        #expect([Subtitle].parseSRTTimestamp("01:00:00,000") == 3600.0)
        #expect([Subtitle].parseSRTTimestamp("00:30:00,000") == 1800.0)
        #expect([Subtitle].parseSRTTimestamp("00:00:30,000") == 30.0)
        #expect([Subtitle].parseSRTTimestamp("00:00:00,500") == 0.5)
        #expect([Subtitle].parseSRTTimestamp("01:23:45,678") == 5025.678)
        #expect([Subtitle].parseSRTTimestamp("invalid") == nil)
    }

    @Test("Formats WebVTT with required header and timestamp separator")
    func vttFormatting() {
        let subtitles = [
            Subtitle(startTime: 1.25, endTime: 4.5, text: "Hello world"),
            Subtitle(startTime: 5.0, endTime: 7.75, text: "Second cue"),
        ]

        let vtt = subtitles.toVTTString()

        #expect(vtt.hasPrefix("WEBVTT\n\n"))
        #expect(vtt.contains("00:00:01.250 --> 00:00:04.999"))
        #expect(vtt.contains("00:00:05.000 --> 00:00:07.750"))
        #expect(!vtt.contains(","))
        #expect(vtt.hasSuffix("\n"))
    }
}
