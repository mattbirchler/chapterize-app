//
//  ID3TagReader.swift
//  ChapterPod
//

import Foundation

/// One ID3v2 frame as it sits in a tag: its identifier and raw body bytes.
/// v2.2 three-character identifiers are mapped to their v2.3 equivalents
/// where one exists (TT2 becomes TIT2, PIC becomes APIC) so callers can
/// switch on a single spelling.
nonisolated struct ID3Frame: Equatable {
    var id: String
    var body: [UInt8]
}

/// A parsed ID3v2 tag: frames plus where the audio starts.
nonisolated struct ID3Tag {
    var majorVersion: Int
    var frames: [ID3Frame]
    /// File offset of the first byte after the tag (and its footer, if any).
    /// This is where the MPEG audio begins.
    var audioStartOffset: UInt64
}

/// Read-only ID3v2 parser that works on raw bytes and hands back raw bytes.
///
/// It exists because the app's chapters, titles and artwork must survive
/// exactly: images come back as the bytes that were stored, not a decoded
/// and re-encoded copy, and text is decoded from the encoding byte the writer
/// actually used. It handles the parts of the spec real podcast files hit:
/// v2.2, v2.3 and v2.4 tags, the extended header, tag-level and frame-level
/// unsynchronisation, the v2.4 footer, padding, and frame flags that add a
/// grouping byte or data-length indicator. Compressed and encrypted frames
/// are skipped. Encoding byte 3 (UTF-8) is accepted in every version, since
/// earlier versions of this app wrote it inside v2.3 tags.
nonisolated enum ID3TagReader {

    enum ReadError: Error {
        case cannotOpen
        case corruptHeader
    }

    // MARK: - Tag

    /// The tag at the head of the file, or nil when the file has none.
    static func readTag(fromFileAt url: URL) throws -> ID3Tag? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw ReadError.cannotOpen }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 10), header.count == 10 else { return nil }
        guard let expected = try tagDeclaration(inHeader: [UInt8](header)) else { return nil }
        let tagData = (try? handle.read(upToCount: expected.tagSize)) ?? Data()
        return parse(header: [UInt8](header), tagBytes: [UInt8](tagData))
    }

    /// The tag at the head of an in-memory buffer (a Range-fetched file
    /// prefix, say), or nil when the bytes do not start with one.
    static func readTag(from data: Data) throws -> ID3Tag? {
        guard data.count >= 10 else { return nil }
        let header = [UInt8](data.prefix(10))
        guard let expected = try tagDeclaration(inHeader: header) else { return nil }
        let end = min(data.count, 10 + expected.tagSize)
        return parse(header: header, tagBytes: [UInt8](data[10 ..< end]))
    }

    /// What a 10-byte header promises, or nil when it is not an ID3v2 header.
    private static func tagDeclaration(inHeader head: [UInt8]) throws -> (majorVersion: Int, tagSize: Int)? {
        guard head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 else { return nil }   // "ID3"
        let majorVersion = Int(head[3])
        guard (2...4).contains(majorVersion), head[6...9].allSatisfy({ $0 & 0x80 == 0 }) else {
            throw ReadError.corruptHeader
        }
        return (majorVersion, syncSafeInt(head[6], head[7], head[8], head[9]))
    }

    private static func parse(header head: [UInt8], tagBytes: [UInt8]) -> ID3Tag {
        let majorVersion = Int(head[3])
        let flags = head[5]
        let tagSize = syncSafeInt(head[6], head[7], head[8], head[9])
        let hasFooter = majorVersion == 4 && flags & 0x10 != 0
        let audioStart = UInt64(10 + tagSize + (hasFooter ? 10 : 0))

        guard tagSize > 0, !tagBytes.isEmpty else {
            return ID3Tag(majorVersion: majorVersion, frames: [], audioStartOffset: audioStart)
        }

        var bytes = tagBytes
        // v2.2 uses 0x40 for compression, which nothing supports; the frames
        // are unreadable, but the audio offset is still right.
        if majorVersion == 2, flags & 0x40 != 0 {
            return ID3Tag(majorVersion: majorVersion, frames: [], audioStartOffset: audioStart)
        }
        if flags & 0x80 != 0 {
            bytes = removingUnsynchronization(bytes)
        }
        if flags & 0x40 != 0, majorVersion >= 3 {
            bytes = skippingExtendedHeader(bytes, majorVersion: majorVersion)
        }

        let frames = frames(inTagBytes: bytes, majorVersion: majorVersion)
        return ID3Tag(majorVersion: majorVersion, frames: frames, audioStartOffset: audioStart)
    }

    /// Walks a frames region (everything after the tag header and extended
    /// header, already de-unsynchronised at the tag level if the tag said so).
    static func frames(inTagBytes bytes: [UInt8], majorVersion: Int) -> [ID3Frame] {
        let idSize = majorVersion == 2 ? 3 : 4
        let headerSize = majorVersion == 2 ? 6 : 10

        var frames: [ID3Frame] = []
        var pos = 0

        while pos + headerSize <= bytes.count {
            // A zero byte where a frame ID should start means padding.
            if bytes[pos] == 0 { break }

            let idBytes = bytes[pos ..< pos + idSize]
            guard idBytes.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) }),
                  let rawID = String(bytes: idBytes, encoding: .isoLatin1) else { break }
            let frameSize = frameBodySize(bytes: bytes, framePos: pos, idSize: idSize, majorVersion: majorVersion)
            guard frameSize > 0, pos + headerSize + frameSize <= bytes.count else { break }

            var body = Array(bytes[(pos + headerSize) ..< (pos + headerSize + frameSize)])
            var usable = true
            if majorVersion >= 3 {
                let formatFlags = bytes[pos + idSize + 5]
                if majorVersion == 3 {
                    // v2.3: 0x80 compression, 0x40 encryption, 0x20 grouping identity.
                    if formatFlags & 0xC0 != 0 { usable = false }
                    if formatFlags & 0x20 != 0, !body.isEmpty { body.removeFirst() }
                } else {
                    // v2.4: 0x40 grouping, 0x08 compression, 0x04 encryption,
                    // 0x02 unsynchronisation, 0x01 data length indicator.
                    if formatFlags & 0x0C != 0 { usable = false }
                    if formatFlags & 0x40 != 0, !body.isEmpty { body.removeFirst() }
                    if formatFlags & 0x01 != 0, body.count >= 4 { body.removeFirst(4) }
                    if formatFlags & 0x02 != 0 { body = removingUnsynchronization(body) }
                }
            }

            if usable {
                frames.append(ID3Frame(id: normalizedID(rawID, majorVersion: majorVersion), body: body))
            }
            pos += headerSize + frameSize
        }

        return frames
    }

    // MARK: - Frame bodies

    /// Text of a T*** frame (encoding byte, then text). Trailing terminators
    /// are dropped; a v2.4 frame with several NUL-separated strings yields the
    /// first.
    static func text(fromBody body: [UInt8]) -> String? {
        guard let first = body.first, let encoding = textEncoding(forByte: first) else { return nil }
        let content = Array(body.dropFirst())
        if let (string, _) = splitTerminatedString(content, encoding: encoding) {
            return string
        }
        return decode(content, encoding: encoding)
    }

    /// A W*** URL frame other than WXXX: just a Latin-1 string.
    static func url(fromBody body: [UInt8]) -> String? {
        let trimmed = body.split(separator: 0, maxSplits: 1, omittingEmptySubsequences: false).first ?? body[...]
        return String(bytes: trimmed, encoding: .isoLatin1)
    }

    /// A WXXX frame: encoding byte, terminated description, Latin-1 URL.
    static func userURL(fromBody body: [UInt8]) -> (description: String, url: String)? {
        guard let first = body.first, let encoding = textEncoding(forByte: first) else { return nil }
        let content = Array(body.dropFirst())
        guard let (description, rest) = splitTerminatedString(content, encoding: encoding) else { return nil }
        guard let urlString = url(fromBody: rest) else { return nil }
        return (description, urlString)
    }

    struct Picture: Equatable {
        var mimeType: String
        var pictureType: UInt8
        var description: String
        var data: Data
    }

    /// An APIC frame (or a v2.2 PIC frame, whose 3-character image format is
    /// mapped to a MIME type). The image bytes come back untouched.
    static func picture(fromBody body: [UInt8], majorVersion: Int) -> Picture? {
        guard body.count >= 4, let encoding = textEncoding(forByte: body[0]) else { return nil }
        var pos = 1
        let mimeType: String
        if majorVersion == 2 {
            guard body.count >= 5 else { return nil }
            let format = String(bytes: body[1...3], encoding: .isoLatin1)?.uppercased() ?? ""
            mimeType = format == "PNG" ? "image/png" : (format == "JPG" ? "image/jpeg" : "image/\(format.lowercased())")
            pos = 4
        } else {
            guard let (mime, _) = splitTerminatedString(Array(body[1...]), encoding: .isoLatin1) else { return nil }
            mimeType = mime
            pos = 1 + mime.utf8.count + 1
        }
        guard pos < body.count else { return nil }
        let pictureType = body[pos]
        pos += 1
        guard pos <= body.count,
              let (description, imageBytes) = splitTerminatedString(Array(body[pos...]), encoding: encoding) else {
            return nil
        }
        guard !imageBytes.isEmpty else { return nil }
        return Picture(mimeType: mimeType, pictureType: pictureType, description: description, data: Data(imageBytes))
    }

    struct Comment: Equatable {
        var language: String
        var description: String
        var text: String
    }

    /// A COMM (or v2.2 COM) frame: encoding byte, 3-byte language,
    /// terminated description, text.
    static func comment(fromBody body: [UInt8]) -> Comment? {
        guard body.count >= 4, let encoding = textEncoding(forByte: body[0]),
              let language = String(bytes: body[1...3], encoding: .isoLatin1) else { return nil }
        let content = Array(body[4...])
        guard let (description, textBytes) = splitTerminatedString(content, encoding: encoding),
              let text = decode(textBytes, encoding: encoding) else { return nil }
        return Comment(language: language, description: description, text: text)
    }

    struct ChapterFrame: Equatable {
        var elementID: String
        var startTime: TimeInterval
        var endTime: TimeInterval
        var subframes: [ID3Frame]
    }

    /// A CHAP frame: Latin-1 element id, start/end milliseconds, start/end
    /// byte offsets (ignored), then embedded sub-frames in the tag's own
    /// frame format.
    static func chapter(fromBody body: [UInt8], majorVersion: Int) -> ChapterFrame? {
        guard let (elementID, rest) = splitTerminatedString(body, encoding: .isoLatin1),
              rest.count >= 16 else { return nil }
        let start = UInt32(rest[0]) << 24 | UInt32(rest[1]) << 16 | UInt32(rest[2]) << 8 | UInt32(rest[3])
        let end = UInt32(rest[4]) << 24 | UInt32(rest[5]) << 16 | UInt32(rest[6]) << 8 | UInt32(rest[7])
        let subframes = frames(inTagBytes: Array(rest[16...]), majorVersion: majorVersion)
        return ChapterFrame(
            elementID: elementID,
            startTime: TimeInterval(start) / 1000,
            endTime: TimeInterval(end) / 1000,
            subframes: subframes
        )
    }

    // MARK: - Bytes

    private static func normalizedID(_ id: String, majorVersion: Int) -> String {
        guard majorVersion == 2 else { return id }
        switch id {
        case "TT2": return "TIT2"
        case "TAL": return "TALB"
        case "TP1": return "TPE1"
        case "TP2": return "TPE2"
        case "TCO": return "TCON"
        case "TYE": return "TYER"
        case "TRK": return "TRCK"
        case "TSS": return "TSSE"
        case "PIC": return "APIC"
        case "COM": return "COMM"
        case "WXX": return "WXXX"
        case "ULT": return "USLT"
        default: return id
        }
    }

    private static func frameBodySize(bytes: [UInt8], framePos: Int, idSize: Int, majorVersion: Int) -> Int {
        let o = framePos + idSize
        switch majorVersion {
        case 2:
            return Int(bytes[o]) << 16 | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2])
        case 3:
            return Int(bytes[o]) << 24 | Int(bytes[o + 1]) << 16 | Int(bytes[o + 2]) << 8 | Int(bytes[o + 3])
        default:
            // v2.4 sizes are sync-safe per spec, but some writers emit raw
            // 32-bit sizes. A set high bit is proof of a raw size; otherwise
            // trust the spec. (The two agree for anything under 128 bytes.)
            let raw = [bytes[o], bytes[o + 1], bytes[o + 2], bytes[o + 3]]
            if raw.contains(where: { $0 & 0x80 != 0 }) {
                return Int(raw[0]) << 24 | Int(raw[1]) << 16 | Int(raw[2]) << 8 | Int(raw[3])
            }
            return syncSafeInt(raw[0], raw[1], raw[2], raw[3])
        }
    }

    static func syncSafeInt(_ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) -> Int {
        Int(b1 & 0x7f) << 21 | Int(b2 & 0x7f) << 14 | Int(b3 & 0x7f) << 7 | Int(b4 & 0x7f)
    }

    /// Unsynchronisation inserts a 0x00 after every 0xFF so the tag can never
    /// look like an MPEG sync word; this drops them again.
    static func removingUnsynchronization(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            out.append(bytes[i])
            if bytes[i] == 0xff, i + 1 < bytes.count, bytes[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return out
    }

    /// v2.3: a 4-byte size that excludes itself. v2.4: a sync-safe size that
    /// includes itself.
    private static func skippingExtendedHeader(_ bytes: [UInt8], majorVersion: Int) -> [UInt8] {
        guard bytes.count >= 4 else { return [] }
        let skip: Int
        if majorVersion == 3 {
            skip = 4 + (Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3]))
        } else {
            skip = syncSafeInt(bytes[0], bytes[1], bytes[2], bytes[3])
        }
        guard skip > 0, skip <= bytes.count else { return [] }
        return Array(bytes[skip...])
    }

    // MARK: - Strings

    static func textEncoding(forByte byte: UInt8) -> String.Encoding? {
        switch byte {
        case 0: return .isoLatin1
        case 1: return .utf16          // with BOM
        case 2: return .utf16BigEndian // v2.4 only
        case 3: return .utf8           // v2.4 only per spec; accepted everywhere
        default: return nil
        }
    }

    /// Splits `bytes` at the encoding's string terminator (0x00, or 0x00 0x00
    /// on a 2-byte boundary for UTF-16) into the decoded leading string and
    /// the remaining bytes. Without a terminator the whole input is the string.
    static func splitTerminatedString(_ bytes: [UInt8], encoding: String.Encoding) -> (String, [UInt8])? {
        let isTwoByte = encoding == .utf16 || encoding == .utf16BigEndian
        let stride = isTwoByte ? 2 : 1

        var i = 0
        while i + stride <= bytes.count {
            let isTerminator = isTwoByte
                ? (bytes[i] == 0 && bytes[i + 1] == 0)
                : bytes[i] == 0
            if isTerminator {
                guard let str = decode(Array(bytes[0 ..< i]), encoding: encoding) else { return nil }
                return (str, Array(bytes[(i + stride)...]))
            }
            i += stride
        }

        guard let str = decode(bytes, encoding: encoding) else { return nil }
        return (str, [])
    }

    static func decode(_ bytes: [UInt8], encoding: String.Encoding) -> String? {
        if bytes.isEmpty { return "" }
        if encoding == .utf16 {
            // Some writers omit the BOM; Foundation then guesses. Big-endian
            // is the spec's default, so try the explicit form first.
            let hasBOM = bytes.count >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))
            if !hasBOM, let s = String(bytes: bytes, encoding: .utf16BigEndian) { return s }
        }
        return String(bytes: bytes, encoding: encoding)
    }
}
