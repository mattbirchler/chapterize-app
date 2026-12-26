//
//  DocumentSessionStore.swift
//  ChapterPod
//

import Foundation

/// What a document needs to survive relaunch, minus the audio file itself.
struct DocumentSessionSnapshot {
    var originalFileName: String
    var episodeTitle: String
    var showName: String?
    var showID: UUID?
    var hasUnsavedChanges: Bool
    /// Chapters with imageData populated.
    var chapters: [Chapter]
    var artwork: Data?
    /// True for an episode that arrived from iCloud whose audio asset has not
    /// landed yet. Without it a placeholder would restore as an empty tab and
    /// be thrown away, and the cloud never redelivers an unchanged record.
    var awaitingRemoteAudio: Bool = false
    /// Monotonic counter identifying the audio content of current.mp3.
    var audioRevision: Int = 0
    /// Size of the episode's MP3 in bytes. Persisted so a placeholder still
    /// awaiting its audio can say how large the download is after a relaunch.
    var audioByteCount: Int64 = 0
    /// The Birchcast draft this episode was sent to, if it has been.
    var birchcastEpisode: BirchcastEpisodeLink?
}

/// Persists a document's session into its working directory as small files:
/// session.json (metadata + chapters, no image bytes), artwork.img,
/// chapter-images/<chapterID>.img, and position.json. Reads the legacy v1
/// session.json (inline base64 images, playbackPosition field) transparently.
///
/// Split this way so the 5-second playback position autosave writes a
/// ~100 byte file instead of re-encoding megabytes of artwork, and so the
/// sync layer can dirty exactly what changed.
struct DocumentSessionStore {
    let directory: URL

    private var sessionURL: URL { directory.appendingPathComponent("session.json") }
    private var artworkURL: URL { directory.appendingPathComponent("artwork.img") }
    private var positionURL: URL { directory.appendingPathComponent("position.json") }
    private var chapterImagesDir: URL { directory.appendingPathComponent("chapter-images") }

    // MARK: - Wire formats

    /// v2 session.json. `version` distinguishes it from v1, which had no such field.
    private struct SessionV2: Codable {
        var version: Int = 2
        var originalFileName: String
        var episodeTitle: String
        var showName: String?
        var showID: UUID?
        var hasUnsavedChanges: Bool
        var chapters: [ChapterV2]
        /// Absent in sessions written before placeholders existed.
        var awaitingRemoteAudio: Bool?
        /// Absent in sessions written before audio enhancement existed.
        var audioRevision: Int?
        /// Absent in sessions written before the sync indicator reported sizes.
        var audioByteCount: Int64?
        /// Absent until the episode is sent to Birchcast.
        var birchcastEpisode: BirchcastEpisodeLink?
    }

    /// Chapter minus image bytes; `hasImage` says whether chapter-images/<id>.img exists.
    private struct ChapterV2: Codable {
        var id: UUID
        var startTime: TimeInterval
        var title: String
        var linkURL: URL?
        var hasImage: Bool
    }

    /// The legacy format written by DocumentState.SessionData before this store existed.
    private struct SessionV1: Codable {
        let originalFileName: String
        let chapters: [Chapter]
        let hasUnsavedChanges: Bool
        var playbackPosition: TimeInterval = 0
        var showName: String?
        var artworkBase64: String?
        var showID: UUID?
        var episodeTitle: String?
    }

    private struct PositionFile: Codable {
        var position: TimeInterval
        var modifiedAt: Date
    }

    /// Image bytes this process last wrote, by file. Data is copy-on-write,
    /// so this shares storage with the models instead of duplicating it.
    private static var lastWrittenImages: [URL: Data] = [:]
    /// Session JSON this process last wrote, by file, so an unchanged
    /// session is not re-encoded to disk on every commit.
    private static var lastWrittenSessions: [URL: Data] = [:]
    /// Chapter image file names this process last left in each folder. The
    /// folder is only listed (to remove stale images) when that set changes.
    private static var lastImageNames: [URL: Set<String>] = [:]

    // MARK: - Save

    func save(_ snapshot: DocumentSessionSnapshot) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: chapterImagesDir.path) {
            // Gone (first save, recovery moved it, the working copy was
            // cleared): forget what this process thought was in it.
            try? fm.createDirectory(at: chapterImagesDir, withIntermediateDirectories: true)
            Self.lastImageNames[chapterImagesDir] = nil
        }

        var chapterRecords: [ChapterV2] = []
        var liveImageNames = Set<String>()
        for chapter in snapshot.chapters {
            let imageURL = chapterImagesDir.appendingPathComponent("\(chapter.id.uuidString).img")
            // hasImage records whether the bytes actually reached disk, not
            // whether the model had them: a failed write used to leave a
            // record that promised an image the next load could not find.
            var imageOnDisk = false
            if let imageData = chapter.imageData {
                // A title or time commit used to rewrite every chapter's art.
                // Skip bytes this process already wrote and that are still on disk.
                if Self.lastWrittenImages[imageURL] == imageData, fm.fileExists(atPath: imageURL.path) {
                    imageOnDisk = true
                    liveImageNames.insert(imageURL.lastPathComponent)
                } else {
                    do {
                        try imageData.write(to: imageURL, options: .atomic)
                        Self.lastWrittenImages[imageURL] = imageData
                        imageOnDisk = true
                        liveImageNames.insert(imageURL.lastPathComponent)
                    } catch {
                        print("⚠️ [DocumentSessionStore] Failed to save art for chapter '\(chapter.title)': \(error)")
                    }
                }
            } else {
                try? fm.removeItem(at: imageURL)
                Self.lastWrittenImages[imageURL] = nil
            }
            chapterRecords.append(ChapterV2(
                id: chapter.id, startTime: chapter.startTime, title: chapter.title,
                linkURL: chapter.linkURL, hasImage: imageOnDisk
            ))
        }
        // Drop images for chapters that no longer exist. Listing the folder
        // on every title edit was wasted work, so only look when the set of
        // images changed since this process last saved here.
        if Self.lastImageNames[chapterImagesDir] != liveImageNames {
            if let existing = try? fm.contentsOfDirectory(atPath: chapterImagesDir.path) {
                for name in existing where !liveImageNames.contains(name) {
                    try? fm.removeItem(at: chapterImagesDir.appendingPathComponent(name))
                }
            }
            Self.lastImageNames[chapterImagesDir] = liveImageNames
        }

        if let artwork = snapshot.artwork {
            if Self.lastWrittenImages[artworkURL] == artwork, fm.fileExists(atPath: artworkURL.path) {
                // Unchanged since this process last wrote it.
            } else {
                do {
                    try artwork.write(to: artworkURL, options: .atomic)
                    Self.lastWrittenImages[artworkURL] = artwork
                } catch {
                    print("⚠️ [DocumentSessionStore] Failed to save episode artwork: \(error)")
                }
            }
        } else {
            try? fm.removeItem(at: artworkURL)
            Self.lastWrittenImages[artworkURL] = nil
        }

        let session = SessionV2(
            originalFileName: snapshot.originalFileName,
            episodeTitle: snapshot.episodeTitle,
            showName: snapshot.showName,
            showID: snapshot.showID,
            hasUnsavedChanges: snapshot.hasUnsavedChanges,
            chapters: chapterRecords,
            awaitingRemoteAudio: snapshot.awaitingRemoteAudio,
            audioRevision: snapshot.audioRevision,
            audioByteCount: snapshot.audioByteCount,
            birchcastEpisode: snapshot.birchcastEpisode
        )
        do {
            let data = try JSONEncoder().encode(session)
            if Self.lastWrittenSessions[sessionURL] == data, fm.fileExists(atPath: sessionURL.path) { return }
            try data.write(to: sessionURL, options: .atomic)
            Self.lastWrittenSessions[sessionURL] = data
        } catch {
            print("⚠️ [DocumentSessionStore] Failed to save session: \(error)")
        }
    }

    /// - Parameter modifiedAt: when the position was actually set. A position
    ///   accepted from another device keeps that device's timestamp, so a
    ///   relaunch does not make this device look like the newer writer.
    func savePlaybackPosition(_ position: TimeInterval, modifiedAt: Date = Date()) {
        let file = PositionFile(position: position, modifiedAt: modifiedAt)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: positionURL, options: .atomic)
        }
    }

    // MARK: - Recovery

    /// Moves an undecodable session.json, and the chapter images that were
    /// keyed by its chapter IDs, into a timestamped `Recovery-…` folder inside
    /// the document directory. Nothing is deleted: the audio, artwork,
    /// transcript and position files stay where they are so the document can
    /// be rebuilt around them, and the moved files remain on disk for
    /// inspection. Returns the recovery folder, or nil if nothing was moved.
    @discardableResult
    func quarantineCorruptSession() -> URL? {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let recoveryDir = directory.appendingPathComponent("Recovery-\(formatter.string(from: Date()))")
        var movedAnything = false
        for source in [sessionURL, chapterImagesDir] where fm.fileExists(atPath: source.path) {
            do {
                try fm.createDirectory(at: recoveryDir, withIntermediateDirectories: true)
                try fm.moveItem(at: source, to: recoveryDir.appendingPathComponent(source.lastPathComponent))
                movedAnything = true
            } catch {
                print("⚠️ [DocumentSessionStore] Could not quarantine \(source.lastPathComponent): \(error)")
            }
        }
        return movedAnything ? recoveryDir : nil
    }

    // MARK: - Load

    /// Whether a session.json exists on disk, regardless of whether it's
    /// decodable. Lets callers distinguish "no session yet" from "session
    /// present but corrupt", since `load()` returns nil for both.
    func sessionFileExists() -> Bool {
        FileManager.default.fileExists(atPath: sessionURL.path)
    }

    func load() -> DocumentSessionSnapshot? {
        guard let data = try? Data(contentsOf: sessionURL) else { return nil }

        if let v2 = try? JSONDecoder().decode(SessionV2.self, from: data), v2.version >= 2 {
            let chapters = v2.chapters.map { record in
                Chapter(
                    id: record.id, startTime: record.startTime, title: record.title,
                    imageData: record.hasImage
                        ? try? Data(contentsOf: chapterImagesDir.appendingPathComponent("\(record.id.uuidString).img"))
                        : nil,
                    linkURL: record.linkURL
                )
            }
            return DocumentSessionSnapshot(
                originalFileName: v2.originalFileName,
                episodeTitle: v2.episodeTitle,
                showName: v2.showName,
                showID: v2.showID,
                hasUnsavedChanges: v2.hasUnsavedChanges,
                chapters: chapters,
                artwork: try? Data(contentsOf: artworkURL),
                awaitingRemoteAudio: v2.awaitingRemoteAudio ?? false,
                audioRevision: v2.audioRevision ?? 0,
                audioByteCount: v2.audioByteCount ?? 0,
                birchcastEpisode: v2.birchcastEpisode
            )
        }

        // v1 fallback: everything inline. Migrate position to position.json so
        // later loadPlaybackPosition() calls find it.
        guard let v1 = try? JSONDecoder().decode(SessionV1.self, from: data) else { return nil }
        if loadPlaybackPosition() == nil, v1.playbackPosition > 0 {
            savePlaybackPosition(v1.playbackPosition)
        }
        return DocumentSessionSnapshot(
            originalFileName: v1.originalFileName,
            episodeTitle: v1.episodeTitle ?? v1.originalFileName,
            showName: v1.showName,
            showID: v1.showID,
            hasUnsavedChanges: v1.hasUnsavedChanges,
            chapters: v1.chapters,
            artwork: v1.artworkBase64.flatMap { Data(base64Encoded: $0) }
        )
    }

    func loadPlaybackPosition() -> (position: TimeInterval, modifiedAt: Date)? {
        guard let data = try? Data(contentsOf: positionURL),
              let file = try? JSONDecoder().decode(PositionFile.self, from: data) else { return nil }
        return (file.position, file.modifiedAt)
    }
}
