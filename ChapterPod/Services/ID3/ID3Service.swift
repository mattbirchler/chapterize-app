//
//  ID3Service.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation
import AVFoundation

enum ID3Error: LocalizedError {
    case noSourceFile
    case readFailed(Error)
    case writeFailed(Error)
    case imageConversionFailed
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .noSourceFile:
            return "No source file available"
        case .readFailed(let error):
            return "Failed to read ID3 tag: \(error.localizedDescription)"
        case .writeFailed(let error):
            return "Failed to write ID3 tag: \(error.localizedDescription)"
        case .imageConversionFailed:
            return "Failed to convert image"
        case .verificationFailed(let detail):
            return "The exported file did not read back correctly: \(detail)"
        }
    }
}

/// Reads an `Episode` out of an MP3's ID3 tag and writes one back, through
/// the in-house `ID3TagReader` and `ID3TagWriter`.
///
/// `nonisolated`: nothing here touches app state, and an export copies the
/// whole audio file, which must not happen on the main thread.
nonisolated final class ID3Service: Sendable {

    /// Chapter art is written as JPEG no larger than this on its long side.
    static let chapterImageMaxPixelSize = 512
    /// Episode art is written as JPEG no larger than this on its long side.
    static let episodeImageMaxPixelSize = 1400

    /// Frames the writer always regenerates from the model, so they are never
    /// carried over from the source tag.
    private static let rewrittenFrameIDs: Set<String> = ["TIT2", "TALB", "APIC", "CHAP", "CTOC"]

    // MARK: - Read

    func readEpisode(from url: URL) throws -> Episode {
        let tag: ID3Tag?
        do {
            tag = try ID3TagReader.readTag(fromFileAt: url)
        } catch {
            throw ID3Error.readFailed(error)
        }

        var title: String?
        var showName: String?
        var artworkData: Data?
        var chapters: [Chapter] = []
        let majorVersion = tag?.majorVersion ?? 3

        for frame in tag?.frames ?? [] {
            switch frame.id {
            case "TIT2":
                title = ID3TagReader.text(fromBody: frame.body)
            case "TALB":
                showName = ID3TagReader.text(fromBody: frame.body)
            case "APIC":
                if let picture = ID3TagReader.picture(fromBody: frame.body, majorVersion: majorVersion),
                   picture.pictureType == 3 || artworkData == nil {
                    artworkData = picture.data
                }
            case "CHAP":
                if let chapterFrame = ID3TagReader.chapter(fromBody: frame.body, majorVersion: majorVersion) {
                    chapters.append(Self.chapter(from: chapterFrame, majorVersion: majorVersion))
                }
            default:
                break
            }
        }

        chapters.sortByStartTime()

        // Get actual MP3 duration
        let asset = AVURLAsset(url: url)
        let seconds = asset.duration.seconds
        let duration = seconds.isFinite ? seconds : 0

        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        return Episode(
            title: (title?.isEmpty == false ? title : nil) ?? fallbackTitle,
            showName: showName,
            artwork: artworkData,
            duration: duration,
            chapters: chapters,
            sourceURL: url
        )
    }

    static func chapter(from frame: ID3TagReader.ChapterFrame, majorVersion: Int) -> Chapter {
        var title = "Untitled"
        var imageData: Data?
        var linkURL: URL?

        for subframe in frame.subframes {
            switch subframe.id {
            case "TIT2":
                if let text = ID3TagReader.text(fromBody: subframe.body) { title = text }
            case "APIC":
                if imageData == nil, let picture = ID3TagReader.picture(fromBody: subframe.body, majorVersion: majorVersion) {
                    imageData = picture.data
                }
            case "WXXX":
                if linkURL == nil, let (_, urlString) = ID3TagReader.userURL(fromBody: subframe.body) {
                    linkURL = URL(string: urlString)
                }
            case let id where id.hasPrefix("W"):
                if linkURL == nil, let urlString = ID3TagReader.url(fromBody: subframe.body) {
                    linkURL = URL(string: urlString)
                }
            default:
                break
            }
        }

        return Chapter(startTime: frame.startTime, title: title, imageData: imageData, linkURL: linkURL)
    }

    // MARK: - Write

    /// Exports off the main thread to a file the caller owns (a temporary
    /// file about to be handed to a file mover, say).
    @concurrent
    static func export(_ episode: Episode, toFileAt outputURL: URL) async throws {
        try ID3Service().writeEpisode(episode, to: outputURL)
    }

    /// Exports off the main thread to a place the user chose. The file is
    /// written and verified somewhere temporary first and only then moved
    /// into place, so a failed export never leaves a broken MP3 under the
    /// user's file name, and never destroys the file it was replacing.
    @concurrent
    static func export(_ episode: Episode, replacingItemAt destination: URL) async throws {
        let fm = FileManager.default
        // A folder on the destination's volume, so the final step is a rename.
        let folder = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: destination, create: true))
            ?? fm.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(destination.lastPathComponent)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ID3Error.writeFailed(error)
        }
        try ID3Service().writeEpisode(episode, to: staged)
        do {
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        } catch {
            throw ID3Error.writeFailed(error)
        }
    }

    // MARK: - Re-encoded audio

    /// Frames that describe the audio stream they were written for, and would
    /// be wrong on a re-encoded one: its length and the encoder's settings.
    private static let streamFrameIDs: Set<String> = ["TLEN", "TSSE"]

    /// Puts the tag from `oldURL` in front of freshly encoded, untagged audio
    /// and returns the file to use: `outputURL`, or `newAudioURL` itself when
    /// the old file had no tag worth carrying.
    ///
    /// Without this, converting an MP3 would quietly drop everything in its
    /// tag that the app does not model (artist, year, comments, private
    /// frames), since exports pass those through from the working file. What
    /// is left behind on purpose is whatever described the old stream: TLEN,
    /// TSSE, and Apple's iTun* comments (iTunSMPB holds the old file's exact
    /// sample count, and a stale one makes players misreport the duration).
    @concurrent
    static func carryTag(from oldURL: URL, ontoAudioAt newAudioURL: URL, to outputURL: URL) async throws -> URL {
        let oldTag: ID3Tag?
        do {
            oldTag = try ID3TagReader.readTag(fromFileAt: oldURL)
        } catch {
            throw ID3Error.readFailed(error)
        }
        guard let oldTag else { return newAudioURL }
        let frames = ID3TagWriter.passthroughFrames(from: oldTag, excluding: streamFrameIDs).filter { frame in
            guard frame.id == "COMM", let comment = ID3TagReader.comment(fromBody: frame.body) else { return true }
            return !comment.description.hasPrefix("iTun")
        }
        guard !frames.isEmpty else { return newAudioURL }
        do {
            // The encoder writes no tag, but skip one if it ever does.
            let newStart = try ID3TagReader.readTag(fromFileAt: newAudioURL)?.audioStartOffset ?? 0
            try? FileManager.default.removeItem(at: outputURL)
            try ID3TagWriter.write(frames: frames, audioFrom: newAudioURL, audioStartOffset: newStart, to: outputURL)
        } catch {
            throw ID3Error.writeFailed(error)
        }
        return outputURL
    }

    func writeEpisode(_ episode: Episode, to outputURL: URL) throws {
        guard let sourceURL = episode.sourceURL else {
            throw ID3Error.noSourceFile
        }

        print("📝 [ID3Service] Exporting '\(episode.title)' with \(episode.chapters.count) chapters")

        let sourceTag: ID3Tag?
        do {
            sourceTag = try ID3TagReader.readTag(fromFileAt: sourceURL)
        } catch {
            throw ID3Error.readFailed(error)
        }

        // Everything in the source tag that is not ours to rewrite comes
        // along: encoder settings, artist, comments (including Apple's
        // iTunSMPB gapless data, which holds the file's exact sample count;
        // without it Core Audio overestimates the duration and strict decoders
        // fail on the final packet), private frames, and so on.
        var frames: [ID3Frame] = sourceTag.map {
            ID3TagWriter.passthroughFrames(from: $0, excluding: Self.rewrittenFrameIDs)
        } ?? []

        if let artworkData = episode.artwork {
            guard let jpeg = ImageTranscoder.jpeg(from: artworkData, maxPixelSize: Self.episodeImageMaxPixelSize, quality: 0.90) else {
                throw ID3Error.imageConversionFailed
            }
            frames.append(ID3TagWriter.pictureFrame(mimeType: "image/jpeg", pictureType: 3, data: jpeg))
        }

        frames.append(ID3TagWriter.textFrame(id: "TIT2", text: episode.title))
        if let showName = episode.showName {
            frames.append(ID3TagWriter.textFrame(id: "TALB", text: showName))
        }

        var chapterIDs: [String] = []
        var chapterFrames: [ID3Frame] = []

        for (index, chapter) in episode.chapters.enumerated() {
            let elementID = "chp\(index)"
            chapterIDs.append(elementID)

            var subframes: [ID3Frame] = [ID3TagWriter.textFrame(id: "TIT2", text: chapter.title)]

            // Real JPEG bytes, resized only when needed. A chapter whose art
            // cannot be encoded fails the export rather than silently
            // shipping without it.
            var hasImage = false
            if let imageData = chapter.imageData {
                guard let jpeg = ImageTranscoder.jpeg(from: imageData, maxPixelSize: Self.chapterImageMaxPixelSize, quality: 0.85) else {
                    throw ID3Error.imageConversionFailed
                }
                subframes.append(ID3TagWriter.pictureFrame(mimeType: "image/jpeg", pictureType: 0, data: jpeg))
                hasImage = true
            }

            if let linkURL = chapter.linkURL {
                subframes.append(ID3TagWriter.userURLFrame(description: "chapter url", url: linkURL.absoluteString))
            }

            // Each chapter ends where the next begins; the last one ends at
            // the episode's end, or ten minutes on when the duration is unknown.
            let endTime: TimeInterval
            if index + 1 < episode.chapters.count {
                endTime = episode.chapters[index + 1].startTime
            } else if episode.duration > chapter.startTime {
                endTime = episode.duration
            } else {
                endTime = chapter.startTime + 600
            }

            let imageStr = hasImage ? "🖼" : ""
            let urlStr = chapter.linkURL != nil ? "🔗" : ""
            print("📝 [ID3Service]   Chapter \(index): '\(chapter.title)' @ \(TimeFormatter.string(from: chapter.startTime)) \(imageStr)\(urlStr)")

            chapterFrames.append(ID3TagWriter.chapterFrame(
                elementID: elementID, startTime: chapter.startTime, endTime: endTime, subframes: subframes
            ))
        }

        // Table of contents first: some players require CTOC before CHAP.
        if !chapterIDs.isEmpty {
            frames.append(ID3TagWriter.tableOfContentsFrame(elementID: "toc", childIDs: chapterIDs))
        }
        frames.append(contentsOf: chapterFrames)

        do {
            try ID3TagWriter.write(
                frames: frames,
                audioFrom: sourceURL,
                audioStartOffset: sourceTag?.audioStartOffset ?? 0,
                to: outputURL
            )
        } catch {
            print("📝 [ID3Service] ❌ Export failed: \(error)")
            throw ID3Error.writeFailed(error)
        }

        // Read the file back and compare it to what was asked for, so a
        // wrong export fails here instead of on a listener's device.
        let written = try readEpisode(from: outputURL)
        try Self.verify(written: written, against: episode)
        print("📝 [ID3Service] ✅ Export complete - verified \(written.chapters.count) chapters written")
    }

    /// ID3v2.3 allows only Latin-1 (0x00) and UTF-16 with BOM (0x01) for text.
    /// UTF-8 (0x03) exists only in v2.4; writing it into a v2.3 tag produced a
    /// file that strict parsers, and this app's previous reader, decoded as
    /// Latin-1 mojibake.
    static func textEncoding(for string: String) -> String.Encoding {
        ID3TagWriter.textEncoding(for: string) == .latin1 ? .isoLatin1 : .utf16
    }

    /// Compares an export read back from disk with the episode that was
    /// written. Throws `ID3Error.verificationFailed` naming the first
    /// difference.
    static func verify(written: Episode, against expected: Episode) throws {
        if written.title != expected.title {
            throw ID3Error.verificationFailed("title read back as '\(written.title)' instead of '\(expected.title)'")
        }
        if (written.artwork != nil) != (expected.artwork != nil) {
            throw ID3Error.verificationFailed(expected.artwork == nil ? "unexpected episode artwork" : "episode artwork is missing")
        }
        if written.chapters.count != expected.chapters.count {
            throw ID3Error.verificationFailed("\(written.chapters.count) of \(expected.chapters.count) chapters were written")
        }
        for (index, (got, want)) in zip(written.chapters, expected.chapters).enumerated() {
            let label = "chapter \(index + 1) ('\(want.title)')"
            if got.title != want.title {
                throw ID3Error.verificationFailed("\(label) title read back as '\(got.title)'")
            }
            if abs(got.startTime - want.startTime) > 0.002 {
                throw ID3Error.verificationFailed("\(label) start time read back as \(got.startTime)")
            }
            if (got.imageData != nil) != (want.imageData != nil) {
                throw ID3Error.verificationFailed(want.imageData == nil ? "\(label) has unexpected artwork" : "\(label) is missing its artwork")
            }
            if got.linkURL?.absoluteString != want.linkURL?.absoluteString {
                throw ID3Error.verificationFailed("\(label) link read back as '\(got.linkURL?.absoluteString ?? "none")'")
            }
        }
    }
}
