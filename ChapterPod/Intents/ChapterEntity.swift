//
//  ChapterEntity.swift
//  ChapterPod
//
//  One chapter of an open episode. Chapters are what a Shortcut is most
//  likely to want as structured data (to build show notes, a YouTube
//  description, a blog post), so they carry both the raw start time and the
//  formatted one.
//

import AppIntents
import Foundation

struct ChapterEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Chapter",
        numericFormat: "\(placeholder: .int) chapters"
    )
    static let defaultQuery = ChapterQuery()

    /// `<documentID>/<chapterID>` so a chapter id alone can find its episode.
    let id: String

    @Property(title: "Title")
    var title: String

    @Property(title: "Start Time")
    var startTime: TimeInterval

    @Property(title: "Start Time (Formatted)")
    var formattedStartTime: String

    @Property(title: "Link")
    var linkURL: URL?

    @Property(title: "Episode")
    var episode: EpisodeEntity

    init(chapter: Chapter, episode: EpisodeEntity) {
        self.id = Self.makeID(documentID: episode.id, chapterID: chapter.id)
        self.title = chapter.title
        self.startTime = chapter.startTime
        self.formattedStartTime = TimeFormatter.string(from: chapter.startTime)
        self.linkURL = chapter.linkURL
        self.episode = episode
    }

    static func makeID(documentID: String, chapterID: UUID) -> String {
        "\(documentID)/\(chapterID.uuidString)"
    }

    /// Splits a composite id back into its parts, nil when it is not one.
    static func parseID(_ id: String) -> (documentID: UUID, chapterID: UUID)? {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let documentID = UUID(uuidString: parts[0]),
              let chapterID = UUID(uuidString: parts[1]) else { return nil }
        return (documentID, chapterID)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(formattedStartTime) · \(episode.title)",
            image: .init(systemName: "bookmark")
        )
    }

    static func == (lhs: ChapterEntity, rhs: ChapterEntity) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.startTime == rhs.startTime
            && lhs.linkURL == rhs.linkURL
    }
}

struct ChapterQuery: EntityQuery {
    @Dependency private var appState: AppState

    @MainActor
    func entities(for identifiers: [ChapterEntity.ID]) async throws -> [ChapterEntity] {
        identifiers.compactMap { id in
            guard let parsed = ChapterEntity.parseID(id),
                  let document = appState.documents.first(where: { $0.id == parsed.documentID }),
                  let episode = EpisodeEntity(document: document),
                  let chapter = document.episode?.chapters.first(where: { $0.id == parsed.chapterID })
            else { return nil }
            return ChapterEntity(chapter: chapter, episode: episode)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [ChapterEntity] {
        guard let document = appState.selectedDocument,
              let episode = EpisodeEntity(document: document) else { return [] }
        return (document.episode?.chapters ?? []).map { ChapterEntity(chapter: $0, episode: episode) }
    }
}
