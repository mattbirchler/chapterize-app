//
//  ShowStore.swift
//  ChapterPod
//

import Foundation
import Combine
import SwiftUI

/// Sync's view of show mutations; CloudSyncService conforms.
protocol ShowSyncNotifying: AnyObject {
    func showChanged(_ id: UUID)
    func showDeleted(_ id: UUID)
}

/// Owns the user's shows: JSON persistence, one-time migration from the old
/// ShowProfiles file, and ordering.
@MainActor
final class ShowStore: ObservableObject {
    @Published private(set) var shows: [Show] = []

    weak var syncNotifier: ShowSyncNotifying?

    private let showsURL: URL
    private let legacyProfilesURL: URL

    init(directory: URL? = nil, legacyProfilesURL: URL? = nil) {
        let fm = FileManager.default
        let dir = directory ?? {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ChapterPod").appendingPathComponent("Shows")
        }()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.showsURL = dir.appendingPathComponent("shows.json")
        self.legacyProfilesURL = legacyProfilesURL ?? {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ShowProfiles").appendingPathComponent("profiles.json")
        }()
        load()
    }

    // MARK: - Persistence

    private func load() {
        let fm = FileManager.default
        if fm.fileExists(atPath: showsURL.path) {
            do {
                let data = try Data(contentsOf: showsURL)
                shows = try JSONDecoder().decode([Show].self, from: data).sorted { $0.sortOrder < $1.sortOrder }
            } catch {
                print("⚠️ [ShowStore] Failed to load shows: \(error)")
            }
            return
        }
        migrateLegacyProfilesIfPresent()
    }

    /// The old ShowProfile format, decoded only during one-time migration.
    private struct LegacyShowProfile: Codable {
        let id: UUID
        var name: String
        var matchPattern: String
        var artwork: Data?
        var createdAt: Date
    }

    /// Old profiles become feed-less shows. The legacy file is left in place;
    /// it is simply never read again once shows.json exists.
    private func migrateLegacyProfilesIfPresent() {
        guard FileManager.default.fileExists(atPath: legacyProfilesURL.path) else { return }
        do {
            let data = try Data(contentsOf: legacyProfilesURL)
            let profiles = try JSONDecoder().decode([LegacyShowProfile].self, from: data)
                .sorted { $0.createdAt < $1.createdAt }
            shows = profiles.enumerated().map { index, profile in
                var show = Show(title: profile.name)
                show.artworkData = profile.artwork
                show.dateAdded = profile.createdAt
                show.sortOrder = index
                return show
            }
            save()
            print("📝 [ShowStore] Migrated \(shows.count) show profiles to shows")
        } catch {
            print("⚠️ [ShowStore] Profile migration failed: \(error)")
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(shows)
            try data.write(to: showsURL, options: .atomic)
        } catch {
            print("⚠️ [ShowStore] Failed to save shows: \(error)")
        }
    }

    // MARK: - CRUD

    func add(_ show: Show) {
        var new = show
        new.sortOrder = (shows.map(\.sortOrder).max() ?? -1) + 1
        shows.append(new)
        save()
        syncNotifier?.showChanged(new.id)
    }

    func update(_ show: Show) {
        guard let index = shows.firstIndex(where: { $0.id == show.id }) else { return }
        let old = shows[index]
        shows[index] = show
        save()
        if Show.syncedFieldsDiffer(old, show) {
            syncNotifier?.showChanged(show.id)
        }
    }

    func delete(_ show: Show) {
        shows.removeAll { $0.id == show.id }
        let oldOrders = Dictionary(uniqueKeysWithValues: shows.map { ($0.id, $0.sortOrder) })
        normalizeSortOrder()
        save()
        syncNotifier?.showDeleted(show.id)
        for survivor in shows where oldOrders[survivor.id] != survivor.sortOrder {
            syncNotifier?.showChanged(survivor.id)
        }
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        let oldOrders = Dictionary(uniqueKeysWithValues: shows.map { ($0.id, $0.sortOrder) })
        shows.move(fromOffsets: fromOffsets, toOffset: toOffset)
        normalizeSortOrder()
        save()
        for show in shows where oldOrders[show.id] != show.sortOrder {
            syncNotifier?.showChanged(show.id)
        }
    }

    private func normalizeSortOrder() {
        for (index, _) in shows.enumerated() where shows[index].sortOrder != index {
            shows[index].sortOrder = index
        }
    }

    // MARK: - Lookup

    func show(id: UUID) -> Show? {
        shows.first { $0.id == id }
    }

    // MARK: - Sync (remote changes; never re-notify sync)

    func applyRemote(_ show: Show) {
        if let index = shows.firstIndex(where: { $0.id == show.id }) {
            // Keep every per-device cache field; take the synced fields.
            var updated = shows[index]
            updated.title = show.title
            updated.artistName = show.artistName
            updated.podcastId = show.podcastId
            updated.feedURL = show.feedURL
            updated.applePodcastsURL = show.applePodcastsURL
            updated.spotifyURL = show.spotifyURL
            updated.youtubeChannelURL = show.youtubeChannelURL
            updated.castroURL = show.castroURL
            updated.accentColorHex = show.accentColorHex
            updated.dateAdded = show.dateAdded
            updated.sortOrder = show.sortOrder
            if show.podcastId == nil, let artwork = show.artworkData {
                updated.artworkData = artwork
            }
            shows[index] = updated
        } else {
            shows.append(show)
        }
        shows.sort { $0.sortOrder < $1.sortOrder }
        save()
    }

    func applyRemoteDeletion(id: UUID) {
        shows.removeAll { $0.id == id }
        save()
    }

    /// First-sync dedupe: fold a pre-sync local show's caches into its merged
    /// remote twin, drop the local row, and upsert the merged record over
    /// whatever's already in `shows` for that (remote) id. `applyRemote` has
    /// typically already appended the remote twin under its own id by the
    /// time this runs, so a naive overwrite of the local row would leave two
    /// rows sharing `merged.id` (a duplicate Identifiable id that corrupts
    /// SwiftUI lists and persists to disk). Removing the local row first and
    /// upserting keeps exactly one row per id.
    /// Ongoing dedupe: a fetched show turned out to be a twin of a local one
    /// under a different id. Folds them into a single row under `merged.id`
    /// (the deterministic survivor) and drops the loser, whether the loser is
    /// the local row or a row `applyRemote` had already added for the remote.
    func mergeRemoteTwin(localID: UUID, remoteID: UUID, merged: Show) {
        let loserID = merged.id == localID ? remoteID : localID
        if loserID != localID {
            shows.removeAll { $0.id == loserID }
        }
        replaceForDedupe(localID: localID, with: merged)
    }

    func replaceForDedupe(localID: UUID, with merged: Show) {
        guard let localIndex = shows.firstIndex(where: { $0.id == localID }) else { return }
        let local = shows[localIndex]
        shows.remove(at: localIndex)
        var replacement = merged
        // Local caches are per-device and the local copy's are fresher.
        replacement.episodes = local.episodes
        replacement.unseenEpisodeCount = local.unseenEpisodeCount
        replacement.lastRefreshed = local.lastRefreshed
        if replacement.artworkData == nil { replacement.artworkData = local.artworkData }
        if let existing = shows.firstIndex(where: { $0.id == replacement.id }) {
            shows[existing] = replacement
        } else {
            shows.append(replacement)
        }
        save()
    }
}
