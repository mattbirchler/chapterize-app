//
//  AudioReencodeTests.swift
//  ChapterPodTests
//

import AVFoundation
import XCTest
@testable import Chapterize

/// Convert Audio and convert-on-import: re-encoding an episode that already
/// has its MP3, what survives it, and when an import triggers it.
@MainActor
final class AudioReencodeTests: XCTestCase {

    private var tempFiles: [URL] = []
    private var documents: [DocumentState] = []

    override func tearDown() {
        documents.forEach { $0.cancelAllJobs(); $0.clearWorkingDirectory() }
        documents = []
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        tempFiles = []
        super.tearDown()
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mp3"),
                      "fixture \(name).mp3 missing from the test bundle")
    }

    private func makeDocument() -> (DocumentState, DocumentStateTests.EpisodeSyncSpy) {
        let doc = DocumentState()
        let spy = DocumentStateTests.EpisodeSyncSpy()
        doc.syncNotifier = spy
        // Never read the real app's settings from a test.
        doc.importConversionQuality = { nil }
        documents.append(doc)
        return (doc, spy)
    }

    /// A few seconds of stereo tone encoded at `quality`, as an import source.
    private func makeMP3(seconds: Double, quality: MP3Quality) async throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioReencodeTests-\(UUID().uuidString)")
        let wav = base.appendingPathExtension("wav")
        let mp3 = base.appendingPathExtension("mp3")
        tempFiles += [wav, mp3]
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let file = try AVAudioFile(forWriting: wav, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let count = AVAudioFrameCount(seconds * 44100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for i in 0..<Int(count) {
                samples[i] = Float(0.4 * sin(2 * .pi * (330.0 + Double(channel) * 110) * Double(i) / 44100))
            }
        }
        try file.write(from: buffer)
        try await AudioConversionService.encodeToMP3(from: wav, to: mp3, quality: quality)
        return mp3
    }

    private func waitUntilIdle(_ doc: DocumentState, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if !doc.isConverting && !doc.isLoading { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("conversion did not finish", file: file, line: line)
    }

    // MARK: - Policy

    func testImportPolicyOnlyConvertsFilesLargerThanTheTarget() {
        XCTAssertTrue(ReencodePolicy.shouldReencode(sourceKbps: 192, target: .standard))
        XCTAssertTrue(ReencodePolicy.shouldReencode(sourceKbps: 128, target: .medium))
        // Same bitrate, or a VBR average a hair over it: nothing to gain.
        XCTAssertFalse(ReencodePolicy.shouldReencode(sourceKbps: 128, target: .standard))
        XCTAssertFalse(ReencodePolicy.shouldReencode(sourceKbps: 133, target: .standard))
        // Never "convert" a small file up.
        XCTAssertFalse(ReencodePolicy.shouldReencode(sourceKbps: 64, target: .standard))
        // An unreadable bitrate leaves the file alone.
        XCTAssertFalse(ReencodePolicy.shouldReencode(sourceKbps: nil, target: .low))
    }

    // MARK: - Convert Audio

    func testConvertAudioReencodesAnMP3AndKeepsEverythingElse() async throws {
        let (doc, spy) = makeDocument()
        // One second of audio: shorter than FLAME's lookahead, so the whole
        // file comes out of the final flush.
        await doc.loadAudioFile(from: try fixture("ffmpeg-chapters-id3v2.3"), autoTranscribe: false)
        try await waitUntilIdle(doc)
        let before = try XCTUnwrap(doc.episode)
        XCTAssertFalse(before.chapters.isEmpty)
        let originalBytes = try Data(contentsOf: doc.workingMP3URL)
        let originalTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: doc.workingMP3URL))
        let revision = doc.audioRevision
        XCTAssertFalse(doc.canRevertEnhancement)

        doc.convertAudio(to: .low)
        XCTAssertTrue(doc.isConverting)
        XCTAssertTrue(doc.isReencoding)
        try await waitUntilIdle(doc)

        XCTAssertNil(doc.errorMessage)
        XCTAssertFalse(doc.isReencoding)
        XCTAssertNotEqual(try Data(contentsOf: doc.workingMP3URL), originalBytes)
        XCTAssertEqual(doc.audioRevision, revision + 1)
        XCTAssertEqual(spy.audioReplacements, [doc.id])

        // The model is untouched and the audio is still the same length.
        let after = try XCTUnwrap(doc.episode)
        XCTAssertEqual(after.title, before.title)
        XCTAssertEqual(after.chapters, before.chapters)
        XCTAssertEqual(after.duration, 1.0, accuracy: 0.1)
        let decoded = try AVAudioFile(forReading: doc.workingMP3URL)
        XCTAssertEqual(Double(decoded.length) / decoded.fileFormat.sampleRate, 1.0, accuracy: 0.1)

        // The old tag rides along on the new audio, so an export still
        // passes the source's own frames through.
        let newTag = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: doc.workingMP3URL))
        let carried = Set(newTag.frames.map(\.id))
        for id in Set(originalTag.frames.map(\.id)).subtracting(["TLEN", "TSSE"]) {
            XCTAssertTrue(carried.contains(id), "\(id) was dropped")
        }
        XCTAssertFalse(carried.contains("TSSE"), "the old encoder's settings describe the old audio")

        // Nothing left behind in the working folder.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: doc.workingDirectory.path)
            .filter { $0.hasPrefix("reencode-") }
        XCTAssertEqual(leftovers, [])

        // And the original comes back byte for byte.
        XCTAssertTrue(doc.canRevertEnhancement)
        doc.revertEnhancement()
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), originalBytes)
        XCTAssertFalse(doc.canRevertEnhancement)
    }

    func testConvertingTwiceStillRevertsToTheImportedAudio() async throws {
        let (doc, _) = makeDocument()
        await doc.loadAudioFile(from: try fixture("lame-params-id3v2.3"), autoTranscribe: false)
        try await waitUntilIdle(doc)
        let originalBytes = try Data(contentsOf: doc.workingMP3URL)

        doc.convertAudio(to: .medium)
        try await waitUntilIdle(doc)
        doc.convertAudio(to: .low)
        try await waitUntilIdle(doc)
        XCTAssertNil(doc.errorMessage)

        doc.revertEnhancement()
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), originalBytes)
    }

    func testCarriedTagLeavesOutStaleGaplessData() async throws {
        // Final Cut's tag has the iTunSMPB comment: the old file's exact
        // sample count, which would be wrong on re-encoded audio.
        let (doc, _) = makeDocument()
        await doc.loadAudioFile(from: try fixture("apple-final-cut-id3v2.2"), autoTranscribe: false)
        try await waitUntilIdle(doc)
        let oldComments = try XCTUnwrap(try ID3TagReader.readTag(fromFileAt: doc.workingMP3URL)).frames
            .filter { $0.id == "COMM" }.compactMap { ID3TagReader.comment(fromBody: $0.body)?.description }
        XCTAssertTrue(oldComments.contains("iTunSMPB"), "fixture no longer has the comment this test is about")

        doc.convertAudio(to: .low)
        try await waitUntilIdle(doc)
        XCTAssertNil(doc.errorMessage)

        let newComments = (try ID3TagReader.readTag(fromFileAt: doc.workingMP3URL))?.frames
            .filter { $0.id == "COMM" }.compactMap { ID3TagReader.comment(fromBody: $0.body)?.description } ?? []
        XCTAssertFalse(newComments.contains { $0.hasPrefix("iTun") })
    }

    func testCancelKeepsTheAudio() async throws {
        let (doc, spy) = makeDocument()
        await doc.loadAudioFile(from: try await makeMP3(seconds: 20, quality: .high), autoTranscribe: false)
        try await waitUntilIdle(doc)
        let originalBytes = try Data(contentsOf: doc.workingMP3URL)

        doc.convertAudio(to: .low)
        doc.cancelConversion()
        try await waitUntilIdle(doc)

        XCTAssertNil(doc.errorMessage)
        XCTAssertFalse(doc.isReencoding)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), originalBytes)
        XCTAssertFalse(doc.canRevertEnhancement)
        XCTAssertEqual(spy.audioReplacements, [])
    }

    // MARK: - Convert on import

    func testImportConvertsALargerMP3BeforeAnnouncingIt() async throws {
        let (doc, spy) = makeDocument()
        doc.importConversionQuality = { .low }
        let source = try await makeMP3(seconds: 4, quality: .veryHigh)

        await doc.loadAudioFile(from: source, autoTranscribe: false)
        // Still converting: sync has heard nothing, and a sweep asking for
        // the record is told there is no audio to send yet.
        XCTAssertTrue(doc.isConverting)
        XCTAssertEqual(spy.episodeChanges, [])
        XCTAssertNil(doc.syncSnapshot()?.audioFileURL)

        try await waitUntilIdle(doc)
        XCTAssertNil(doc.errorMessage)
        let measured = await AudioConversionService.bitrate(of: doc.workingMP3URL)
        let kbps = try XCTUnwrap(measured)
        XCTAssertEqual(Double(kbps), 64, accuracy: 6)
        // The import keeps one file, like any other converted import.
        XCTAssertFalse(doc.canRevertEnhancement)
        // The whole episode is declared once the audio is final.
        XCTAssertEqual(spy.episodeChangedKeys.last ?? ["x"], nil)
        XCTAssertNotNil(doc.syncSnapshot()?.audioFileURL)
    }

    func testImportLeavesASmallerMP3Alone() async throws {
        let (doc, spy) = makeDocument()
        doc.importConversionQuality = { .standard }
        let source = try await makeMP3(seconds: 4, quality: .low)
        let sourceBytes = try Data(contentsOf: source)

        await doc.loadAudioFile(from: source, autoTranscribe: false)
        XCTAssertFalse(doc.isConverting)
        XCTAssertEqual(try Data(contentsOf: doc.workingMP3URL), sourceBytes)
        XCTAssertEqual(spy.episodeChangedKeys.count, 1)
        XCTAssertEqual(spy.audioReplacements, [])
    }
}
