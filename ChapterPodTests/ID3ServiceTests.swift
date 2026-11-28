//
//  ID3ServiceTests.swift
//  ChapterPodTests
//

import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Chapterize

/// Round-trip and raw-byte tests for the export path: what `writeEpisode`
/// puts on disk, byte for byte, and what `readEpisode` makes of it.
@MainActor
final class ID3ServiceTests: XCTestCase {

    private var tempFiles: [URL] = []

    override func tearDown() {
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        tempFiles = []
        super.tearDown()
    }

    // MARK: - Helpers

    private func demoMP3() throws -> URL {
        try XCTUnwrap(Bundle.main.url(forResource: "DemoEpisode-rebooted", withExtension: "mp3"))
    }

    private func tempURL(_ ext: String = "mp3") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ID3ServiceTests-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        tempFiles.append(url)
        return url
    }

    /// A solid-colour image encoded as JPEG or PNG at an exact pixel size.
    private func makeImage(width: Int, height: Int, jpeg: Bool) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let type = (jpeg ? UTType.jpeg : UTType.png).identifier as CFString
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, type, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func sampleEpisode(source: URL) throws -> Episode {
        var episode = Episode(
            title: "Café – “Smart” Quotes ✓",
            showName: "Plain ASCII Show",
            artwork: try makeImage(width: 2000, height: 2000, jpeg: true),
            duration: 120,
            chapters: [],
            sourceURL: source
        )
        episode.chapters = [
            Chapter(startTime: 0, title: "Intro plain ASCII",
                    imageData: try makeImage(width: 900, height: 600, jpeg: true),
                    linkURL: URL(string: "https://example.com/a?b=c")),
            Chapter(startTime: 30.5, title: "Ünïcödé — chapter",
                    imageData: try makeImage(width: 300, height: 300, jpeg: true)),
            Chapter(startTime: 61.25, title: "PNG art",
                    imageData: try makeImage(width: 700, height: 400, jpeg: false)),
            Chapter(startTime: 90, title: "No image"),
        ]
        return episode
    }

    // MARK: - Round trip

    func testExportReadsBackExactly() throws {
        let episode = try sampleEpisode(source: try demoMP3())
        let output = tempURL()

        try ID3Service().writeEpisode(episode, to: output)
        let back = try ID3Service().readEpisode(from: output)

        XCTAssertEqual(back.title, episode.title)
        XCTAssertEqual(back.showName, episode.showName)
        XCTAssertEqual(back.chapters.map(\.title), episode.chapters.map(\.title))
        XCTAssertEqual(back.chapters.map(\.startTime), episode.chapters.map(\.startTime))
        XCTAssertEqual(back.chapters.map { $0.linkURL?.absoluteString },
                       episode.chapters.map { $0.linkURL?.absoluteString })
        XCTAssertEqual(back.chapters.map { $0.imageData != nil }, [true, true, true, false])
        XCTAssertGreaterThan(back.duration, 3)

        // A JPEG already within the size limit is stored byte for byte.
        XCTAssertEqual(back.chapters[1].imageData, episode.chapters[1].imageData)

        // Everything else is a JPEG no larger than the limit on its long side.
        let episodeArt = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(back.artwork)))
        XCTAssertTrue(episodeArt.isJPEG)
        XCTAssertEqual(max(episodeArt.pixelWidth, episodeArt.pixelHeight), ID3Service.episodeImageMaxPixelSize)
        for chapter in back.chapters.prefix(3) {
            let info = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(chapter.imageData)))
            XCTAssertTrue(info.isJPEG, "\(chapter.title) should be JPEG")
            XCTAssertLessThanOrEqual(max(info.pixelWidth, info.pixelHeight), ID3Service.chapterImageMaxPixelSize)
        }
        let wide = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(back.chapters[0].imageData)))
        XCTAssertEqual(wide.pixelWidth, 512)
        XCTAssertEqual(wide.pixelHeight, 341, "aspect ratio is kept")
    }

    /// Exporting the export again must not change a thing: no generation loss
    /// on images, no drift in titles or times.
    func testReExportIsStable() throws {
        let episode = try sampleEpisode(source: try demoMP3())
        let first = tempURL()
        try ID3Service().writeEpisode(episode, to: first)
        var reread = try ID3Service().readEpisode(from: first)
        reread.sourceURL = first

        let second = tempURL()
        try ID3Service().writeEpisode(reread, to: second)
        let back = try ID3Service().readEpisode(from: second)

        XCTAssertEqual(back.chapters.map(\.imageData), reread.chapters.map(\.imageData))
        XCTAssertEqual(back.artwork, reread.artwork)
        XCTAssertEqual(back.chapters.map(\.title), episode.chapters.map(\.title))
    }

    // MARK: - Raw bytes

    func testExportedTagIsSpecCompliantID3v2_3() throws {
        let episode = try sampleEpisode(source: try demoMP3())
        let output = tempURL()
        try ID3Service().writeEpisode(episode, to: output)

        let bytes = [UInt8](try Data(contentsOf: output).prefix(64))
        XCTAssertEqual(Array(bytes[0..<3]), Array("ID3".utf8))
        XCTAssertEqual(bytes[3], 3, "major version 2.3")
        XCTAssertEqual(bytes[4], 0, "revision 0")
        XCTAssertEqual(bytes[5], 0, "no unsynchronisation, extended header or footer flags")

        let tag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output))
        let ids = tag.frames.map(\.id)

        // CTOC precedes every CHAP.
        let toc = try XCTUnwrap(ids.firstIndex(of: "CTOC"))
        XCTAssertLessThan(toc, try XCTUnwrap(ids.firstIndex(of: "CHAP")))
        XCTAssertEqual(ids.filter { $0 == "CHAP" }.count, 4)
        XCTAssertEqual(ids.filter { $0 == "APIC" }.count, 1, "one episode artwork frame")

        // Text encodings: 0x00 Latin-1 for ASCII, 0x01 UTF-16 with BOM otherwise. Never 0x03.
        let title = try XCTUnwrap(tag.frames.first { $0.id == "TIT2" })
        XCTAssertEqual(title.body[0], 1)
        XCTAssertTrue([[0xFE, 0xFF], [0xFF, 0xFE]].contains(Array(title.body[1...2])), "UTF-16 text starts with a BOM")
        let album = try XCTUnwrap(tag.frames.first { $0.id == "TALB" })
        XCTAssertEqual(album.body[0], 0)

        let chapters = tag.frames.filter { $0.id == "CHAP" }
            .compactMap { ID3TagReader.chapter(fromBody: $0.body, majorVersion: 3) }
        XCTAssertEqual(chapters.map(\.elementID), ["chp0", "chp1", "chp2", "chp3"])
        XCTAssertEqual(chapters.map(\.endTime), [30.5, 61.25, 90, 120], "each chapter ends where the next begins")
        let chapterTitleEncodings = chapters.map { chapter in
            chapter.subframes.first { $0.id == "TIT2" }!.body[0]
        }
        XCTAssertEqual(chapterTitleEncodings, [0, 1, 0, 0])
        for frame in tag.frames.flatMap({ $0.id == "CHAP" ? (ID3TagReader.chapter(fromBody: $0.body, majorVersion: 3)?.subframes ?? []) : [$0] })
        where frame.id.hasPrefix("T") {
            XCTAssertNotEqual(frame.body[0], 3, "UTF-8 is not a valid ID3v2.3 encoding (\(frame.id))")
        }

        // Every picture frame says image/jpeg and actually contains a JPEG.
        let pictureFrames = tag.frames.filter { $0.id == "APIC" }
            + chapters.flatMap { $0.subframes.filter { $0.id == "APIC" } }
        XCTAssertEqual(pictureFrames.count, 4)
        for frame in pictureFrames {
            let picture = try XCTUnwrap(ID3TagReader.picture(fromBody: frame.body, majorVersion: 3))
            XCTAssertEqual(picture.mimeType, "image/jpeg")
            XCTAssertEqual(Array(picture.data.prefix(3)), [0xFF, 0xD8, 0xFF], "JPEG magic bytes")
        }
        XCTAssertEqual(try XCTUnwrap(ID3TagReader.picture(fromBody: tag.frames.first { $0.id == "APIC" }!.body, majorVersion: 3)).pictureType, 3, "front cover")

        // The chapter link is a WXXX with a non-empty Latin-1 description.
        let link = try XCTUnwrap(chapters[0].subframes.first { $0.id == "WXXX" })
        let parsed = try XCTUnwrap(ID3TagReader.userURL(fromBody: link.body))
        XCTAssertFalse(parsed.description.isEmpty)
        XCTAssertEqual(parsed.url, "https://example.com/a?b=c")
    }

    /// The first audio byte after the tag is the source's first audio byte:
    /// OutcastID3 used to drop it, which broke duration detection in players.
    func testAudioIsCopiedIntactAfterTheTag() throws {
        let source = try demoMP3()
        let sourceTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: source))
        let sourceData = try Data(contentsOf: source)
        let sourceAudio = sourceData[Int(sourceTag.audioStartOffset)...]

        let output = tempURL()
        try ID3Service().writeEpisode(try sampleEpisode(source: source), to: output)
        let outputTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output))
        let outputData = try Data(contentsOf: output)
        let outputAudio = outputData[Int(outputTag.audioStartOffset)...]

        XCTAssertEqual(outputAudio.count, sourceAudio.count)
        XCTAssertEqual(Array(outputAudio.prefix(4)), Array(sourceAudio.prefix(4)))
        XCTAssertEqual(outputAudio.prefix(4)[outputAudio.startIndex], 0xFF, "MPEG sync byte")
        XCTAssertEqual(outputAudio, sourceAudio)
    }

    // MARK: - Pass-through of the source tag

    /// Frames the app does not own (encoder settings, artist, comments,
    /// private data) come through a rewrite untouched.
    func testUnrelatedSourceFramesSurviveExport() throws {
        let source = try demoMP3()
        let output = tempURL()
        try ID3Service().writeEpisode(try sampleEpisode(source: source), to: output)

        let tag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output))
        // The demo episode keeps Comfort Zone's real tag (see make_demo_library.py).
        let composer = try XCTUnwrap(tag.frames.first { $0.id == "TCOM" })
        XCTAssertEqual(ID3TagReader.text(fromBody: composer.body), "Christopher Lawley")
        let encodedBy = try XCTUnwrap(tag.frames.first { $0.id == "TENC" })
        XCTAssertEqual(ID3TagReader.text(fromBody: encodedBy.body), "Fission")
        XCTAssertEqual(tag.frames.filter { $0.id == "TIT2" }.count, 1, "the source title is replaced, not duplicated")
    }

    /// A v2.4 source (UTF-8 text, sync-safe sizes, a PRIV frame) is rewritten
    /// as v2.3 with legal encodings, and its comment and private frames kept.
    func testV2_4SourceIsRewrittenAsV2_3() throws {
        func syncSafe(_ v: Int) -> [UInt8] { [UInt8((v >> 21) & 0x7F), UInt8((v >> 14) & 0x7F), UInt8((v >> 7) & 0x7F), UInt8(v & 0x7F)] }
        func frame(_ id: String, _ body: [UInt8]) -> [UInt8] { Array(id.utf8) + syncSafe(body.count) + [0, 0] + body }
        let smpb = " 00000000 00000210 00000993 000000000A453CDD"
        let frames = frame("TIT2", [0x03] + Array("Old ünïcode title".utf8))
            + frame("COMM", [0x03] + Array("eng".utf8) + Array("iTunSMPB".utf8) + [0] + Array(smpb.utf8))
            + frame("PRIV", Array("www.example.com/x".utf8) + [0, 1, 2, 3])
            + frame("TXXX", [0x03] + Array("REPLAYGAIN".utf8) + [0] + Array("-3.1 dB".utf8))
        let audio: [UInt8] = [0xFF, 0xFB, 0x90, 0x00] + (0..<64).map { UInt8($0) }
        let source = tempURL()
        try Data(Array("ID3".utf8) + [4, 0, 0] + syncSafe(frames.count) + frames + audio).write(to: source)

        var episode = Episode(title: "New title", duration: 10, sourceURL: source)
        episode.chapters = [Chapter(startTime: 0, title: "Intro")]
        let output = tempURL()
        try ID3Service().writeEpisode(episode, to: output)

        let bytes = [UInt8](try Data(contentsOf: output))
        XCTAssertEqual(bytes[3], 3, "written as v2.3")
        let tag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output))
        for f in tag.frames where f.id.hasPrefix("T") || f.id == "COMM" || f.id == "WXXX" {
            XCTAssertNotEqual(f.body[0], 3, "\(f.id) must not use UTF-8 in v2.3")
        }
        let comment = try XCTUnwrap(ID3TagReader.comment(fromBody: try XCTUnwrap(tag.frames.first { $0.id == "COMM" }).body))
        XCTAssertEqual(comment.description, "iTunSMPB")
        XCTAssertEqual(comment.text, smpb)
        XCTAssertEqual(tag.frames.first { $0.id == "PRIV" }?.body, Array("www.example.com/x".utf8) + [0, 1, 2, 3])
        let txxx = try XCTUnwrap(tag.frames.first { $0.id == "TXXX" })
        XCTAssertEqual(txxx.body[0], 0)
        XCTAssertEqual(ID3TagReader.text(fromBody: [0] + Array(txxx.body[1...])), "REPLAYGAIN")
        XCTAssertEqual(ID3TagReader.text(fromBody: try XCTUnwrap(tag.frames.first { $0.id == "TIT2" }).body), "New title")
        XCTAssertEqual(Array(bytes.suffix(audio.count)), audio, "audio copied intact from after the v2.4 tag")
    }

    /// A source with no tag at all still exports, with the audio starting at
    /// byte zero of the source.
    func testSourceWithoutTagExports() throws {
        let audio: [UInt8] = [0xFF, 0xFB, 0x90, 0x00] + (0..<64).map { UInt8($0) }
        let source = tempURL()
        try Data(audio).write(to: source)
        var episode = Episode(title: "Untagged", duration: 10, sourceURL: source)
        episode.chapters = [Chapter(startTime: 2, title: "A"), Chapter(startTime: 5, title: "B")]
        let output = tempURL()
        try ID3Service().writeEpisode(episode, to: output)

        let back = try ID3Service().readEpisode(from: output)
        XCTAssertEqual(back.title, "Untagged")
        XCTAssertEqual(back.chapters.map(\.title), ["A", "B"])
        XCTAssertEqual(Array([UInt8](try Data(contentsOf: output)).suffix(audio.count)), audio)
    }

    // MARK: - Verification

    func testVerifyRejectsAnExportThatLostAChapterImage() throws {
        var expected = Episode(title: "T", duration: 10)
        expected.chapters = [Chapter(startTime: 0, title: "A", imageData: Data([1, 2, 3]))]
        var written = expected
        written.chapters[0].imageData = nil

        XCTAssertThrowsError(try ID3Service.verify(written: written, against: expected)) { error in
            guard case ID3Error.verificationFailed(let detail) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertTrue(detail.contains("missing its artwork"), detail)
        }

        var dropped = expected
        dropped.chapters = []
        XCTAssertThrowsError(try ID3Service.verify(written: dropped, against: expected))

        var retitled = expected
        retitled.chapters[0].title = "B"
        XCTAssertThrowsError(try ID3Service.verify(written: retitled, against: expected))

        XCTAssertNoThrow(try ID3Service.verify(written: expected, against: expected))
    }

    // MARK: - Encoding selection

    func testTextEncodingSelection() {
        XCTAssertEqual(ID3Service.textEncoding(for: "Plain ASCII"), .isoLatin1)
        XCTAssertEqual(ID3Service.textEncoding(for: "Café"), .isoLatin1, "é is Latin-1")
        XCTAssertEqual(ID3Service.textEncoding(for: "Curly “quotes”"), .utf16)
        XCTAssertEqual(ID3Service.textEncoding(for: "Em — dash"), .utf16)
        XCTAssertEqual(ID3Service.textEncoding(for: "Emoji 🎙️"), .utf16)
    }

    // MARK: - ImageTranscoder

    func testTranscoderPassesSmallJPEGThroughAndResizesTheRest() throws {
        let small = try makeImage(width: 400, height: 200, jpeg: true)
        XCTAssertEqual(ImageTranscoder.jpeg(from: small, maxPixelSize: 512, quality: 0.85), small)

        let big = try makeImage(width: 1024, height: 1024, jpeg: true)
        let resized = try XCTUnwrap(ImageTranscoder.jpeg(from: big, maxPixelSize: 512, quality: 0.85))
        XCTAssertEqual(ImageTranscoder.info(of: resized), ImageTranscoder.Info(pixelWidth: 512, pixelHeight: 512, isJPEG: true))

        let png = try makeImage(width: 100, height: 50, jpeg: false)
        let converted = try XCTUnwrap(ImageTranscoder.jpeg(from: png, maxPixelSize: 512, quality: 0.85))
        XCTAssertEqual(ImageTranscoder.info(of: converted), ImageTranscoder.Info(pixelWidth: 100, pixelHeight: 50, isJPEG: true))

        XCTAssertNil(ImageTranscoder.jpeg(from: Data("not an image".utf8), maxPixelSize: 512, quality: 0.85))
    }

    // MARK: - Staged export

    /// Exporting over an existing file replaces it with a verified one.
    func testStagedExportReplacesAnExistingFile() async throws {
        let source = try demoMP3()
        let destination = tempURL()
        try Data("an older export".utf8).write(to: destination)

        try await ID3Service.export(try sampleEpisode(source: source), replacingItemAt: destination)

        let written = try ID3Service().readEpisode(from: destination)
        XCTAssertEqual(written.chapters.count, try sampleEpisode(source: source).chapters.count)
    }

    /// A failed export must leave the file it was replacing exactly as it
    /// was. The Mac used to write straight to the chosen path, so a failure
    /// left a truncated MP3 under the user's file name.
    func testAFailedStagedExportLeavesTheOldFileUntouched() async throws {
        let source = try demoMP3()
        let destination = tempURL()
        let older = Data("an older export".utf8)
        try older.write(to: destination)

        var episode = try sampleEpisode(source: source)
        episode.chapters[0].imageData = Data("not an image".utf8)

        do {
            try await ID3Service.export(episode, replacingItemAt: destination)
            XCTFail("the export should have failed")
        } catch {}

        XCTAssertEqual(try Data(contentsOf: destination), older)
    }

    func testAFailedStagedExportLeavesNothingAtANewPath() async throws {
        let source = try demoMP3()
        let destination = tempURL()
        var episode = try sampleEpisode(source: source)
        episode.chapters[0].imageData = Data("not an image".utf8)

        do {
            try await ID3Service.export(episode, replacingItemAt: destination)
            XCTFail("the export should have failed")
        } catch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
