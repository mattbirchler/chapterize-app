//
//  TextChapterService.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/2/26.
//

import Foundation

enum TextChapterService {
    enum ParseError: LocalizedError {
        case noValidChapters

        var errorDescription: String? {
            "No valid chapters found. Format: '0:00 - Chapter Title'"
        }
    }

    struct ParsedChapter {
        let startTime: TimeInterval
        let title: String
        let lineNumber: Int
    }

    /// Parse text into Chapter models, throwing error if none found
    static func parseChapters(from text: String) throws -> [Chapter] {
        let parsed = previewChapters(from: text)

        guard !parsed.isEmpty else {
            throw ParseError.noValidChapters
        }

        return parsed
            .map { Chapter(startTime: $0.startTime, title: $0.title) }
            .sorted { $0.startTime < $1.startTime }
    }

    /// Parse text into preview format, lenient (no errors thrown)
    static func previewChapters(from text: String) -> [ParsedChapter] {
        let lines = text.components(separatedBy: .newlines)
        var chapters: [ParsedChapter] = []

        for (index, line) in lines.enumerated() {
            if let chapter = parseLine(line, lineNumber: index + 1) {
                chapters.append(chapter)
            }
        }

        // Preview rows, not Chapters. Stable so two lines sharing a timestamp
        // stay in the order they were pasted in.
        return chapters
            .enumerated()
            .sorted {
                $0.element.startTime == $1.element.startTime
                    ? $0.offset < $1.offset
                    : $0.element.startTime < $1.element.startTime
            }
            .map(\.element)
    }

    /// Parse single line into chapter, returns nil if invalid
    private static func parseLine(_ line: String, lineNumber: Int) -> ParsedChapter? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Pattern: TIME (optional separator) TITLE
        // Matches: "0:00 - Intro", "1:23: Topic", "5:00 Chapter", "102:39 - Chapter"
        // Note: First number allows 1+ digits to support extended minute formats (e.g., 102:39)
        let pattern = #"^(\d+:\d{2}(?::\d{2})?)\s*[-:]?\s*(.+)$"#

        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let timeRange = Range(match.range(at: 1), in: trimmed),
              let titleRange = Range(match.range(at: 2), in: trimmed)
        else {
            return nil
        }

        let timeString = String(trimmed[timeRange])
        let title = String(trimmed[titleRange]).trimmingCharacters(in: .whitespaces)

        guard let time = TimeFormatter.timeInterval(from: timeString),
              !title.isEmpty
        else {
            return nil
        }

        return ParsedChapter(startTime: time, title: title, lineNumber: lineNumber)
    }
}
