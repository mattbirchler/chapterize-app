//
//  ArtworkThumbnailStoreTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@testable import Chapterize

struct ArtworkThumbnailStoreTests {

    /// Draws a solid-color image of the given pixel size and encodes it as PNG.
    private func pngData(width: Int, height: Int, red: CGFloat = 0.2) -> Data {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: red, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!

        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    // MARK: - Decoding

    @Test func decodesValidImageData() {
        let data = pngData(width: 100, height: 100)
        #expect(ArtworkThumbnailStore.decodeThumbnail(from: data, maxPixelSize: 240) != nil)
    }

    @Test func downsamplesLargeImagesPreservingAspectRatio() {
        let data = pngData(width: 1000, height: 500)
        let image = ArtworkThumbnailStore.decodeThumbnail(from: data, maxPixelSize: 240)
        #expect(image?.size.width == 240)
        #expect(image?.size.height == 120)
    }

    @Test func doesNotUpscaleSmallImages() {
        let data = pngData(width: 100, height: 80)
        let image = ArtworkThumbnailStore.decodeThumbnail(from: data, maxPixelSize: 240)
        #expect(image?.size.width == 100)
        #expect(image?.size.height == 80)
    }

    @Test func returnsNilForNonImageData() {
        let garbage = Data("definitely not an image".utf8)
        #expect(ArtworkThumbnailStore.decodeThumbnail(from: garbage, maxPixelSize: 240) == nil)
        #expect(ArtworkThumbnailStore.decodeThumbnail(from: Data(), maxPixelSize: 240) == nil)
    }

    // MARK: - Caching

    @Test func cachesDecodedThumbnailsByBytes() async {
        let data = pngData(width: 300, height: 300)
        let first = await ArtworkThumbnailStore.thumbnail(for: data)
        let second = await ArtworkThumbnailStore.thumbnail(for: data)
        #expect(first != nil)
        #expect(first === second)

        // A separate Data instance with equal bytes hits the same entry.
        let copy = Data(data)
        let third = await ArtworkThumbnailStore.thumbnail(for: copy)
        #expect(first === third)
    }

    @Test func cachedThumbnailIsAvailableSynchronouslyAfterDecode() async {
        let data = pngData(width: 50, height: 50, red: 0.4)
        #expect(ArtworkThumbnailStore.cachedThumbnail(for: data) == nil)
        let decoded = await ArtworkThumbnailStore.thumbnail(for: data)
        #expect(ArtworkThumbnailStore.cachedThumbnail(for: data) === decoded)
    }

    @Test func distinctImageBytesGetDistinctEntries() async {
        let a = await ArtworkThumbnailStore.thumbnail(for: pngData(width: 60, height: 60, red: 0.1))
        let b = await ArtworkThumbnailStore.thumbnail(for: pngData(width: 60, height: 60, red: 0.9))
        #expect(a != nil)
        #expect(b != nil)
        #expect(a !== b)
    }

    @Test func garbageDataIsNotCached() async {
        let garbage = Data("still not an image".utf8)
        let result = await ArtworkThumbnailStore.thumbnail(for: garbage)
        #expect(result == nil)
        #expect(ArtworkThumbnailStore.cachedThumbnail(for: garbage) == nil)
    }
}
