//
//  TimeFormatterTests.swift
//  ChapterPodTests
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation
import Testing
@testable import Chapterize

struct TimeFormatterTests {

    // MARK: - String from TimeInterval

    @Test func formatZeroSeconds() {
        let result = TimeFormatter.string(from: 0)
        #expect(result == "0:00")
    }

    @Test func formatSecondsOnly() {
        let result = TimeFormatter.string(from: 45)
        #expect(result == "0:45")
    }

    @Test func formatMinutesAndSeconds() {
        let result = TimeFormatter.string(from: 125) // 2:05
        #expect(result == "2:05")
    }

    @Test func formatExactMinutes() {
        let result = TimeFormatter.string(from: 300) // 5:00
        #expect(result == "5:00")
    }

    @Test func formatWithHours() {
        let result = TimeFormatter.string(from: 3661) // 1:01:01
        #expect(result == "1:01:01")
    }

    @Test func formatManyHours() {
        let result = TimeFormatter.string(from: 36000) // 10:00:00
        #expect(result == "10:00:00")
    }

    // MARK: - TimeInterval from String

    @Test func parseMinutesSeconds() {
        let result = TimeFormatter.timeInterval(from: "2:30")
        #expect(result == 150)
    }

    @Test func parseZero() {
        let result = TimeFormatter.timeInterval(from: "0:00")
        #expect(result == 0)
    }

    @Test func parseHoursMinutesSeconds() {
        let result = TimeFormatter.timeInterval(from: "1:30:00")
        #expect(result == 5400)
    }

    @Test func parseWithLeadingZeros() {
        let result = TimeFormatter.timeInterval(from: "01:05:09")
        #expect(result == 3909) // 1*3600 + 5*60 + 9
    }

    @Test func parseInvalidStringReturnsNil() {
        let result = TimeFormatter.timeInterval(from: "invalid")
        #expect(result == nil)
    }

    @Test func parseEmptyStringReturnsNil() {
        let result = TimeFormatter.timeInterval(from: "")
        #expect(result == nil)
    }

    @Test func parseSingleNumberReturnsNil() {
        let result = TimeFormatter.timeInterval(from: "30")
        #expect(result == nil)
    }

    @Test func parseTooManyComponentsReturnsNil() {
        let result = TimeFormatter.timeInterval(from: "1:2:3:4")
        #expect(result == nil)
    }

    // MARK: - Duration String

    @Test func durationStringMinutesOnly() {
        let result = TimeFormatter.durationString(from: 2700) // 45 minutes
        #expect(result == "45m")
    }

    @Test func durationStringWithHours() {
        let result = TimeFormatter.durationString(from: 5400) // 1h 30m
        #expect(result == "1h 30m")
    }

    @Test func durationStringZero() {
        let result = TimeFormatter.durationString(from: 0)
        #expect(result == "0m")
    }

    // MARK: - Round Trip

    @Test func roundTripMinutesSeconds() {
        let original: TimeInterval = 185 // 3:05
        let formatted = TimeFormatter.string(from: original)
        let parsed = TimeFormatter.timeInterval(from: formatted)
        #expect(parsed == original)
    }

    @Test func roundTripWithHours() {
        let original: TimeInterval = 7384 // 2:03:04
        let formatted = TimeFormatter.string(from: original)
        let parsed = TimeFormatter.timeInterval(from: formatted)
        #expect(parsed == original)
    }
}
