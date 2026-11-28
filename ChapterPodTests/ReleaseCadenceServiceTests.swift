//
//  ReleaseCadenceServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct ReleaseCadenceServiceTests {

    /// Fixed UTC Gregorian calendar so weekday math is deterministic.
    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.locale = Locale(identifier: "en_US")
        return cal
    }()

    /// 2026-07-03 was a Friday. Builds `count` dates stepping back `gapDays`.
    private static func dates(count: Int, gapDays: Double, from start: Date = friday) -> [Date] {
        (0..<count).map { start.addingTimeInterval(-Double($0) * gapDays * 86_400) }
    }

    private static let friday: Date = {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 7; comps.day = 3; comps.hour = 12
        return calendar.date(from: comps)!
    }()

    @Test func fewerThanThreeDatesIsNil() {
        #expect(ReleaseCadenceService.cadence(for: [], calendar: Self.calendar) == nil)
        #expect(ReleaseCadenceService.cadence(for: Self.dates(count: 2, gapDays: 7), calendar: Self.calendar) == nil)
    }

    @Test func weeklyFridaysDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 6, gapDays: 7), calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.typicalWeekday == 6)
        #expect(cadence?.label == "Weekly")
        #expect(cadence?.weekdayName(calendar: Self.calendar) == "Fridays")
        #expect(cadence?.recentGapsDays.count == 5)
    }

    @Test func biweeklyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 5, gapDays: 14), calendar: Self.calendar)
        #expect(cadence?.frequency == .biweekly)
        #expect(cadence?.label == "Every 2 weeks")
    }

    @Test func monthlyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 5, gapDays: 30), calendar: Self.calendar)
        #expect(cadence?.frequency == .monthly)
        #expect(cadence?.label == "Monthly")
    }

    @Test func dailyDetected() {
        let cadence = ReleaseCadenceService.cadence(for: Self.dates(count: 6, gapDays: 1), calendar: Self.calendar)
        #expect(cadence?.frequency == .daily)
        #expect(cadence?.label == "Daily")
    }

    @Test func irregularGapsDetected() {
        let start = Self.friday
        let dates = [start,
                     start.addingTimeInterval(-60 * 86_400),
                     start.addingTimeInterval(-160 * 86_400),
                     start.addingTimeInterval(-360 * 86_400)]
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .irregular)
        #expect(cadence?.label == "Varies")
    }

    @Test func mixedWeekdaysHaveNoTypicalWeekday() {
        // Alternating 6- and 8-day gaps: weekly cadence, but the weekday drifts.
        let start = Self.friday
        var dates = [start]
        var offset = 0.0
        for i in 0..<6 {
            offset += (i % 2 == 0) ? 6 : 8
            dates.append(start.addingTimeInterval(-offset * 86_400))
        }
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.typicalWeekday == nil)
    }

    @Test func usesOnlyTenMostRecentDates() {
        // 12 weekly dates then ancient outliers: outliers beyond 10 are ignored.
        var dates = Self.dates(count: 10, gapDays: 7)
        dates.append(Self.friday.addingTimeInterval(-2000 * 86_400))
        dates.append(Self.friday.addingTimeInterval(-3000 * 86_400))
        let cadence = ReleaseCadenceService.cadence(for: dates, calendar: Self.calendar)
        #expect(cadence?.frequency == .weekly)
        #expect(cadence?.recentGapsDays.count == 9)
    }
}
