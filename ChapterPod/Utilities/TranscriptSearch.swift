//
//  TranscriptSearch.swift
//  ChapterPod
//

import SwiftUI

/// Pure helpers for in-text transcript search highlighting.
enum TranscriptSearch {
    /// Case-insensitive, diacritic-insensitive ranges of `query` within
    /// `text`. The query is whitespace-trimmed first; empty queries match
    /// nothing. Matches never overlap: the search resumes after each match.
    nonisolated static func matchRanges(in text: String, query: String) -> [Range<String.Index>] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(
                  of: trimmed,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<text.endIndex
              ) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    /// The text with every search match given a tinted background.
    /// `emphasized` (the row holding the current match) gets a stronger
    /// background.
    nonisolated static func highlighted(_ text: String, query: String, tint: Color, emphasized: Bool) -> AttributedString {
        var attributed = AttributedString(text)
        for range in matchRanges(in: text, query: query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].backgroundColor = tint.opacity(emphasized ? 0.45 : 0.22)
        }
        return attributed
    }
}
