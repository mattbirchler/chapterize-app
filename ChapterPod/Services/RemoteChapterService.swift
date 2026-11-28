//
//  RemoteChapterService.swift
//  ChapterPod
//
//  Chapter markers for an episode we are streaming rather than editing. Two
//  sources, in preference order:
//
//  1. The Podcasting 2.0 `<podcast:chapters>` JSON document, when the feed
//     publishes one. A few KB, authoritative, no guessing.
//  2. ID3 CHAP frames read off the remote MP3. ID3v2 tags live at the *head*
//     of the file, so a Range request for the declared tag length gets the
//     chapters without pulling down a 90MB episode. This is what Chapterize
//     itself writes, so a published episode's chapters show up here.
//
//  Every failure path returns an empty list: no chapters is a normal outcome
//  (most feeds have none) and never worth surfacing as an error.
//

import Foundation
import os

enum RemoteChapterService {

    /// Hard ceiling on the ID3 tag we will pull down. Chapter artwork is what
    /// makes tags big; past this the download stops being a cheap side effect
    /// of hitting play.
    static let maxTagBytes = 12 * 1024 * 1024

    /// Extra bytes fetched past the tag so the temp file still opens as an MP3
    /// rather than a bare tag with no audio frames behind it.
    private static let audioSlackBytes = 16 * 1024

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "ChapterPod",
        category: "RemoteChapterService"
    )

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    // MARK: - Entry point

    /// Best available chapters for a feed episode, or an empty array.
    static func chapters(for episode: FeedEpisode) async -> [Chapter] {
        if let chaptersURL = episode.chaptersURL, let url = URL(string: chaptersURL) {
            let parsed = await chaptersFromJSONDocument(at: url)
            if !parsed.isEmpty { return parsed }
        }
        if let audioURL = episode.episodeURL, let url = URL(string: audioURL) {
            return await chaptersFromID3Tag(at: url)
        }
        return []
    }

    // MARK: - Podcasting 2.0 JSON

    private static func chaptersFromJSONDocument(at url: URL) async -> [Chapter] {
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            return try parseChaptersJSON(data)
        } catch {
            logger.info("Chapters JSON unavailable at \(url.absoluteString): \(error.localizedDescription)")
            return []
        }
    }

    /// Podcasting 2.0 chapters document. Pure, so it is unit-testable without
    /// networking.
    static func parseChaptersJSON(_ data: Data) throws -> [Chapter] {
        let document = try JSONDecoder().decode(ChaptersDocument.self, from: data)
        return document.chapters
            // `toc: false` marks a segment the publisher does not want listed.
            .filter { $0.toc ?? true }
            .map {
                Chapter(
                    startTime: $0.startTime,
                    title: ($0.title?.trimmingCharacters(in: .whitespacesAndNewlines)).nonEmpty ?? "Untitled",
                    linkURL: $0.url.flatMap(URL.init(string:))
                )
            }
            .sorted { $0.startTime < $1.startTime }
    }

    private struct ChaptersDocument: Decodable {
        struct Entry: Decodable {
            let startTime: TimeInterval
            let title: String?
            let url: String?
            let toc: Bool?
        }
        let chapters: [Entry]
    }

    // MARK: - ID3 over HTTP Range

    private static func chaptersFromID3Tag(at url: URL) async -> [Chapter] {
        do {
            // Probe first: this both reads the 10-byte tag header and tells us
            // whether the server honors Range at all. If it does not, bail
            // rather than pull down the whole episode for a chapter list.
            guard let header = try await fetchHeaderIfRangeSupported(url) else {
                logger.info("Range requests unsupported at \(url.absoluteString); skipping ID3 chapters")
                return []
            }
            guard let tagLength = id3TagLength(fromHeader: header) else { return [] }
            guard tagLength <= maxTagBytes else {
                logger.info("ID3 tag of \(tagLength) bytes exceeds the fetch ceiling; skipping")
                return []
            }

            let data = try await fetchRange(url, upTo: tagLength + audioSlackBytes)
            guard data.count >= tagLength else { return [] }
            return try await parseChapterFrames(from: data)
        } catch {
            logger.info("ID3 chapter read failed for \(url.absoluteString): \(error.localizedDescription)")
            return []
        }
    }

    /// Total byte length of the ID3v2 tag described by a 10-byte header, or nil
    /// when the bytes are not an ID3v2 tag. Sizes are sync-safe (7 bits per
    /// byte); the v2.4 footer flag adds a trailing 10 bytes.
    static func id3TagLength(fromHeader header: Data) -> Int? {
        let bytes = [UInt8](header)
        guard bytes.count >= 10 else { return nil }
        guard bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return nil }  // "ID3"
        guard bytes[3] != 0xFF, bytes[4] != 0xFF else { return nil }                    // version

        let sizeBytes = bytes[6...9]
        guard sizeBytes.allSatisfy({ $0 < 0x80 }) else { return nil }                   // sync-safe
        let size = sizeBytes.reduce(0) { ($0 << 7) | Int($1) }

        let hasFooter = bytes[5] & 0x10 != 0
        return 10 + size + (hasFooter ? 10 : 0)
    }

    /// Fetch the ID3 header, returning nil when the server ignored our Range
    /// header. Streams the response so a server answering `200 OK` with the
    /// whole episode is cancelled after ten bytes instead of downloaded.
    private static func fetchHeaderIfRangeSupported(_ url: URL) async throws -> Data? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-9", forHTTPHeaderField: "Range")

        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            stream.task.cancel()
            return nil
        }

        var header = Data()
        for try await byte in stream {
            header.append(byte)
            if header.count == 10 { break }
        }
        stream.task.cancel()
        return header.count == 10 ? header : nil
    }

    private static func fetchRange(_ url: URL, upTo byteCount: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-\(byteCount - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    /// Parse CHAP frames out of a downloaded tag. Deliberately ignores chapter
    /// artwork: the player card never shows it, and the picture bytes are
    /// simply left where they are in the buffer.
    @concurrent
    private nonisolated static func parseChapterFrames(from data: Data) async throws -> [Chapter] {
        guard let tag = try ID3TagReader.readTag(from: data) else { return [] }
        return tag.frames
            .filter { $0.id == "CHAP" }
            .compactMap { ID3TagReader.chapter(fromBody: $0.body, majorVersion: tag.majorVersion) }
            .map { frame in
                var title = "Untitled"
                var linkURL: URL?
                for subframe in frame.subframes {
                    switch subframe.id {
                    case "TIT2":
                        if let text = ID3TagReader.text(fromBody: subframe.body) { title = text }
                    case "WXXX":
                        if linkURL == nil, let (_, url) = ID3TagReader.userURL(fromBody: subframe.body) {
                            linkURL = URL(string: url)
                        }
                    case let id where id.hasPrefix("W"):
                        if linkURL == nil, let url = ID3TagReader.url(fromBody: subframe.body) {
                            linkURL = URL(string: url)
                        }
                    default:
                        break
                    }
                }
                return Chapter(startTime: frame.startTime, title: title, linkURL: linkURL)
            }
            .sorted { $0.startTime < $1.startTime }
    }
}

private extension Optional where Wrapped == String {
    /// nil when nil or empty, so an empty chapter title falls through to the
    /// placeholder rather than rendering as a blank row.
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
