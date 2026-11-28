//
//  TimeFormatter.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation

enum TimeFormatter {
    /// Converts a TimeInterval (seconds) to a formatted string (H:MM:SS or MM:SS)
    static func string(from timeInterval: TimeInterval) -> String {
        let totalSeconds = Int(timeInterval)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }

    /// Converts a formatted string (H:MM:SS or MM:SS) to a TimeInterval (seconds)
    static func timeInterval(from string: String) -> TimeInterval? {
        let components = string.split(separator: ":").compactMap { Int($0) }

        switch components.count {
        case 2: // MM:SS
            let minutes = components[0]
            let seconds = components[1]
            return TimeInterval(minutes * 60 + seconds)

        case 3: // H:MM:SS
            let hours = components[0]
            let minutes = components[1]
            let seconds = components[2]
            return TimeInterval(hours * 3600 + minutes * 60 + seconds)

        default:
            return nil
        }
    }

    /// Formats duration for display (e.g., "1h 23m" or "45m")
    static func durationString(from timeInterval: TimeInterval) -> String {
        let totalSeconds = Int(timeInterval)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }
}
