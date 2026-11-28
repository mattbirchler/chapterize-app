//
//  ShowAccentColor.swift
//  ChapterPod
//
//  A show's user-chosen accent override travels as "#RRGGBB" sRGB hex: plain
//  enough to persist in shows.json and sync as a CloudKit string field. This
//  is the parse/format layer plus the Show conveniences views read.
//

import SwiftUI

enum ShowAccentColor {
    /// Parses "#RRGGBB" (leading # optional, case-insensitive) into sRGB
    /// components in 0...1. Nil for anything malformed.
    nonisolated static func components(from hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    nonisolated static func hexString(red: Double, green: Double, blue: Double) -> String {
        func byte(_ component: Double) -> Int { min(255, max(0, Int((component * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// The custom color exactly as the user picked it, for hero gradients and
    /// the picker swatch itself.
    nonisolated static func color(fromHex hex: String?) -> Color? {
        guard let hex, let c = components(from: hex) else { return nil }
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }

    /// The custom color as a per-scheme UI tint. Saturated picks go through
    /// the same clamping as artwork-derived tints so they stay readable in
    /// both appearances. Near-gray picks keep their grayness: the artwork
    /// pipeline colorizes those (an artifact of averaging), but a user who
    /// picked gray meant gray, so only brightness is normalized per scheme.
    nonisolated static func uiTint(fromHex hex: String?) -> DocumentTint? {
        guard let hex, let c = components(from: hex) else { return nil }
        let base = ArtworkColorExtractor.hsb(fromRed: c.red, green: c.green, blue: c.blue)
        guard base.saturation < 0.05 else {
            return ArtworkColorExtractor.uiTint(fromRed: c.red, green: c.green, blue: c.blue)
        }
        let light = min(max(base.brightness, 0.30), 0.45)
        let dark = min(max(base.brightness, 0.65), 0.85)
        return DocumentTint(
            light: Color(hue: 0, saturation: 0, brightness: light),
            dark: Color(hue: 0, saturation: 0, brightness: dark)
        )
    }
}

extension Show {
    /// The user's custom accent exactly as picked; nil when automatic.
    var customAccentColor: Color? { ShowAccentColor.color(fromHex: accentColorHex) }
    /// The custom accent clamped for UI, matching the artwork tint pipeline.
    var customAccentTint: DocumentTint? { ShowAccentColor.uiTint(fromHex: accentColorHex) }
}
