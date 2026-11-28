//
//  ShowEntity.swift
//  ChapterPod
//
//  A Show from the Dashboard, exposed to Siri, Shortcuts and Spotlight.
//

import AppIntents
import CoreSpotlight
import Foundation

struct ShowEntity: AppEntity, IndexedEntity, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Show",
        numericFormat: "\(placeholder: .int) shows"
    )
    static let defaultQuery = ShowQuery()

    let id: String

    @Property(title: "Title")
    var title: String

    @Property(title: "Author")
    var artistName: String

    @Property(title: "Episode Count")
    var episodeCount: Int

    init(id: String, title: String, artistName: String, episodeCount: Int) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.episodeCount = episodeCount
    }

    init(show: Show) {
        self.init(
            id: show.id.uuidString,
            title: show.title,
            artistName: show.artistName,
            episodeCount: show.episodes.count
        )
    }

    var showID: UUID? { UUID(uuidString: id) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: artistName.isEmpty ? nil : "\(artistName)",
            image: .init(systemName: "antenna.radiowaves.left.and.right")
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = title
        attributes.artist = artistName.isEmpty ? nil : artistName
        attributes.contentDescription = episodeCount == 1
            ? "1 episode"
            : "\(episodeCount) episodes"
        attributes.keywords = ["podcast", "show"]
        return attributes
    }

    static func == (lhs: ShowEntity, rhs: ShowEntity) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.artistName == rhs.artistName
            && lhs.episodeCount == rhs.episodeCount
    }
}

struct ShowQuery: EntityStringQuery {
    @Dependency private var appState: AppState

    @MainActor
    private var allShows: [ShowEntity] {
        appState.showStore.shows.map(ShowEntity.init(show:))
    }

    @MainActor
    func entities(for identifiers: [ShowEntity.ID]) async throws -> [ShowEntity] {
        let wanted = Set(identifiers)
        return allShows.filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ShowEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return allShows }
        return allShows.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || $0.artistName.localizedCaseInsensitiveContains(needle)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [ShowEntity] {
        allShows
    }
}
