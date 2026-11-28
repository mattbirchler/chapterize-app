//
//  ID3TagWriter.swift
//  ChapterPod
//

import Foundation

/// Builds ID3v2.3 tags from raw frames and writes them in front of an audio
/// stream. The counterpart of `ID3TagReader`; together they replace the
/// third-party tag library the app used to depend on.
///
/// v2.3 rather than v2.4 because it is what every podcast client reads, and
/// v2.4's sync-safe frame sizes are the thing several parsers get wrong.
/// Text is Latin-1 when it fits and UTF-16 with a byte order mark otherwise,
/// which are the only two encodings v2.3 defines. Picture bytes are written
/// exactly as given. Nothing is unsynchronised, compressed or encrypted.
nonisolated enum ID3TagWriter {

    static let majorVersion: UInt8 = 3

    // MARK: - Frames

    /// A T*** text frame (not TXXX).
    static func textFrame(id: String, text: String) -> ID3Frame {
        ID3Frame(id: id, body: encodedText(text, terminated: false))
    }

    /// TXXX: user-defined text with a description.
    static func userTextFrame(description: String, value: String) -> ID3Frame {
        let encoding = textEncoding(for: description + value)
        return ID3Frame(id: "TXXX", body: [encoding.byte]
            + encode(description, encoding: encoding, terminated: true)
            + encode(value, encoding: encoding, terminated: false))
    }

    /// COMM: encoding, 3-letter language, terminated description, text.
    static func commentFrame(language: String, description: String, text: String) -> ID3Frame {
        ID3Frame(id: "COMM", body: languageTextBody(language: language, description: description, text: text))
    }

    /// USLT: same layout as COMM.
    static func lyricsFrame(language: String, description: String, text: String) -> ID3Frame {
        ID3Frame(id: "USLT", body: languageTextBody(language: language, description: description, text: text))
    }

    /// WXXX: encoding, terminated description, Latin-1 URL. Some podcast
    /// apps require a non-empty description.
    static func userURLFrame(description: String, url: String) -> ID3Frame {
        let encoding = textEncoding(for: description)
        return ID3Frame(id: "WXXX", body: [encoding.byte]
            + encode(description, encoding: encoding, terminated: true)
            + latin1Bytes(url))
    }

    /// APIC with the picture bytes stored verbatim.
    static func pictureFrame(mimeType: String, pictureType: UInt8, description: String = "", data: Data) -> ID3Frame {
        let encoding = textEncoding(for: description)
        return ID3Frame(id: "APIC", body: [encoding.byte]
            + latin1Bytes(mimeType) + [0]
            + [pictureType]
            + encode(description, encoding: encoding, terminated: true)
            + [UInt8](data))
    }

    /// CHAP: Latin-1 element id, start and end in milliseconds, byte offsets
    /// left unset, then the chapter's own frames.
    static func chapterFrame(elementID: String, startTime: TimeInterval, endTime: TimeInterval, subframes: [ID3Frame]) -> ID3Frame {
        var body = latin1Bytes(elementID) + [0]
        body += bigEndian32(UInt32(clamping: Int64((startTime * 1000).rounded())))
        body += bigEndian32(UInt32(clamping: Int64((endTime * 1000).rounded())))
        body += [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        for subframe in subframes { body += frameBytes(subframe) }
        return ID3Frame(id: "CHAP", body: body)
    }

    /// CTOC: a top-level, ordered table of contents listing the chapter ids.
    static func tableOfContentsFrame(elementID: String, childIDs: [String]) -> ID3Frame {
        var body = latin1Bytes(elementID) + [0]
        body += [0x03]   // top-level, ordered
        body += [UInt8(clamping: childIDs.count)]
        for child in childIDs { body += latin1Bytes(child) + [0] }
        return ID3Frame(id: "CTOC", body: body)
    }

    // MARK: - Pass-through

    /// Identifiers that can be copied byte for byte from a v2.2 or v2.4 tag
    /// because their bodies carry no text encoding byte.
    private static let encodingFreeIDs: Set<String> = ["PRIV", "UFID", "PCNT", "POPM", "MCDI", "TSSE"]

    /// Frames from a source tag that should survive a rewrite, re-encoded for
    /// v2.3 where the source version differs. Frames whose ids are in
    /// `excluding` are dropped (the caller writes its own). A v2.3 source
    /// passes everything else through untouched; v2.2 and v2.4 sources have
    /// their text-bearing frames re-encoded and only encoding-free frames
    /// copied raw, since the versions disagree on encodings and layouts.
    static func passthroughFrames(from tag: ID3Tag, excluding: Set<String>) -> [ID3Frame] {
        tag.frames.compactMap { frame -> ID3Frame? in
            guard frame.id.count == 4, !excluding.contains(frame.id) else { return nil }
            switch frame.id {
            case "TXXX":
                guard let first = frame.body.first, let encoding = ID3TagReader.textEncoding(forByte: first),
                      let (description, rest) = ID3TagReader.splitTerminatedString(Array(frame.body.dropFirst()), encoding: encoding),
                      let value = ID3TagReader.decode(rest, encoding: encoding) else { return nil }
                return userTextFrame(description: description, value: value)
            case let id where id.hasPrefix("T"):
                guard let text = ID3TagReader.text(fromBody: frame.body) else { return nil }
                return textFrame(id: id, text: text)
            case "COMM", "USLT":
                guard let comment = ID3TagReader.comment(fromBody: frame.body) else { return nil }
                return frame.id == "COMM"
                    ? commentFrame(language: comment.language, description: comment.description, text: comment.text)
                    : lyricsFrame(language: comment.language, description: comment.description, text: comment.text)
            case "WXXX":
                guard let (description, url) = ID3TagReader.userURL(fromBody: frame.body) else { return nil }
                return userURLFrame(description: description, url: url)
            default:
                if tag.majorVersion == 3 || frame.id.hasPrefix("W") || encodingFreeIDs.contains(frame.id) {
                    return frame
                }
                return nil
            }
        }
    }

    // MARK: - Bytes

    static func frameBytes(_ frame: ID3Frame) -> [UInt8] {
        latin1Bytes(frame.id) + bigEndian32(UInt32(clamping: frame.body.count)) + [0, 0] + frame.body
    }

    /// A complete tag: 10-byte header, frames, no padding.
    static func tagBytes(frames: [ID3Frame]) -> [UInt8] {
        let body = frames.flatMap(frameBytes)
        let size = body.count
        return Array("ID3".utf8) + [majorVersion, 0, 0]
            + [UInt8((size >> 21) & 0x7F), UInt8((size >> 14) & 0x7F), UInt8((size >> 7) & 0x7F), UInt8(size & 0x7F)]
            + body
    }

    /// Writes the tag followed by the source file's audio, streamed from
    /// `audioStartOffset` (the end of the source's own tag, or 0 when it has
    /// none) so the first MPEG frame arrives intact and no second copy of the
    /// audio is ever made.
    static func write(frames: [ID3Frame], audioFrom sourceURL: URL, audioStartOffset: UInt64, to outputURL: URL) throws {
        let tag = tagBytes(frames: frames)
        let fm = FileManager.default
        try? fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: outputURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }

        try output.write(contentsOf: Data(tag))
        try input.seek(toOffset: audioStartOffset)
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
    }

    // MARK: - Text

    enum TextEncoding {
        case latin1
        case utf16

        var byte: UInt8 {
            switch self {
            case .latin1: return 0x00
            case .utf16: return 0x01
            }
        }
    }

    /// Latin-1 when every character fits, otherwise UTF-16: the only two
    /// encodings ID3v2.3 defines.
    static func textEncoding(for text: String) -> TextEncoding {
        text.canBeConverted(to: .isoLatin1) ? .latin1 : .utf16
    }

    /// Encoding byte followed by the text, optionally terminated.
    static func encodedText(_ text: String, terminated: Bool) -> [UInt8] {
        let encoding = textEncoding(for: text)
        return [encoding.byte] + encode(text, encoding: encoding, terminated: terminated)
    }

    static func encode(_ text: String, encoding: TextEncoding, terminated: Bool) -> [UInt8] {
        switch encoding {
        case .latin1:
            return latin1Bytes(text) + (terminated ? [0] : [])
        case .utf16:
            return [0xFE, 0xFF] + [UInt8](text.data(using: .utf16BigEndian) ?? Data()) + (terminated ? [0, 0] : [])
        }
    }

    private static func languageTextBody(language: String, description: String, text: String) -> [UInt8] {
        let encoding = textEncoding(for: description + text)
        var lang = latin1Bytes(language)
        if lang.count != 3 { lang = Array("eng".utf8) }
        return [encoding.byte] + lang
            + encode(description, encoding: encoding, terminated: true)
            + encode(text, encoding: encoding, terminated: false)
    }

    /// Latin-1 bytes, with anything outside the repertoire replaced by "?"
    /// rather than dropped. Only used for values the spec fixes as Latin-1
    /// (identifiers, MIME types, URLs, languages).
    static func latin1Bytes(_ string: String) -> [UInt8] {
        if let data = string.data(using: .isoLatin1) { return [UInt8](data) }
        return [UInt8](string.data(using: .isoLatin1, allowLossyConversion: true) ?? Data())
    }

    private static func bigEndian32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}
