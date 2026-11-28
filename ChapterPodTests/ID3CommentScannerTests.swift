//
//  ID3CommentScannerTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct ID3CommentScannerTests {

    static let smpbText = " 00000000 00000210 00000993 000000000A453CDD 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000"

    // MARK: - Fixture builders

    /// COM frame body shared by every ID3 version: encoding byte, language,
    /// terminated description, text.
    private func commentBody(description: String, text: String) -> [UInt8] {
        [0x00] + Array("eng".utf8) + Array(description.utf8) + [0x00] + Array(text.utf8)
    }

    private func v2_2Frame(id: String, body: [UInt8]) -> [UInt8] {
        let size = body.count
        return Array(id.utf8)
            + [UInt8((size >> 16) & 0xff), UInt8((size >> 8) & 0xff), UInt8(size & 0xff)]
            + body
    }

    private func v2_3Frame(id: String, body: [UInt8]) -> [UInt8] {
        let size = body.count
        return Array(id.utf8)
            + [UInt8((size >> 24) & 0xff), UInt8((size >> 16) & 0xff), UInt8((size >> 8) & 0xff), UInt8(size & 0xff)]
            + [0x00, 0x00] // frame flags
            + body
    }

    private func tag(majorVersion: UInt8, frames: [UInt8], padding: Int = 0) -> [UInt8] {
        let size = frames.count + padding
        let sizeBytes: [UInt8] = [
            UInt8((size >> 21) & 0x7f), UInt8((size >> 14) & 0x7f),
            UInt8((size >> 7) & 0x7f), UInt8(size & 0x7f),
        ]
        return Array("ID3".utf8) + [majorVersion, 0x00, 0x00] + sizeBytes
            + frames + [UInt8](repeating: 0, count: padding)
    }

    private func writeTempFile(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ID3CommentScannerTests-\(UUID().uuidString).mp3")
        try Data(bytes).write(to: url)
        return url
    }

    // MARK: - In-memory frame walking

    @Test func findsCommentInV2_2TagAfterOtherFrames() {
        let frames = v2_2Frame(id: "TT2", body: [0x00] + Array("Episode Title".utf8))
            + v2_2Frame(id: "COM", body: commentBody(description: "iTunSMPB", text: Self.smpbText))
        let comments = ID3CommentScanner.comments(inTagBytes: frames, majorVersion: 2)

        #expect(comments == [ID3CommentScanner.Comment(language: "eng", description: "iTunSMPB", text: Self.smpbText)])
    }

    @Test func findsCommentInV2_3Tag() {
        let frames = v2_3Frame(id: "TIT2", body: [0x00] + Array("Episode Title".utf8))
            + v2_3Frame(id: "COMM", body: commentBody(description: "iTunNORM", text: " 00000100"))
        let comments = ID3CommentScanner.comments(inTagBytes: frames, majorVersion: 3)

        #expect(comments == [ID3CommentScanner.Comment(language: "eng", description: "iTunNORM", text: " 00000100")])
    }

    @Test func stopsAtPadding() {
        let frames = v2_2Frame(id: "COM", body: commentBody(description: "iTunSMPB", text: "x"))
            + [UInt8](repeating: 0, count: 64)
        let comments = ID3CommentScanner.comments(inTagBytes: frames, majorVersion: 2)

        #expect(comments.count == 1)
    }

    @Test func toleratesTruncatedTag() {
        let frames = v2_2Frame(id: "COM", body: commentBody(description: "iTunSMPB", text: "x"))
        let truncated = Array(frames.dropLast(3))
        #expect(ID3CommentScanner.comments(inTagBytes: truncated, majorVersion: 2).isEmpty)
    }

    // MARK: - File-level scan

    @Test func readsITunesCommentsFromV2_2File() throws {
        let frames = v2_2Frame(id: "COM", body: commentBody(description: "iTunSMPB", text: Self.smpbText))
            + v2_2Frame(id: "COM", body: commentBody(description: "Just a note", text: "hello"))
        let url = try writeTempFile(tag(majorVersion: 2, frames: frames) + [0xff, 0xfb, 0x90, 0x00])
        defer { try? FileManager.default.removeItem(at: url) }

        let iTunes = ID3CommentScanner.iTunesComments(inFileAt: url)
        #expect(iTunes.map(\.description) == ["iTunSMPB"])

        let all = ID3CommentScanner.allComments(inFileAt: url)
        #expect(all.map(\.description) == ["iTunSMPB", "Just a note"])
    }

    @Test func fileWithoutTagYieldsNothing() throws {
        let url = try writeTempFile([0xff, 0xfb, 0x90, 0x00, 0x01, 0x02])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(ID3CommentScanner.allComments(inFileAt: url).isEmpty)
    }

    // MARK: - End-to-end through ID3Service.writeEpisode

    @Test func exportPreservesITunSMPBFromV2_2Source() throws {
        let audioBytes: [UInt8] = [0xff, 0xfb, 0x90, 0x00] + (0..<256).map { UInt8($0 % 251) }
        let frames = v2_2Frame(id: "COM", body: commentBody(description: "iTunSMPB", text: Self.smpbText))
        let sourceURL = try writeTempFile(tag(majorVersion: 2, frames: frames) + audioBytes)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ID3CommentScannerTests-out-\(UUID().uuidString).mp3")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: outputURL)
        }

        var episode = Episode(title: "Test", duration: 60, sourceURL: sourceURL)
        episode.chapters = [Chapter(startTime: 0, title: "Intro")]
        try ID3Service().writeEpisode(episode, to: outputURL)

        let comments = ID3CommentScanner.allComments(inFileAt: outputURL)
        #expect(comments.contains(ID3CommentScanner.Comment(language: "eng", description: "iTunSMPB", text: Self.smpbText)))

        // The audio stream must come through byte for byte.
        let output = [UInt8](try Data(contentsOf: outputURL))
        #expect(output.suffix(audioBytes.count).elementsEqual(audioBytes))
    }

    @Test func exportDoesNotDuplicateCommentsAV2_3SourceAlreadyPreserves() throws {
        let audioBytes: [UInt8] = [0xff, 0xfb, 0x90, 0x00]
        let frames = v2_3Frame(id: "COMM", body: commentBody(description: "iTunSMPB", text: Self.smpbText))
        let sourceURL = try writeTempFile(tag(majorVersion: 3, frames: frames) + audioBytes)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ID3CommentScannerTests-out-\(UUID().uuidString).mp3")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: outputURL)
        }

        var episode = Episode(title: "Test", duration: 60, sourceURL: sourceURL)
        episode.chapters = [Chapter(startTime: 0, title: "Intro")]
        try ID3Service().writeEpisode(episode, to: outputURL)

        let smpbCount = ID3CommentScanner.allComments(inFileAt: outputURL)
            .filter { $0.description == "iTunSMPB" }
            .count
        #expect(smpbCount == 1)
    }
}
