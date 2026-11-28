//
//  ID3TagReaderTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

/// Byte-level tests for the in-house tag reader, built from hand-assembled
/// tags so each spec feature is exercised in isolation.
struct ID3TagReaderTests {

    // MARK: - Builders

    private func be32(_ value: Int) -> [UInt8] {
        [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private func syncSafe(_ value: Int) -> [UInt8] {
        [UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F), UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)]
    }

    private func frame3(_ id: String, _ body: [UInt8], flags: [UInt8] = [0, 0]) -> [UInt8] {
        Array(id.utf8) + be32(body.count) + flags + body
    }

    private func frame4(_ id: String, _ body: [UInt8], flags: [UInt8] = [0, 0]) -> [UInt8] {
        Array(id.utf8) + syncSafe(body.count) + flags + body
    }

    private func frame2(_ id: String, _ body: [UInt8]) -> [UInt8] {
        Array(id.utf8) + [UInt8((body.count >> 16) & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)] + body
    }

    private func tag(version: UInt8, flags: UInt8 = 0, frames: [UInt8], padding: Int = 0, footer: Bool = false) -> [UInt8] {
        let size = frames.count + padding
        var bytes = Array("ID3".utf8) + [version, 0, flags] + syncSafe(size) + frames + [UInt8](repeating: 0, count: padding)
        if footer {
            bytes += Array("3DI".utf8) + [version, 0, flags] + syncSafe(size)
        }
        return bytes
    }

    private func write(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ID3TagReaderTests-\(UUID().uuidString).mp3")
        try Data(bytes + [0xFF, 0xFB, 0x90, 0x00]).write(to: url)
        return url
    }

    private func latin1(_ s: String) -> [UInt8] { [0x00] + Array(s.data(using: .isoLatin1)!) }
    private func utf8Frame(_ s: String) -> [UInt8] { [0x03] + Array(s.utf8) }
    private func utf16BOM(_ s: String) -> [UInt8] { [0x01, 0xFE, 0xFF] + Array(s.data(using: .utf16BigEndian)!) }

    // MARK: - Tests

    @Test func readsTextInEveryEncodingIncludingUTF8InsideV2_3() throws {
        let frames = frame3("TIT2", utf8Frame("Café – “Smart”"))
            + frame3("TALB", utf16BOM("Ünïcödé — show"))
            + frame3("TPE1", latin1("Plain"))
        let url = try write(tag(version: 3, frames: frames, padding: 32))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        #expect(tag.majorVersion == 3)
        #expect(tag.frames.map(\.id) == ["TIT2", "TALB", "TPE1"])
        #expect(ID3TagReader.text(fromBody: tag.frames[0].body) == "Café – “Smart”")
        #expect(ID3TagReader.text(fromBody: tag.frames[1].body) == "Ünïcödé — show")
        #expect(ID3TagReader.text(fromBody: tag.frames[2].body) == "Plain")
        #expect(tag.audioStartOffset == 10 + UInt64(frames.count + 32))
    }

    @Test func noTagReturnsNilAndDoesNotThrow() throws {
        let url = try write([])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try ID3TagReader.readTag(fromFileAt: url) == nil)
    }

    @Test func skipsV2_3ExtendedHeader() throws {
        // Extended header: 4-byte size (excluding itself) = 6, then 6 bytes.
        let extended: [UInt8] = be32(6) + [0, 0, 0, 0, 0, 0]
        let frames = frame3("TIT2", latin1("After extended header"))
        let url = try write(tag(version: 3, flags: 0x40, frames: extended + frames))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        #expect(tag.frames.map(\.id) == ["TIT2"])
        #expect(ID3TagReader.text(fromBody: tag.frames[0].body) == "After extended header")
    }

    @Test func skipsV2_4ExtendedHeaderAndAccountsForFooter() throws {
        // v2.4 extended header: sync-safe size including itself = 6, flag byte count 1, flags 0.
        let extended: [UInt8] = syncSafe(6) + [1, 0]
        let frames = frame4("TIT2", utf8Frame("v2.4 title"))
        let bytes = tag(version: 4, flags: 0x40 | 0x10, frames: extended + frames, footer: true)
        let url = try write(bytes)
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        #expect(ID3TagReader.text(fromBody: tag.frames[0].body) == "v2.4 title")
        #expect(tag.audioStartOffset == UInt64(bytes.count))
    }

    @Test func undoesTagLevelUnsynchronisation() throws {
        // Picture data containing 0xFF bytes, unsynchronised by inserting 0x00 after each.
        let pictureBody: [UInt8] = [0x00] + Array("image/jpeg".utf8) + [0] + [3] + [0] + [0xFF, 0xD8, 0xFF, 0xE0, 0x10]
        let frame = frame3("APIC", pictureBody)
        var unsynced: [UInt8] = []
        for byte in frame {
            unsynced.append(byte)
            if byte == 0xFF { unsynced.append(0x00) }
        }
        let url = try write(tag(version: 3, flags: 0x80, frames: unsynced))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        let picture = try #require(ID3TagReader.picture(fromBody: tag.frames[0].body, majorVersion: 3))
        #expect(picture.mimeType == "image/jpeg")
        #expect(picture.pictureType == 3)
        #expect([UInt8](picture.data) == [0xFF, 0xD8, 0xFF, 0xE0, 0x10])
    }

    @Test func handlesV2_4FrameLevelFlags() throws {
        // Data length indicator (0x01) + unsynchronised frame body (0x02).
        let text: [UInt8] = [0x03] + Array("ok".utf8)
        let body: [UInt8] = syncSafe(text.count) + text
        let frames = frame4("TIT2", body, flags: [0, 0x03])
            + frame4("TALB", [0x00, 0x41], flags: [0, 0x08])   // compressed: skipped
            + frame4("TPE1", [0x07, 0x00, 0x42], flags: [0, 0x40]) // grouping byte stripped
        let url = try write(tag(version: 4, frames: frames))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        #expect(tag.frames.map(\.id) == ["TIT2", "TPE1"])
        #expect(ID3TagReader.text(fromBody: tag.frames[0].body) == "ok")
        #expect(ID3TagReader.text(fromBody: tag.frames[1].body) == "B")
    }

    @Test func mapsV2_2FramesToV2_3Identifiers() throws {
        let pic: [UInt8] = [0x00] + Array("JPG".utf8) + [3] + [0] + [0xFF, 0xD8, 0xFF]
        let frames = frame2("TT2", latin1("Old iTunes title"))
            + frame2("TAL", latin1("Album"))
            + frame2("PIC", pic)
            + frame2("COM", [0x00] + Array("eng".utf8) + Array("iTunSMPB".utf8) + [0] + Array(" 000".utf8))
        let url = try write(tag(version: 2, frames: frames))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        #expect(tag.frames.map(\.id) == ["TIT2", "TALB", "APIC", "COMM"])
        let picture = try #require(ID3TagReader.picture(fromBody: tag.frames[2].body, majorVersion: 2))
        #expect(picture.mimeType == "image/jpeg")
        #expect([UInt8](picture.data) == [0xFF, 0xD8, 0xFF])
        let comment = try #require(ID3TagReader.comment(fromBody: tag.frames[3].body))
        #expect(comment.description == "iTunSMPB")
        #expect(comment.text == " 000")
    }

    @Test func parsesChaptersWithSubframes() throws {
        let sub = frame3("TIT2", utf16BOM("Ch — one"))
            + frame3("WXXX", [0x00] + Array("chapter url".utf8) + [0] + Array("https://x.y/z".utf8))
            + frame3("APIC", [0x00] + Array("image/png".utf8) + [0, 0, 0] + [0x89, 0x50, 0x4E, 0x47])
        let chapBody = Array("chp0".utf8) + [0] + be32(1500) + be32(61250) + be32(-1) + be32(-1) + sub
        let frames = frame3("CTOC", Array("toc".utf8) + [0, 0x03, 1] + Array("chp0".utf8) + [0])
            + frame3("CHAP", chapBody)
        let url = try write(tag(version: 3, frames: frames))
        defer { try? FileManager.default.removeItem(at: url) }

        let tag = try #require(try ID3TagReader.readTag(fromFileAt: url))
        let chap = try #require(tag.frames.first { $0.id == "CHAP" })
        let chapter = try #require(ID3TagReader.chapter(fromBody: chap.body, majorVersion: 3))
        #expect(chapter.elementID == "chp0")
        #expect(chapter.startTime == 1.5)
        #expect(chapter.endTime == 61.25)
        #expect(chapter.subframes.map(\.id) == ["TIT2", "WXXX", "APIC"])
        #expect(ID3TagReader.text(fromBody: chapter.subframes[0].body) == "Ch — one")
        #expect(ID3TagReader.userURL(fromBody: chapter.subframes[1].body)?.url == "https://x.y/z")
        #expect(ID3TagReader.picture(fromBody: chapter.subframes[2].body, majorVersion: 3)?.mimeType == "image/png")
    }

    @Test func stopsCleanlyAtPaddingAndTruncation() throws {
        let frames = frame3("TIT2", latin1("Only one"))
        let truncated = Array(frame3("TALB", latin1("Cut off here")).prefix(12))
        #expect(ID3TagReader.frames(inTagBytes: frames + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + truncated, majorVersion: 3).count == 1)
        #expect(ID3TagReader.frames(inTagBytes: frames + truncated, majorVersion: 3).count == 1)
        #expect(ID3TagReader.frames(inTagBytes: [], majorVersion: 3).isEmpty)
    }
}
