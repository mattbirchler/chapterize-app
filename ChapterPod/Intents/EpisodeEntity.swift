//
//  EpisodeEntity.swift
//  ChapterPod
//
//  An episode open in Studio, as Siri, Shortcuts and Spotlight see it. The
//  entity id is the DocumentState id, which is stable for the life of the
//  document and identical on every device once iCloud sync has run.
//

import AppIntents
import CoreSpotlight
import Foundation

struct EpisodeEntity: AppEntity, IndexedEntity, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Episode",
        numericFormat: "\(placeholder: .int) episodes"
    )
    static let defaultQuery = EpisodeQuery()

    let id: String

    @Property(title: "Title")
    var title: String

    @Property(title: "Show")
    var showName: String?

    @Property(title: "Chapter Count")
    var chapterCount: Int

    @Property(title: "Duration")
    var duration: TimeInterval

    @Property(title: "Has Transcript")
    var hasTranscript: Bool

    init(id: String, title: String, showName: String?, chapterCount: Int, duration: TimeInterval, hasTranscript: Bool) {
        self.id = id
        self.title = title
        self.showName = showName
        self.chapterCount = chapterCount
        self.duration = duration
        self.hasTranscript = hasTranscript
    }

    /// Nil for an empty document (no audio loaded yet): those have nothing to
    /// open, search, or add chapters to.
    @MainActor
    init?(document: DocumentState) {
        guard let episode = document.episode else { return nil }
        self.init(
            id: document.id.uuidString,
            title: episode.title,
            showName: episode.showName,
            chapterCount: episode.chapters.count,
            duration: episode.duration,
            hasTranscript: !document.generatedSubtitles.isEmpty
        )
    }

    var documentID: UUID? { UUID(uuidString: id) }

    var displayRepresentation: DisplayRepresentation {
        let subtitle: String
        if let showName, !showName.isEmpty {
            subtitle = "\(showName) · \(TimeFormatter.durationString(from: duration))"
        } else {
            subtitle = TimeFormatter.durationString(from: duration)
        }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(subtitle)",
            image: .init(systemName: "waveform")
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .audio)
        attributes.title = title
        attributes.album = showName
        attributes.duration = NSNumber(value: duration)
        attributes.contentDescription = chapterCount == 1
            ? "1 chapter"
            : "\(chapterCount) chapters"
        attributes.keywords = ["podcast", "chapters", "episode"]
        return attributes
    }

    static func == (lhs: EpisodeEntity, rhs: EpisodeEntity) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.showName == rhs.showName
            && lhs.chapterCount == rhs.chapterCount
            && lhs.duration == rhs.duration
            && lhs.hasTranscript == rhs.hasTranscript
    }
}

struct EpisodeQuery: EntityStringQuery {
    @Dependency private var appState: AppState

    @MainActor
    private var allEpisodes: [EpisodeEntity] {
        appState.documents.compactMap(EpisodeEntity.init(document:))
    }

    @MainActor
    func entities(for identifiers: [EpisodeEntity.ID]) async throws -> [EpisodeEntity] {
        let wanted = Set(identifiers)
        return allEpisodes.filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [EpisodeEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return allEpisodes }
        return allEpisodes.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || ($0.showName?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    @MainActor
    func suggestedEntities() async throws -> [EpisodeEntity] {
        allEpisodes
    }
}
