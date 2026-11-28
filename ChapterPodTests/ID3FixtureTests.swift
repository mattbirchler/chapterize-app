//
//  ID3FixtureTests.swift
//  ChapterPodTests
//

import XCTest
@testable import Chapterize

/// Imports each fixture in `Fixtures/` (see its README), checks what the app
/// makes of it, then exports it with chapters and checks the result reads
/// back, keeps the audio byte for byte, and carries the source's unrelated
/// frames. This is the "does a file from tool X survive the app" suite.
@MainActor
final class ID3FixtureTests: XCTestCase {

    private var tempFiles: [URL] = []

    override func tearDown() {
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        tempFiles = []
        super.tearDown()
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mp3"),
                      "fixture \(name).mp3 missing from the test bundle")
    }

    private func tempURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ID3FixtureTests-\(UUID().uuidString).mp3")
        tempFiles.append(url)
        return url
    }

    private func smallJPEG() -> Data {
        // A tiny valid JPEG is not needed for these tests: the transcoder
        // decodes whatever it is given, so use the fixture cover art.
        let url = Bundle(for: Self.self).url(forResource: "ffmpeg-chapters-id3v2.3", withExtension: "mp3")!
        let tag = try! ID3TagReader.readTag(fromFileAt: url)!
        let apic = tag.frames.first { $0.id == "APIC" }!
        return ID3TagReader.picture(fromBody: apic.body, majorVersion: 3)!.data
    }

    /// Exports the fixture with a fresh chapter list and returns the source
    /// tag, the output tag and the output episode.
    private func roundTrip(_ name: String, file: StaticString = #filePath, line: UInt = #line)
    throws -> (source: ID3Tag?, output: ID3Tag, episode: Episode) {
        let source = try fixture(name)
        var episode = try ID3Service().readEpisode(from: source)
        episode.title = "Re-exported \(name)"
        episode.chapters = [
            Chapter(startTime: 0, title: "Start", imageData: smallJPEG(), linkURL: URL(string: "https://example.com/1")),
            Chapter(startTime: 0.5, title: "Middle — Ünïcödé"),
        ]
        let output = tempURL()
        try ID3Service().writeEpisode(episode, to: output)

        let back = try ID3Service().readEpisode(from: output)
        XCTAssertEqual(back.title, episode.title, file: file, line: line)
        XCTAssertEqual(back.chapters.map(\.title), ["Start", "Middle — Ünïcödé"], file: file, line: line)
        XCTAssertEqual(back.chapters.map(\.startTime), [0, 0.5], file: file, line: line)
        XCTAssertNotNil(back.chapters[0].imageData, file: file, line: line)
        XCTAssertEqual(back.chapters[0].linkURL?.absoluteString, "https://example.com/1", file: file, line: line)

        // Audio is copied byte for byte from after the source tag.
        let sourceTag = try ID3TagReader.readTag(fromFileAt: source)
        let outputTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output), file: file, line: line)
        let sourceAudio = try Data(contentsOf: source).dropFirst(Int(sourceTag?.audioStartOffset ?? 0))
        let outputAudio = try Data(contentsOf: output).dropFirst(Int(outputTag.audioStartOffset))
        XCTAssertEqual(outputAudio, sourceAudio, "audio must survive untouched", file: file, line: line)
        XCTAssertEqual(outputAudio.first, 0xFF, "audio starts on an MPEG sync byte", file: file, line: line)

        // The output is v2.3 with only the encodings v2.3 defines.
        XCTAssertEqual(outputTag.majorVersion, 3, file: file, line: line)
        for frame in outputTag.frames where frame.id.hasPrefix("T") || ["COMM", "WXXX", "USLT"].contains(frame.id) {
            XCTAssertTrue([0, 1].contains(frame.body.first ?? 9), "\(frame.id) uses encoding \(frame.body.first ?? 9)", file: file, line: line)
        }
        return (sourceTag, outputTag, back)
    }

    private func text(_ id: String, in tag: ID3Tag) -> String? {
        tag.frames.first { $0.id == id }.flatMap { ID3TagReader.text(fromBody: $0.body) }
    }

    private func comment(_ description: String, in tag: ID3Tag) -> String? {
        tag.frames.filter { $0.id == "COMM" }
            .compactMap { ID3TagReader.comment(fromBody: $0.body) }
            .first { $0.description == description }?.text
    }

    // MARK: - Fixtures

    func testAppleFinalCutV2_2() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("apple-final-cut-id3v2.2"))
        XCTAssertEqual(episode.title, "Fixture 1")
        XCTAssertNil(episode.artwork)
        XCTAssertTrue(episode.chapters.isEmpty)

        let (source, output, _) = try roundTrip("apple-final-cut-id3v2.2")
        XCTAssertEqual(source?.majorVersion, 2)
        let smpb = try XCTUnwrap(comment("iTunSMPB", in: try XCTUnwrap(source)))
        XCTAssertEqual(comment("iTunSMPB", in: output), smpb, "Apple's gapless data must survive the rewrite")
        XCTAssertNotNil(comment("iTunNORM", in: output))
        XCTAssertEqual(text("TYER", in: output), "2026", "mapped v2.2 text frames come through")
        XCTAssertEqual(output.frames.filter { $0.id == "COMM" }.count, 2, "no duplicated comments")
    }

    func testAdobeXMPV2_4() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("adobe-xmp-id3v2.4"))
        XCTAssertEqual(episode.title, "adobe-xmp-id3v2.4", "no title in the tag falls back to the file name")

        let (source, output, _) = try roundTrip("adobe-xmp-id3v2.4")
        XCTAssertEqual(source?.majorVersion, 4)
        let priv = try XCTUnwrap(source?.frames.first { $0.id == "PRIV" })
        XCTAssertEqual(output.frames.first { $0.id == "PRIV" }?.body, priv.body, "opaque private frames pass through")
        XCTAssertEqual(text("TSSE", in: output), "Lavf61.1.100")
    }

    func testLameParamsV2_3() throws {
        let (_, output, _) = try roundTrip("lame-params-id3v2.3")
        XCTAssertTrue(try XCTUnwrap(text("TSSE", in: output)).hasPrefix("lame_params"))
    }

    func testFFmpegChaptersV2_3() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("ffmpeg-chapters-id3v2.3"))
        XCTAssertEqual(episode.title, "Fixture Episode – “ffmpeg”")
        XCTAssertEqual(episode.showName, "Fixture Show")
        XCTAssertEqual(episode.chapters.map(\.title), ["Opening", "Ünïcödé — closing"])
        XCTAssertEqual(episode.chapters.map(\.startTime), [0, 0.4])
        let art = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(episode.artwork)))
        XCTAssertEqual(art, ImageTranscoder.Info(pixelWidth: 64, pixelHeight: 64, isJPEG: true))

        let (_, output, back) = try roundTrip("ffmpeg-chapters-id3v2.3")
        XCTAssertEqual(text("TPE1", in: output), "Fixture Artist")
        XCTAssertEqual(back.artwork, episode.artwork, "cover art within the size limit is re-exported byte for byte")
    }

    func testFFmpegChaptersV2_4() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("ffmpeg-chapters-id3v2.4"))
        XCTAssertEqual(episode.title, "Fixture Episode – “ffmpeg”")
        XCTAssertEqual(episode.chapters.map(\.title), ["Opening", "Ünïcödé — closing"])

        let (source, output, _) = try roundTrip("ffmpeg-chapters-id3v2.4")
        XCTAssertEqual(source?.majorVersion, 4)
        XCTAssertEqual(text("TPE1", in: output), "Fixture Artist")
        XCTAssertEqual(output.frames.filter { $0.id == "CHAP" }.count, 2, "source chapters replaced by the new list")
    }

    /// What the app itself exported before September 2026. It has to import,
    /// and re-exporting has to fix it.
    func testLegacyChapterizeExport() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("legacy-chapterize-id3v2.3"))
        XCTAssertEqual(episode.title, "Legacy “Chapterize” export", "UTF-8 inside v2.3 is read as UTF-8, not Latin-1")
        XCTAssertEqual(episode.chapters.map(\.title), ["Intro — with art", "Outro"])
        let chapterArt = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(episode.chapters[0].imageData)))
        XCTAssertFalse(chapterArt.isJPEG, "the legacy file really holds PNG in a jpeg frame")

        // Re-export the imported chapters as they are: the PNG becomes a JPEG.
        var reexport = episode
        reexport.title = "Fixed"
        let output = tempURL()
        try ID3Service().writeEpisode(reexport, to: output)
        let back = try ID3Service().readEpisode(from: output)
        XCTAssertEqual(back.chapters.map(\.title), ["Intro — with art", "Outro"])
        let fixedArt = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(back.chapters[0].imageData)))
        XCTAssertTrue(fixedArt.isJPEG)
        let outputTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: output))
        for frame in outputTag.frames where frame.id.hasPrefix("T") {
            XCTAssertNotEqual(frame.body.first, 3, "\(frame.id) rewritten with a legal v2.3 encoding")
        }
    }

    func testUnsynchronisedExtendedHeader() throws {
        let episode = try ID3Service().readEpisode(from: try fixture("unsynchronised-extended-header-id3v2.3"))
        XCTAssertEqual(episode.title, "Unsynchronised fixture")
        let art = try XCTUnwrap(ImageTranscoder.info(of: try XCTUnwrap(episode.artwork)))
        XCTAssertEqual(art, ImageTranscoder.Info(pixelWidth: 64, pixelHeight: 64, isJPEG: true))

        let (_, output, _) = try roundTrip("unsynchronised-extended-header-id3v2.3")
        XCTAssertEqual(comment("iTunSMPB", in: output), " 00000000 00000210 000007BF 0000000009F2")
        let bytes = [UInt8](try Data(contentsOf: try fixture("unsynchronised-extended-header-id3v2.3")).prefix(6))
        XCTAssertEqual(bytes[5] & 0xC0, 0xC0, "the fixture really sets both flags")
    }
}
