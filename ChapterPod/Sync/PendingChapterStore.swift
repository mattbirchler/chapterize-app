//
//  PendingChapterStore.swift
//  ChapterPod
//

import Foundation

/// Disk-backed holding area for Chapter records that arrive from iCloud before
/// the Episode record they belong to.
///
/// CloudKit batches are unordered and the sync engine's change token advances
/// whether or not a fetched record was applied, so an unchanged episode record
/// is never redelivered and a chapter that was only held in memory would be
/// lost for good if the app relaunched before its episode landed. Chapters are
/// therefore staged on disk, in the working directory the episode will use
/// (`<workingCopyRoot>/<episodeID>/pending-chapters/<chapterID>.json`), the
/// same place remote audio is staged ahead of its episode. Draining that
/// directory when the episode arrives is what gives the chapters a home.
struct PendingChapterStore {
    let root: URL

    init(root: URL? = nil) {
        self.root = root ?? AppState.workingCopyRoot
    }

    private func directory(for episodeID: UUID) -> URL {
        root.appendingPathComponent(episodeID.uuidString).appendingPathComponent("pending-chapters")
    }

    private func fileURL(episodeID: UUID, chapterID: UUID) -> URL {
        directory(for: episodeID).appendingPathComponent("\(chapterID.uuidString).json")
    }

    /// Holds a chapter for an episode that has not arrived yet. A newer copy of
    /// the same chapter replaces the older one.
    func stage(_ chapter: Chapter, episodeID: UUID) {
        let dir = directory(for: episodeID)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(chapter)
            try data.write(to: fileURL(episodeID: episodeID, chapterID: chapter.id), options: .atomic)
        } catch {
            print("⚠️ [Sync] Failed to stage chapter '\(chapter.title)' for an episode that has not arrived yet: \(error)")
        }
    }

    /// Every chapter staged for an episode, without removing them.
    func chapters(for episodeID: UUID) -> [Chapter] {
        let dir = directory(for: episodeID)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names
            .filter { $0.hasSuffix(".json") }
            .sorted()
            .compactMap { name -> Chapter? in
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
                return try? JSONDecoder().decode(Chapter.self, from: data)
            }
    }

    /// Returns and forgets every chapter staged for an episode.
    func drain(episodeID: UUID) -> [Chapter] {
        let staged = chapters(for: episodeID)
        try? FileManager.default.removeItem(at: directory(for: episodeID))
        return staged
    }

    /// Forgets everything staged for an episode (it was deleted remotely).
    func removeAll(for episodeID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: episodeID))
    }

    /// Forgets a single staged chapter wherever it is waiting (it was deleted
    /// remotely while still ahead of its episode).
    func remove(chapterID: UUID) {
        let fm = FileManager.default
        guard let episodeDirs = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for name in episodeDirs {
            guard let episodeID = UUID(uuidString: name) else { continue }
            let url = fileURL(episodeID: episodeID, chapterID: chapterID)
            guard fm.fileExists(atPath: url.path) else { continue }
            try? fm.removeItem(at: url)
            if chapters(for: episodeID).isEmpty {
                try? fm.removeItem(at: directory(for: episodeID))
            }
        }
    }
}
