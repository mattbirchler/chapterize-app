//
//  ImageTranscoder.swift
//  ChapterPod
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image resizing and JPEG encoding through ImageIO, which is exact about
/// pixel dimensions on every platform. The AppKit path this replaces drew
/// into an `NSImage` under `lockFocus`, which renders at the screen's backing
/// scale, so a "512 pixel" chapter image came out at 1024 pixels on a Retina
/// Mac, and the result was then re-encoded as PNG by the tag library anyway.
nonisolated enum ImageTranscoder {

    struct Info: Equatable {
        var pixelWidth: Int
        var pixelHeight: Int
        var isJPEG: Bool
    }

    static func info(of data: Data) -> Info? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return Info(pixelWidth: width, pixelHeight: height, isJPEG: UTType(type as String) == .jpeg)
    }

    /// JPEG bytes no larger than `maxPixelSize` on the long side. Bytes that
    /// already are a JPEG within that size are returned untouched, so a
    /// picture the user supplied at the right size never suffers a second
    /// generation of compression. Returns nil when the data is not an image.
    static func jpeg(from data: Data, maxPixelSize: Int, quality: CGFloat) -> Data? {
        guard let info = info(of: data) else { return nil }
        if info.isJPEG, max(info.pixelWidth, info.pixelHeight) <= maxPixelSize {
            return data
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCache: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpegData(from: image, quality: quality)
    }

    static func jpegData(from image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
