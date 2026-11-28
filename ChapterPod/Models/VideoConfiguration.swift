//
//  VideoConfiguration.swift
//  ChapterPod
//

import SwiftUI

/// Stores RGBA color components for Codable persistence
struct CodableColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(color: Color) {
        let resolved = color.resolve(in: EnvironmentValues())
        self.red = Double(resolved.red)
        self.green = Double(resolved.green)
        self.blue = Double(resolved.blue)
        self.alpha = Double(resolved.opacity)
    }

    var color: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

/// Appearance settings for transcript clip export
struct VideoConfiguration: Codable, Equatable {
    var colorScheme: VideoColorScheme
    var accentColor: CodableColor
    var resolution: VideoResolution

    enum VideoColorScheme: String, Codable, CaseIterable {
        case light, dark

        var backgroundColor: CodableColor {
            switch self {
            case .light: return CodableColor(red: 0.96, green: 0.96, blue: 0.96)
            case .dark: return CodableColor(red: 0.10, green: 0.10, blue: 0.10)
            }
        }

        var primaryTextColor: CodableColor {
            switch self {
            case .light: return CodableColor(red: 0.10, green: 0.10, blue: 0.10)
            case .dark: return CodableColor(red: 0.96, green: 0.96, blue: 0.96)
            }
        }

        var secondaryTextColor: CodableColor {
            switch self {
            case .light: return CodableColor(red: 0.42, green: 0.42, blue: 0.42)
            case .dark: return CodableColor(red: 0.56, green: 0.56, blue: 0.56)
            }
        }

        var trackColor: CodableColor {
            switch self {
            case .light: return CodableColor(red: 0.82, green: 0.82, blue: 0.82)
            case .dark: return CodableColor(red: 0.25, green: 0.25, blue: 0.25)
            }
        }
    }

    enum VideoResolution: String, Codable, CaseIterable {
        case hd1080
        case uhd4K

        var width: Int {
            switch self {
            case .hd1080: return 1920
            case .uhd4K: return 3840
            }
        }

        var height: Int {
            switch self {
            case .hd1080: return 1080
            case .uhd4K: return 2160
            }
        }

        var displayName: String {
            switch self {
            case .hd1080: return "1080p"
            case .uhd4K: return "4K"
            }
        }
    }

    static let `default` = VideoConfiguration(
        colorScheme: .dark,
        accentColor: CodableColor(red: 0.0, green: 0.478, blue: 1.0), // #007AFF
        resolution: .hd1080
    )

    // MARK: - Accent Color Persistence

    private static let accentColorKey = "videoExportAccentColor"

    static func loadSavedAccentColor() -> Color {
        guard let data = UserDefaults.standard.data(forKey: accentColorKey),
              let saved = try? JSONDecoder().decode(CodableColor.self, from: data) else {
            return VideoConfiguration.default.accentColor.color
        }
        return saved.color
    }

    static func saveAccentColor(_ color: CodableColor) {
        if let data = try? JSONEncoder().encode(color) {
            UserDefaults.standard.set(data, forKey: accentColorKey)
        }
    }
}
