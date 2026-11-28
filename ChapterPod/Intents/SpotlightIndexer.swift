//
//  SpotlightIndexer.swift
//  ChapterPod
//
//  Keeps the Spotlight semantic index in step with the open episodes and the
//  Dashboard's shows, which is what lets Spotlight and the new Siri find and
//  open them by name. The library is small (a handful of documents, a few
//  dozen shows), so every change simply replaces the whole index rather than
//  diffing: cheaper to reason about, and the debounce keeps the 5-second
//  playback position saves from touching it at all.
//

import AppIntents
import Combine
import CoreSpotlight
import Foundation

@MainActor
final class SpotlightIndexer {
    private var cancellables = Set<AnyCancellable>()
    private var pending: Task<Void, Never>?
    private var lastEpisodes: [EpisodeEntity] = []
    private var lastShows: [ShowEntity] = []
    private var hasIndexedOnce = false

    /// Debounce window. Long enough to fold a burst of chapter edits into one
    /// write, short enough that a freshly imported episode is searchable
    /// before the user thinks to look for it.
    private let debounce: Duration = .seconds(2)

    func start(appState: AppState) {
        appState.objectWillChange
            .sink { [weak self, weak appState] _ in
                guard let self, let appState else { return }
                self.schedule(appState: appState)
            }
            .store(in: &cancellables)

        appState.showStore.$shows
            .sink { [weak self, weak appState] _ in
                guard let self, let appState else { return }
                self.schedule(appState: appState)
            }
            .store(in: &cancellables)

        schedule(appState: appState)
    }

    private func schedule(appState: AppState) {
        pending?.cancel()
        pending = Task { [weak self, weak appState] in
            try? await Task.sleep(for: self?.debounce ?? .seconds(2))
            guard !Task.isCancelled, let self, let appState else { return }
            await self.reindexIfChanged(appState: appState)
        }
    }

    private func reindexIfChanged(appState: AppState) async {
        // objectWillChange fires before the mutation lands; by the time the
        // debounce elapses the new values are in place.
        let episodes = appState.documents.compactMap(EpisodeEntity.init(document:))
        let shows = appState.showStore.shows.map(ShowEntity.init(show:))

        guard !hasIndexedOnce || episodes != lastEpisodes || shows != lastShows else { return }
        hasIndexedOnce = true
        lastEpisodes = episodes
        lastShows = shows

        let index = CSSearchableIndex.default()
        do {
            try await index.deleteAppEntities(ofType: EpisodeEntity.self)
            try await index.deleteAppEntities(ofType: ShowEntity.self)
            if !episodes.isEmpty {
                try await index.indexAppEntities(episodes)
            }
            if !shows.isEmpty {
                try await index.indexAppEntities(shows)
            }
        } catch {
            // Spotlight is best-effort: a failed write just means the next
            // change re-tries with the full set again.
            print("⚠️ Spotlight reindex failed: \(error)")
        }
    }
}
