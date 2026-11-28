//
//  ArtworkThumbnailStore.swift
//  ChapterPod
//
//  Chapter artwork arrives as raw image bytes on the Chapter model. Decoding
//  those bytes into a full-size image inside a row body is what made the
//  chapter list stutter: every scroll or re-render paid a synchronous
//  main-thread JPEG decode per visible row. This store decodes once, off the
//  main thread, downsampled to thumbnail size, and caches the result keyed by
//  the image bytes themselves.
//

import Foundation
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

nonisolated enum ArtworkThumbnailStore {
    /// Chapter thumbnails render at 22-44pt; 240px covers 3x displays with
    /// room to spare while staying tiny next to the 512px stored artwork.
    static let maxPixelSize = 240

    private static let cache: NSCache<NSData, PlatformImage> = {
        let cache = NSCache<NSData, PlatformImage>()
        cache.countLimit = 400
        return cache
    }()

    /// Synchronous cache lookup, safe from any thread. Rows use this so
    /// artwork that has decoded once renders immediately with no placeholder
    /// flash. Keying by NSData is cheap: its hash reads a few bytes, and a
    /// row's Data shares backing storage across renders so equality
    /// short-circuits on identity.
    static func cachedThumbnail(for data: Data) -> PlatformImage? {
        cache.object(forKey: data as NSData)
    }

    /// Decode a downsampled thumbnail off the main thread and cache it.
    /// Returns nil only when the bytes are not decodable as an image.
    @concurrent
    static func thumbnail(for data: Data) async -> PlatformImage? {
        if let cached = cache.object(forKey: data as NSData) {
            return cached
        }
        guard let thumbnail = decodeThumbnail(from: data, maxPixelSize: maxPixelSize) else {
            return nil
        }
        cache.setObject(thumbnail, forKey: data as NSData)
        return thumbnail
    }

    /// ImageIO thumbnail decode: never inflates the full-size bitmap when the
    /// source is larger than maxPixelSize, and never upscales a smaller one.
    static func decodeThumbnail(from data: Data, maxPixelSize: Int) -> PlatformImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            return nil
        }
        #if os(macOS)
        return PlatformImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #else
        return PlatformImage(cgImage: cgImage)
        #endif
    }
}
