//
//  ID3CommentScanner.swift
//  ChapterPod
//
//  Created by Matt Birchler on 8/13/26.
//

import Foundation

/// Extracts comment frames (COM/COMM) straight from a file's raw tag bytes,
/// via `ID3TagReader`.
///
/// This exists because OutcastID3 cannot round-trip every source tag:
/// - It misparses ID3v2.2 frame sizes (reads 4 bytes for a 3-byte field), so a
///   v2.2 tag yields no usable frames at all.
/// - v2.2 frame IDs are 3 characters ("COM"), which never match its typed
///   "COMM" parser.
/// - Unrecognized frames become version-stamped RawFrames that throw
///   versionMismatch when written into a v2.3 tag, and the write loop drops
///   them silently.
///
/// Apple-encoded MP3s store their exact sample count in an "iTunSMPB" comment
/// frame, often inside a v2.2 tag. Losing it makes Core Audio overestimate the
/// duration from the packet count, and decoders that read to the reported
/// length fail on the final packet. This scanner recovers those comments so
/// ID3Service can carry them into the rewritten tag.
enum ID3CommentScanner {
    struct Comment: Equatable {
        let language: String
        let description: String
        let text: String
    }

    /// Comment frames whose description marks them as Apple metadata
    /// (iTunSMPB, iTunNORM, iTunes_CDDB_*). These describe the audio stream,
    /// which tag rewrites leave untouched, so they stay valid verbatim.
    static func iTunesComments(inFileAt url: URL) -> [Comment] {
        allComments(inFileAt: url).filter { $0.description.hasPrefix("iTun") }
    }

    static func allComments(inFileAt url: URL) -> [Comment] {
        guard let tag = try? ID3TagReader.readTag(fromFileAt: url) else { return [] }
        return comments(inFrames: tag.frames)
    }

    /// Walks the frames region of a tag (everything after the 10-byte tag
    /// header, already de-unsynchronized) and returns every comment frame.
    static func comments(inTagBytes bytes: [UInt8], majorVersion: Int) -> [Comment] {
        comments(inFrames: ID3TagReader.frames(inTagBytes: bytes, majorVersion: majorVersion))
    }

    private static func comments(inFrames frames: [ID3Frame]) -> [Comment] {
        frames.compactMap { frame -> Comment? in
            guard frame.id == "COMM", let parsed = ID3TagReader.comment(fromBody: frame.body) else { return nil }
            return Comment(language: parsed.language, description: parsed.description, text: parsed.text)
        }
    }
}
