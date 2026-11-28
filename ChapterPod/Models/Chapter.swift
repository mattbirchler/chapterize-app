//
//  Chapter.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation

/// `nonisolated` and `Sendable` so an export can run off the main thread.
nonisolated struct Chapter: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var startTime: TimeInterval
    var title: String
    var imageData: Data?
    var linkURL: URL?

    init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        title: String,
        imageData: Data? = nil,
        linkURL: URL? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.title = title
        self.imageData = imageData
        self.linkURL = linkURL
    }
}

/// `nonisolated`, because the project defaults to MainActor isolation and the
/// video renderer sorts chapters from its off-main frame work.
nonisolated extension Array where Element == Chapter {

    /// Chapters in start-time order, keeping the existing relative order of any
    /// that share a start time.
    ///
    /// Swift's `sort` is not stable, so two chapters on the same second could
    /// swap places on every single edit: the list rows jumped around while the
    /// user was typing, and anything derived from the order (which of the two
    /// draws first in the transcript, which one an index-based delete hits)
    /// changed with them. Decorating with the current index makes the order
    /// depend only on the data.
    func sortedByStartTime() -> [Chapter] {
        enumerated()
            .sorted {
                $0.element.startTime == $1.element.startTime
                    ? $0.offset < $1.offset
                    : $0.element.startTime < $1.element.startTime
            }
            .map(\.element)
    }

    mutating func sortByStartTime() {
        self = sortedByStartTime()
    }
}
