//
//  ArtworkColorExtractor.swift
//  ChapterPod
//
//  Ported from the Podcast Dashboard project.
//

import SwiftUI
import CoreGraphics
import ImageIO

/// Artwork-derived accent for one document, pre-resolved for both appearances.
/// Light mode gets a darker variant for contrast on white; dark mode a
/// brighter one.
struct DocumentTint: Equatable {
    let light: Color
    let dark: Color

    func resolved(for scheme: ColorScheme) -> Color {
        scheme == .dark ? dark : light
    }
}

/// Derives a representative tint color from show artwork for the detail
/// page's hero gradient. Pure pixel math + a small async cached lookup.
enum ArtworkColorExtractor {
    /// The most prominent bold color: colorful pixels are bucketed by hue and
    /// only the winning bucket is averaged, so multi-hue artwork keeps its
    /// strongest color instead of blending everything into gray. Grayscale
    /// artwork falls back to a plain average. Nil when the image has no
    /// sufficiently opaque pixels or can't be rendered.
    nonisolated static func dominantColor(from image: CGImage) -> CGColor? {
        let size = 32
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: size, height: size, bitsPerComponent: 8,
                  bytesPerRow: size * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = context.data else { return nil }

        struct Pixel {
            let r: Double, g: Double, b: Double
            let hue: Double, saturation: Double, brightness: Double
        }

        let pixels = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var opaque: [Pixel] = []
        opaque.reserveCapacity(size * size)
        for i in 0..<(size * size) {
            let o = i * 4
            let alpha = Double(pixels[o + 3]) / 255
            guard alpha > 0.5 else { continue }
            let pr = min(1.0, Double(pixels[o]) / 255 / alpha)
            let pg = min(1.0, Double(pixels[o + 1]) / 255 / alpha)
            let pb = min(1.0, Double(pixels[o + 2]) / 255 / alpha)
            let hsb = hsb(fromRed: pr, green: pg, blue: pb)
            opaque.append(Pixel(r: pr, g: pg, b: pb, hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness))
        }
        guard !opaque.isEmpty else { return nil }

        // Pixels with a meaningful hue: saturated and bright enough that the
        // eye reads them as "a color" rather than a tinted gray.
        let colorful = opaque.filter { $0.saturation >= 0.15 && $0.brightness >= 0.15 }

        // A handful of colorful pixels is enough to define the accent (a small
        // bold logo on a white background); below that, treat the artwork as
        // effectively grayscale.
        if colorful.count >= max(8, opaque.count / 100) {
            let binCount = 24
            var binWeight = [Double](repeating: 0, count: binCount)
            for p in colorful {
                let bin = min(Int(p.hue * Double(binCount)), binCount - 1)
                binWeight[bin] += p.saturation * p.brightness
            }
            let best = binWeight.indices.max { binWeight[$0] < binWeight[$1] } ?? 0

            // Average the winning bin plus its neighbors (hue wraps) so a
            // color straddling a bin edge isn't split against itself.
            var r = 0.0, g = 0.0, b = 0.0, totalWeight = 0.0
            for p in colorful {
                let bin = min(Int(p.hue * Double(binCount)), binCount - 1)
                let distance = min(abs(bin - best), binCount - abs(bin - best))
                guard distance <= 1 else { continue }
                let weight = p.saturation * p.brightness
                r += p.r * weight
                g += p.g * weight
                b += p.b * weight
                totalWeight += weight
            }
            if totalWeight > 0 {
                return CGColor(srgbRed: r / totalWeight, green: g / totalWeight, blue: b / totalWeight, alpha: 1)
            }
        }

        // Grayscale artwork: a plain average is the honest answer.
        var r = 0.0, g = 0.0, b = 0.0
        for p in opaque {
            r += p.r
            g += p.g
            b += p.b
        }
        let count = Double(opaque.count)
        return CGColor(srgbRed: r / count, green: g / count, blue: b / count, alpha: 1)
    }

    /// Extracts the dominant color from cached artwork data. Nil on any
    /// failure; callers fall back to the accent color.
    static func color(for data: Data?) -> Color? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let cgColor = dominantColor(from: image) else { return nil }
        return Color(cgColor: cgColor)
    }

    @MainActor private static var cache: [String: Color] = [:]

    /// Downloads the artwork, extracts its dominant color, and memoizes by
    /// URL string. Nil on any failure; callers fall back to the accent color.
    @MainActor
    static func color(for urlString: String?) async -> Color? {
        guard let urlString, let url = URL(string: urlString), !urlString.isEmpty else { return nil }
        if let cached = cache[urlString] { return cached }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let color = color(for: data) else { return nil }
        cache[urlString] = color
        return color
    }

    // MARK: - UI tint math

    /// Textbook RGB -> HSB conversion. Hue is 0...1 (fraction of the wheel).
    nonisolated static func hsb(fromRed r: Double, green g: Double, blue b: Double) -> (hue: Double, saturation: Double, brightness: Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var hue = 0.0
        if delta > 0 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }

        let saturation = maxC == 0 ? 0 : delta / maxC
        return (hue, saturation, maxC)
    }

    /// Clamps saturation and brightness so an arbitrary artwork color is safe
    /// to drive UI: never gray, never blinding, dark enough for light mode and
    /// bright enough for dark mode.
    nonisolated static func clampForUI(saturation: Double, brightness: Double, darkScheme: Bool) -> (saturation: Double, brightness: Double) {
        let s = min(max(saturation, 0.25), 0.85)
        let b = darkScheme
            ? min(max(brightness, 0.55), 0.80)
            : min(max(brightness, 0.35), 0.60)
        return (s, b)
    }

    /// Clamped per-scheme tint pair for an arbitrary sRGB color. Shared by the
    /// artwork pipeline and user-chosen show accents so both read identically.
    nonisolated static func uiTint(fromRed r: Double, green g: Double, blue b: Double) -> DocumentTint {
        let base = hsb(fromRed: r, green: g, blue: b)
        let lightC = clampForUI(saturation: base.saturation, brightness: base.brightness, darkScheme: false)
        let darkC = clampForUI(saturation: base.saturation, brightness: base.brightness, darkScheme: true)
        return DocumentTint(
            light: Color(hue: base.hue, saturation: lightC.saturation, brightness: lightC.brightness),
            dark: Color(hue: base.hue, saturation: darkC.saturation, brightness: darkC.brightness)
        )
    }

    /// The document-tint pipeline: dominant artwork color, clamped per scheme.
    /// Nil whenever the data is missing or not a decodable image; callers fall
    /// back to the accent color.
    nonisolated static func uiTint(for data: Data?) -> DocumentTint? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let cgColor = dominantColor(from: image),
              let comps = cgColor.components, comps.count >= 3 else { return nil }
        return uiTint(fromRed: comps[0], green: comps[1], blue: comps[2])
    }
}
