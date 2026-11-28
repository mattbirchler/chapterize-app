//
//  Episode.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation

/// `nonisolated` and `Sendable` so an export can run off the main thread.
nonisolated struct Episode: Sendable {
    var title: String
    var showName: String?
    var artwork: Data?
    var duration: TimeInterval
    var chapters: [Chapter]
    var sourceURL: URL?

    init(
        title: String,
        showName: String? = nil,
        artwork: Data? = nil,
        duration: TimeInterval = 0,
        chapters: [Chapter] = [],
        sourceURL: URL? = nil
    ) {
        self.title = title
        self.showName = showName
        self.artwork = artwork
        self.duration = duration
        self.chapters = chapters
        self.sourceURL = sourceURL
    }
}
