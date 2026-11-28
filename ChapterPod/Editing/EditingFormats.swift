//
//  EditingFormats.swift
//  ChapterPod
//
//  How chapter times and links are typed and shown in the editors. Started
//  in the Mac interface (hence the names) and shared with iPhone and iPad.
//

import Foundation

/// Times shown and typed in the editors. Tenths appear only when a time
/// has them, so most chapters read as plain 12:34.
enum MacTime {
    /// The longest time an editor accepts or shows: 100 hours. Anything
    /// beyond is a typing mistake, and "inf" or a 300-digit number would
    /// otherwise be stored and then trap when shown.
    static let maximum: TimeInterval = 360_000

    static func format(_ time: TimeInterval) -> String {
        let time = time.isFinite ? min(max(0, time), maximum) : 0
        let tenths = Int((time * 10).rounded())
        let base = TimeFormatter.string(from: TimeInterval(tenths / 10))
        return tenths % 10 == 0 ? base : "\(base).\(tenths % 10)"
    }

    /// Accepts 83, 1:23, 1:23.4 and 1:02:03.5.
    static func parse(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        var total: TimeInterval = 0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            guard let value = isLast ? Double(part) : Double(Int(part) ?? -1),
                  value.isFinite, value >= 0 else { return nil }
            total = total * 60 + value
        }
        guard total.isFinite, total <= maximum else { return nil }
        return total
    }
}

/// Links typed in an editor: blank clears, a missing scheme gets https.
enum MacLink {
    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") || hasSchemeWithoutSlashes(trimmed) { return URL(string: trimmed) }
        return URL(string: "https://" + trimmed)
    }

    /// mailto:, tel:, sms: and the like: a scheme with no "//" after it.
    /// "example.com:8080" is a host and port, not a scheme.
    private static func hasSchemeWithoutSlashes(_ text: String) -> Bool {
        guard let colon = text.firstIndex(of: ":") else { return false }
        let scheme = text[..<colon].lowercased()
        return ["mailto", "tel", "sms", "facetime", "maps"].contains(scheme)
    }
}
