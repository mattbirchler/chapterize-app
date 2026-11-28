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
}
