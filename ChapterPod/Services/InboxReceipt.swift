//
//  InboxReceipt.swift
//  ChapterPod
//
//  What the app reports back to the chapterize CLI after handling a drop.
//  InboxService writes one receipt per drop to Outbox/<dropID>.json in the
//  shared app group container (the drop's folder name is its id), whether
//  the import worked or not, so `chapterize --wait` can tell a script or an
//  agent what actually happened instead of only "handed over". The CLI
//  deletes a receipt once it has read it; receipts nobody collected are
//  pruned after a day.
//
//  The JSON shape is a contract with the CLI (mattbirchler/chapterize):
//  add fields, never rename or remove them.
//

import Foundation

struct InboxReceipt: Codable, Equatable {
    enum Status: String, Codable {
        case imported
        case failed
    }

    /// Where the episode's chapters came from: the CLI's chapters file, the
    /// audio file's own tag or markers, or nowhere.
    enum ChaptersSource: String, Codable {
        case file
        case audio
        case none
    }

    var schemaVersion = 1
    let dropID: String
    let status: Status
    /// Why the import failed. Nil when it worked.
    let error: String?
    /// The document's id (also its Shortcuts EpisodeEntity id).
    let documentID: String?
    let title: String?
    let showName: String?
    /// True when the CLI's show name matched a show in the library, false
    /// when it was only applied as a label (or none was given).
    let showMatched: Bool
    let durationSeconds: Double?
    let chapterCount: Int
    let chaptersSource: ChaptersSource
    let transcriptLines: Int
    /// True when an on-device transcription started for this episode and is
    /// still running (no subtitles were supplied and the user's
    /// "Transcribe on import" setting is on).
    let transcribing: Bool
    /// Things that did not stop the import but did not go as asked, such as
    /// a chapters file that could not be read.
    let warnings: [String]
    let appVersion: String
    let finishedAt: String

    static func failed(dropID: String, error: String, appVersion: String = InboxReceipt.currentAppVersion,
                       now: Date = Date()) -> InboxReceipt {
        InboxReceipt(dropID: dropID, status: .failed, error: error, documentID: nil, title: nil,
                     showName: nil, showMatched: false, durationSeconds: nil, chapterCount: 0,
                     chaptersSource: .none, transcriptLines: 0, transcribing: false, warnings: [],
                     appVersion: appVersion, finishedAt: ISO8601DateFormatter().string(from: now))
    }

    static var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }
}

/// Reads and writes receipts under Outbox/ in the app group container.
enum InboxReceiptStore {
    static func outboxURL(root: URL) -> URL {
        root.appendingPathComponent("Outbox", isDirectory: true)
    }

    static func receiptURL(dropID: String, root: URL) -> URL {
        outboxURL(root: root).appendingPathComponent("\(dropID).json")
    }

    /// Written atomically, so the CLI never reads half a receipt.
    static func write(_ receipt: InboxReceipt, root: URL) throws {
        try FileManager.default.createDirectory(at: outboxURL(root: root), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: receiptURL(dropID: receipt.dropID, root: root), options: .atomic)
    }

    /// Removes receipts nobody collected (the CLI ran without --wait).
    static func prune(root: URL, olderThan age: TimeInterval, now: Date = Date()) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: outboxURL(root: root), includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = now.addingTimeInterval(-age)
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }
}

/// Reads the chapters file a drop carries: Podcasting 2.0 chapters JSON
/// (`.json`, the format `JSONChapterService` already imports) or `TIME -
/// Title` lines (anything else), the same text Import from Text accepts.
enum InboxChapterLoader {
    enum LoadError: LocalizedError {
        case unreadable

        var errorDescription: String? {
            "the file is not UTF-8 text"
        }
    }

    static func load(from url: URL) async throws -> [Chapter] {
        if url.pathExtension.lowercased() == "json" {
            return try await JSONChapterService.parseChapters(from: url)
        }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
            throw LoadError.unreadable
        }
        return try TextChapterService.parseChapters(from: text)
    }
}
