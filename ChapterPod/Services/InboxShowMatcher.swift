//
//  InboxShowMatcher.swift
//  ChapterPod
//
//  Pure name-to-show matching for CLI inbox drops that carry a `--show` name.
//  Kept free of any store or I/O dependency so the matching policy is
//  unit-testable in isolation.
//

import Foundation

enum InboxShowMatcher {
    /// A trimmed, non-empty version of the raw name, or nil when the name is
    /// absent or only whitespace.
    static func normalizedName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// The first show whose title (trimmed) case-insensitively equals the
    /// normalized name. Returns nil when there is no name or nothing matches.
    static func match(name raw: String?, in shows: [Show]) -> Show? {
        guard let name = normalizedName(raw) else { return nil }
        return shows.first { show in
            show.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(name) == .orderedSame
        }
    }
}
