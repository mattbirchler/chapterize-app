//
//  ArtworkColorExtractorTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import SwiftUI
@testable import Chapterize

struct ArtworkColorExtractorTests {

    // MARK: - HSB conversion

    @Test func hsbOfPureRed() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 1, green: 0, blue: 0)
        #expect(abs(hsb.hue - 0) < 0.001)
        #expect(abs(hsb.saturation - 1) < 0.001)
        #expect(abs(hsb.brightness - 1) < 0.001)
    }

    @Test func hsbOfPureBlue() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0, green: 0, blue: 1)
        #expect(abs(hsb.hue - 2.0 / 3.0) < 0.001)
        #expect(abs(hsb.saturation - 1) < 0.001)
        #expect(abs(hsb.brightness - 1) < 0.001)
    }

    @Test func hsbOfMidGrayHasZeroSaturation() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0.5, green: 0.5, blue: 0.5)
        #expect(hsb.saturation == 0)
        #expect(abs(hsb.brightness - 0.5) < 0.001)
    }

    @Test func hsbOfBlackIsZeroBrightness() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0, green: 0, blue: 0)
        #expect(hsb.saturation == 0)
        #expect(hsb.brightness == 0)
    }

    @Test func hsbOfPureGreen() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0, green: 1, blue: 0)
        #expect(abs(hsb.hue - 1.0 / 3.0) < 0.001)
        #expect(abs(hsb.saturation - 1) < 0.001)
        #expect(abs(hsb.brightness - 1) < 0.001)
    }

    @Test func hsbWrapsNegativeHue() {
        // Red-dominant with more blue than green lands past the wraparound.
        let hsb = ArtworkColorExtractor.hsb(fromRed: 1, green: 0, blue: 0.5)
        #expect(abs(hsb.hue - 11.0 / 12.0) < 0.001)
    }

    // MARK: - UI clamp

    @Test func clampRaisesLowSaturation() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 0.05, brightness: 0.5, darkScheme: true)
        #expect(c.saturation == 0.25)
    }

    @Test func clampCapsHighSaturation() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 1.0, brightness: 0.5, darkScheme: true)
        #expect(c.saturation == 0.85)
    }

    @Test func clampBrightnessDarkScheme() {
        // Near-black comes up to the floor, near-white comes down to the cap.
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.1, darkScheme: true).brightness == 0.55)
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 1.0, darkScheme: true).brightness == 0.80)
    }

    @Test func clampBrightnessLightScheme() {
        // Light mode wants a darker color for contrast on white backgrounds.
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.1, darkScheme: false).brightness == 0.35)
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 1.0, darkScheme: false).brightness == 0.60)
    }

    @Test func clampLeavesMidValuesAlone() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.6, darkScheme: true)
        #expect(c.saturation == 0.5)
        #expect(c.brightness == 0.6)
    }

    // MARK: - Dominant color selection

    private func dominantHSB(from data: Data) -> (hue: Double, saturation: Double, brightness: Double)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let color = ArtworkColorExtractor.dominantColor(from: image),
              let comps = color.components, comps.count >= 3 else { return nil }
        return ArtworkColorExtractor.hsb(fromRed: comps[0], green: comps[1], blue: comps[2])
    }

    @Test func dominantColorKeepsBoldLogoOnWhiteBackground() {
        // A small saturated red mark on a white field must come out red, not
        // the washed-out pink a whole-image average would give.
        let data = TestImages.regionsPNG(
            background: (red: 1, green: 1, blue: 1),
            regions: [(rect: CGRect(x: 12, y: 12, width: 8, height: 8), red: 0.9, green: 0.05, blue: 0.05)]
        )
        let hsb = dominantHSB(from: data)!
        #expect(hsb.hue < 0.05 || hsb.hue > 0.95)
        #expect(hsb.saturation > 0.7)
    }

    @Test func dominantColorPicksMajorityHueNotBlend() {
        // Blue covers more area than red; the result must be blue, not the
        // purple midpoint of the two.
        let data = TestImages.regionsPNG(
            background: (red: 1, green: 1, blue: 1),
            regions: [
                (rect: CGRect(x: 0, y: 0, width: 32, height: 18), red: 0.05, green: 0.1, blue: 0.9),
                (rect: CGRect(x: 0, y: 20, width: 32, height: 10), red: 0.9, green: 0.05, blue: 0.05)
            ]
        )
        let hsb = dominantHSB(from: data)!
        #expect(abs(hsb.hue - 2.0 / 3.0) < 0.05)
        #expect(hsb.saturation > 0.7)
    }

    @Test func dominantColorFallsBackToAverageForGrayscaleArt() {
        let data = TestImages.solidPNG(red: 0.5, green: 0.5, blue: 0.5)
        let hsb = dominantHSB(from: data)!
        #expect(hsb.saturation < 0.05)
        #expect(abs(hsb.brightness - 0.5) < 0.05)
    }

    // MARK: - uiTint

    @Test func uiTintNilForNilData() {
        #expect(ArtworkColorExtractor.uiTint(for: nil) == nil)
    }

    @Test func uiTintNilForGarbageData() {
        #expect(ArtworkColorExtractor.uiTint(for: Data([0x00, 0x01, 0x02])) == nil)
    }

    @Test func uiTintFromSolidArtworkHasDistinctSchemeVariants() {
        let data = TestImages.solidPNG(red: 0.1, green: 0.3, blue: 0.9)
        let tint = ArtworkColorExtractor.uiTint(for: data)
        #expect(tint != nil)
        // Brightness clamps differ per scheme, so the variants must differ.
        #expect(tint?.light != tint?.dark)
    }

    @Test func uiTintResolvesPerScheme() {
        let data = TestImages.solidPNG(red: 0.9, green: 0.2, blue: 0.1)
        let tint = ArtworkColorExtractor.uiTint(for: data)!
        #expect(tint.resolved(for: .light) == tint.light)
        #expect(tint.resolved(for: .dark) == tint.dark)
    }
}

// MARK: - Shared test image helper (used by later tint tests too)

enum TestImages {
    /// An 8x8 PNG of a single solid color.
    static func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let size = 8
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let image = context.makeImage()!
        return pngData(from: image)
    }

    /// A 32x32 PNG: solid background with colored rectangles painted on top.
    /// 32x32 matches the extractor's sample size, so regions map 1:1 to
    /// sampled pixels with no interpolation blending.
    static func regionsPNG(
        background: (red: CGFloat, green: CGFloat, blue: CGFloat),
        regions: [(rect: CGRect, red: CGFloat, green: CGFloat, blue: CGFloat)]
    ) -> Data {
        let size = 32
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: background.red, green: background.green, blue: background.blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        for region in regions {
            context.setFillColor(CGColor(srgbRed: region.red, green: region.green, blue: region.blue, alpha: 1))
            context.fill(region.rect)
        }
        return pngData(from: context.makeImage()!)
    }

    private static func pngData(from image: CGImage) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
