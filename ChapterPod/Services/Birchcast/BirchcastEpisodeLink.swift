//
//  BirchcastEpisodeLink.swift
//  ChapterPod
//
//  Which Birchcast draft an episode was sent to. Kept with the document and
//  synced over iCloud, so sending again, from this device or another one,
//  updates the same draft instead of creating a second.
//

import Foundation

nonisolated struct BirchcastEpisodeLink: Codable, Equatable, Sendable {
    /// The server the draft lives on. An id from one server means nothing
    /// on another, so a link is only used with the server it names.
    var server: String
    var showSlug: String
    var episodeID: String

    func belongs(to server: URL) -> Bool {
        self.server == server.absoluteString
    }

    /// One string for the CloudKit field: a single value keeps the three
    /// parts from ever being merged out of step by per-field sync.
    var encoded: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    init(server: String, showSlug: String, episodeID: String) {
        self.server = server
        self.showSlug = showSlug
        self.episodeID = episodeID
    }

    init?(encoded: String?) {
        guard let encoded, let data = encoded.data(using: .utf8),
              let link = try? JSONDecoder().decode(BirchcastEpisodeLink.self, from: data),
              !link.episodeID.isEmpty else { return nil }
        self = link
    }
}
