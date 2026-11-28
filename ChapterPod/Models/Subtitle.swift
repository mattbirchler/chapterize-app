//
//  Subtitle.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/3/26.
//

import Foundation

/// Represents a single subtitle entry with timing and text
struct Subtitle: Identifiable, Codable {
    let id: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String

    init(id: UUID = UUID(), startTime: TimeInterval, endTime: TimeInterval, text: String) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
    }
}

// MARK: - SRT Parsing

enum SRTParseError: LocalizedError {
    case emptyFile
    case noValidSubtitles

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The SRT file is empty."
        case .noValidSubtitles:
            return "No valid subtitles found in the SRT file."
        }
    }
}

extension Array where Element == Subtitle {
    /// Parses standard SRT format into a Subtitle array.
    /// Handles \r\n line endings, multi-line text (joined with space),
    /// HTML tag stripping, and out-of-order entries (sorts by startTime).
    /// Silently skips malformed blocks; throws only if zero valid subtitles found.
    static func fromSRTString(_ srtContent: String) throws -> [Subtitle] {
        let trimmed = srtContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SRTParseError.emptyFile
        }

        // Normalize line endings to \n
        var normalized = trimmed.replacingOccurrences(of: "\r\n", with: "\n")

        // Strip WebVTT header if present
        if normalized.hasPrefix("WEBVTT") {
            // Remove the WEBVTT line (and any header block before first blank line)
            if let range = normalized.range(of: "\n\n") {
                normalized = String(normalized[range.upperBound...])
            }
        }

        // Split into blocks separated by blank lines
        let blocks = normalized.components(separatedBy: "\n\n")

        var subtitles: [Subtitle] = []

        for block in blocks {
            let lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            // Need at least 2 lines: timing line + text (sequence number is optional)
            guard lines.count >= 2 else { continue }

            // Find the timing line (contains " --> ")
            guard let timingIndex = lines.firstIndex(where: { $0.contains(" --> ") }) else {
                continue
            }

            let timingLine = lines[timingIndex]
            let timingParts = timingLine.components(separatedBy: " --> ")
            guard timingParts.count == 2,
                  let startTime = parseSRTTimestamp(timingParts[0].trimmingCharacters(in: .whitespaces)),
                  let endTime = parseSRTTimestamp(timingParts[1].trimmingCharacters(in: .whitespaces))
            else { continue }

            // Text lines come after the timing line
            let textLines = lines[(timingIndex + 1)...]
            guard !textLines.isEmpty else { continue }

            let rawText = textLines.joined(separator: " ")
            let cleanText = stripHTMLTags(rawText)

            guard !cleanText.isEmpty else { continue }

            subtitles.append(Subtitle(startTime: startTime, endTime: endTime, text: cleanText))
        }

        guard !subtitles.isEmpty else {
            throw SRTParseError.noValidSubtitles
        }

        // Sort by startTime for out-of-order entries
        subtitles.sort { $0.startTime < $1.startTime }

        return subtitles
    }

    /// Parses an SRT timestamp (HH:MM:SS,mmm or HH:MM:SS.mmm) to TimeInterval
    static func parseSRTTimestamp(_ timestamp: String) -> TimeInterval? {
        // Support both comma (standard) and period separators
        let cleaned = timestamp.replacingOccurrences(of: ",", with: ".")

        let parts = cleaned.components(separatedBy: ":")
        guard parts.count == 3 else { return nil }

        guard let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2])
        else { return nil }

        return hours * 3600 + minutes * 60 + seconds
    }

    /// Strips HTML tags like <i>, <b>, </i>, </b>, etc.
    private static func stripHTMLTags(_ string: String) -> String {
        string.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - SRT Formatting

extension Array where Element == Subtitle {
    /// Converts an array of subtitles to SRT format string
    /// Gaps between subtitles are eliminated by extending each subtitle's end time
    /// to 1ms before the next subtitle's start time
    func toSRTString() -> String {
        var srtContent = ""

        for (index, subtitle) in self.enumerated() {
            let sequenceNumber = index + 1
            let startTimestamp = formatSRTTimestamp(subtitle.startTime)

            // Extend end time to meet the next subtitle (with 1ms gap to avoid overlap)
            let adjustedEndTime: TimeInterval
            if index + 1 < self.count {
                let nextStartTime = self[index + 1].startTime
                // Use the later of: original end time, or 1ms before next subtitle
                adjustedEndTime = Swift.max(subtitle.endTime, nextStartTime - 0.001)
            } else {
                adjustedEndTime = subtitle.endTime
            }

            let endTimestamp = formatSRTTimestamp(adjustedEndTime)

            srtContent += "\(sequenceNumber)\n"
            srtContent += "\(startTimestamp) --> \(endTimestamp)\n"
            srtContent += "\(subtitle.text)\n"
            srtContent += "\n"
        }

        return srtContent
    }

    /// Formats a TimeInterval as SRT timestamp (HH:MM:SS,mmm)
    private func formatSRTTimestamp(_ time: TimeInterval) -> String {
        let totalMilliseconds = Int((Swift.max(0, time) * 1000).rounded())
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let seconds = (totalMilliseconds % 60_000) / 1_000
        let milliseconds = totalMilliseconds % 1_000

        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, milliseconds)
    }

    /// Converts an array of subtitles to WebVTT format string
    /// Gaps between subtitles are eliminated by extending each subtitle's end time
    /// to 1ms before the next subtitle's start time
    func toVTTString() -> String {
        var vttContent = "WEBVTT\n\n"

        for (index, subtitle) in self.enumerated() {
            let sequenceNumber = index + 1
            let startTimestamp = formatVTTTimestamp(subtitle.startTime)

            // Extend end time to meet the next subtitle (with 1ms gap to avoid overlap)
            let adjustedEndTime: TimeInterval
            if index + 1 < self.count {
                let nextStartTime = self[index + 1].startTime
                // Use the later of: original end time, or 1ms before next subtitle
                adjustedEndTime = Swift.max(subtitle.endTime, nextStartTime - 0.001)
            } else {
                adjustedEndTime = subtitle.endTime
            }

            let endTimestamp = formatVTTTimestamp(adjustedEndTime)

            vttContent += "\(sequenceNumber)\n"
            vttContent += "\(startTimestamp) --> \(endTimestamp)\n"
            vttContent += "\(subtitle.text)\n"
            vttContent += "\n"
        }

        return vttContent
    }

    /// Formats a TimeInterval as WebVTT timestamp (HH:MM:SS.mmm)
    private func formatVTTTimestamp(_ time: TimeInterval) -> String {
        let totalMilliseconds = Int((Swift.max(0, time) * 1000).rounded())
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let seconds = (totalMilliseconds % 60_000) / 1_000
        let milliseconds = totalMilliseconds % 1_000

        return String(format: "%02d:%02d:%02d.%03d", hours, minutes, seconds, milliseconds)
    }
}
