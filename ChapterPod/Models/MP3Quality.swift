//
//  MP3Quality.swift
//  ChapterPod
//

import Foundation

/// Represents MP3 encoding quality levels for audio conversion
enum MP3Quality: Int, CaseIterable, Identifiable {
    case low = 64
    case medium = 96
    case standard = 128
    case high = 192
    case veryHigh = 256

    var id: Int { rawValue }

    /// Human-readable name for the quality level
    var displayName: String {
        switch self {
        case .low:
            return "Low"
        case .medium:
            return "Medium"
        case .standard:
            return "Standard"
        case .high:
            return "High"
        case .veryHigh:
            return "Very High"
        }
    }

    /// Bitrate in kbps
    var bitrate: Int {
        rawValue
    }

    /// Formatted string for picker display
    var displayLabel: String {
        "\(bitrate) kbps"
    }

    /// Description of the quality level's best use case
    var description: String {
        switch self {
        case .low:
            return "Smallest file size, speech only"
        case .medium:
            return "Good for speech-focused content"
        case .standard:
            return "Recommended for most podcasts"
        case .high:
            return "Higher quality with music"
        case .veryHigh:
            return "Best quality, larger files"
        }
    }

    /// Default quality setting
    static var defaultQuality: MP3Quality {
        .standard
    }

    /// The quality chosen in Settings, which every conversion uses.
    static var current: MP3Quality {
        MP3Quality(rawValue: UserDefaults.standard.integer(forKey: "mp3Quality")) ?? .standard
    }
}

/// Decides whether an imported MP3 gets encoded again.
///
/// Encoding an MP3 a second time always costs some quality, so it only
/// happens when it buys something: the file is noticeably larger than the
/// quality the user picked. A 64 kbps file is never "converted" up to 128.
enum ReencodePolicy {
    /// UserDefaults key for "Convert MP3s when importing". Off by default.
    static let convertOnImportKey = "convertMP3OnImport"

    /// A source this close to the target is left alone: the file would barely
    /// shrink. Also absorbs the rounding in a measured average bitrate.
    static let toleranceKbps = 8

    static var convertsOnImport: Bool {
        UserDefaults.standard.bool(forKey: convertOnImportKey)
    }

    /// `sourceKbps` nil means the bitrate could not be read; the file is left
    /// as it is rather than re-encoded blind.
    static func shouldReencode(sourceKbps: Int?, target: MP3Quality) -> Bool {
        guard let sourceKbps else { return false }
        return sourceKbps > target.bitrate + toleranceKbps
    }
}
