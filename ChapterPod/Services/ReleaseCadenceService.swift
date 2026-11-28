//
//  ReleaseCadenceService.swift
//  ChapterPod
//

import Foundation

/// How often a show publishes, derived from its recent episode dates.
struct ReleaseCadence: Equatable {
    enum Frequency: Equatable {
        case daily, weekly, biweekly, monthly, irregular
    }

    let frequency: Frequency
    /// Calendar weekday component (1 = Sunday) most recent episodes land on,
    /// when at least 60 percent of them share it; nil otherwise.
    let typicalWeekday: Int?
    /// Gaps between consecutive recent episodes in days, oldest first. Drives
    /// the cadence tile's sparkline.
    let recentGapsDays: [Double]

    var label: String {
        switch frequency {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .biweekly: "Every 2 weeks"
        case .monthly: "Monthly"
        case .irregular: "Varies"
        }
    }

    /// Median gap between the recent episodes, in whole days. Nil when there
    /// are no gaps to measure.
    var typicalGapDays: Int? {
        guard !recentGapsDays.isEmpty else { return nil }
        let sorted = recentGapsDays.sorted()
        return Int(sorted[sorted.count / 2].rounded())
    }

    /// Plain-language explanation of the cadence sparkline, used for the tile's
    /// tooltip and accessibility label.
    var sparklineDescription: String {
        let episodeCount = recentGapsDays.count + 1
        var text = "Each bar is the time between two episodes, oldest on the left, across the last \(episodeCount) episodes."
        if let typicalGapDays {
            let unit = typicalGapDays == 1 ? "day" : "days"
            text += " Typically \(typicalGapDays) \(unit) apart."
        }
        return text
    }

    /// "Fridays" style plural weekday name; nil when there is no typical weekday.
    func weekdayName(calendar: Calendar = .current) -> String? {
        guard let typicalWeekday else { return nil }
        let symbols = calendar.weekdaySymbols
        guard typicalWeekday >= 1, typicalWeekday <= symbols.count else { return nil }
        return symbols[typicalWeekday - 1] + "s"
    }
}

enum ReleaseCadenceService {
    /// Cadence from episode release dates. Nil below 3 dated episodes; uses
    /// only the 10 most recent so a show's ancient history cannot skew it.
    nonisolated static func cadence(for dates: [Date], calendar: Calendar = .current) -> ReleaseCadence? {
        let recent = Array(dates.sorted(by: >).prefix(10))
        guard recent.count >= 3 else { return nil }

        let ordered = Array(recent.reversed())
        var gaps: [Double] = []
        for i in 1..<ordered.count {
            gaps.append(ordered[i].timeIntervalSince(ordered[i - 1]) / 86_400)
        }

        let sortedGaps = gaps.sorted()
        let median = sortedGaps[sortedGaps.count / 2]

        let frequency: ReleaseCadence.Frequency
        switch median {
        case ..<1.5: frequency = .daily
        case ..<9: frequency = .weekly
        case ..<18: frequency = .biweekly
        case ..<45: frequency = .monthly
        default: frequency = .irregular
        }

        var weekdayCounts: [Int: Int] = [:]
        for date in ordered {
            weekdayCounts[calendar.component(.weekday, from: date), default: 0] += 1
        }
        let typicalWeekday = weekdayCounts.max { $0.value < $1.value }.flatMap { best in
            Double(best.value) / Double(ordered.count) >= 0.6 ? best.key : nil
        }

        return ReleaseCadence(frequency: frequency, typicalWeekday: typicalWeekday, recentGapsDays: gaps)
    }
}
