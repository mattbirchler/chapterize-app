//
//  ShowStoreTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@MainActor
struct ShowStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShowStoreTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func migratesLegacyProfiles() throws {
        let dir = makeTempDir()
        let legacyURL = dir.appendingPathComponent("profiles.json")
        // Hand-built legacy profiles.json (the ShowProfile type no longer exists).
        let artworkBase64 = Data([1, 2, 3]).base64EncodedString()
        let legacyJSON = """
        [
          {"id": "\(UUID().uuidString)", "name": "A Show", "matchPattern": "ashow",
           "createdAt": 700000000},
          {"id": "\(UUID().uuidString)", "name": "B Show", "matchPattern": "bshow",
           "artwork": "\(artworkBase64)", "createdAt": 700000100}
        ]
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)

        let store = ShowStore(directory: dir, legacyProfilesURL: legacyURL)
        #expect(store.shows.count == 2)
        #expect(store.shows[0].title == "A Show")
        #expect(store.shows[0].podcastId == nil)
        #expect(store.shows[1].artworkData == Data([1, 2, 3]))

        // Migration persisted: a second store reads shows.json, not the legacy file.
        let store2 = ShowStore(directory: dir, legacyProfilesURL: legacyURL)
        #expect(store2.shows.count == 2)
    }

    @Test func reorderPersists() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "One"))
        store.add(Show(title: "Two"))
        store.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.shows.map(\.title) == ["Two", "One"])

        let store2 = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        #expect(store2.shows.map(\.title) == ["Two", "One"])
    }

    @MainActor
    final class SyncSpy: ShowSyncNotifying {
        var changed: [UUID] = []
        var deleted: [UUID] = []
        func showChanged(_ id: UUID) { changed.append(id) }
        func showDeleted(_ id: UUID) { deleted.append(id) }
    }

    @Test func mutationsNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        let spy = SyncSpy()
        store.syncNotifier = spy

        var show = Show(title: "One")
        store.add(show)
        #expect(spy.changed == [show.id])

        show.spotifyURL = "https://spotify.example"
        store.update(show)
        #expect(spy.changed.count == 2)

        store.delete(show)
        #expect(spy.deleted == [show.id])
    }

    @Test func cacheOnlyUpdatesDoNotNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        var show = Show(title: "Refresh Me")
        show.podcastId = "77"
        store.add(show)
        let spy = SyncSpy()
        store.syncNotifier = spy

        // What ShowRefreshService does on every feed refresh: caches only.
        var refreshed = store.show(id: show.id)!
        refreshed.episodes = [FeedEpisode(title: "new ep")]
        refreshed.lastRefreshed = Date()
        refreshed.ratingAverage = 4.2
        refreshed.unseenEpisodeCount = 1
        store.update(refreshed)
        #expect(spy.changed.isEmpty)
    }

    @Test func reorderNotifiesEveryShow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "A"))
        store.add(Show(title: "B"))
        let spy = SyncSpy()
        store.syncNotifier = spy
        store.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(Set(spy.changed) == Set(store.shows.map(\.id)))
    }

    @Test func moveOnlyNotifiesShowsWhoseSortOrderChanged() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "A"))
        store.add(Show(title: "B"))
        store.add(Show(title: "C"))
        let ids = store.shows.map(\.id)   // [A, B, C]
        let spy = SyncSpy()
        store.syncNotifier = spy

        // Move C (index 2) to the front: A and B both shift down one slot, C moves to 0.
        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.shows.map(\.title) == ["C", "A", "B"])
        #expect(Set(spy.changed) == Set(ids))
    }

    @Test func deleteOnlyNotifiesSurvivorsWhoseSortOrderChanged() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "A"))
        store.add(Show(title: "B"))
        let last = Show(title: "C")
        store.add(last)
        let spy = SyncSpy()
        store.syncNotifier = spy

        // Deleting the last show leaves the survivors' sortOrders untouched.
        store.delete(last)
        #expect(spy.deleted == [last.id])
        #expect(spy.changed.isEmpty)
    }

    @Test func deletingMiddleShowNotifiesShiftedSurvivors() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        store.add(Show(title: "A"))
        let middle = Show(title: "B")
        store.add(middle)
        store.add(Show(title: "C"))
        let survivingIDs = Set(store.shows.filter { $0.id != middle.id }.map(\.id))
        let spy = SyncSpy()
        store.syncNotifier = spy

        // Deleting the middle show shifts C's sortOrder down; A's is untouched.
        store.delete(middle)
        #expect(spy.deleted == [middle.id])
        #expect(spy.changed.count == 1)
        #expect(Set(spy.changed).isSubset(of: survivingIDs))
    }

    @Test func applyRemoteDoesNotNotifySync() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        let spy = SyncSpy()
        store.syncNotifier = spy

        var remote = Show(title: "From Cloud")
        remote.sortOrder = 0
        store.applyRemote(remote)
        #expect(store.shows.map(\.title) == ["From Cloud"])
        #expect(spy.changed.isEmpty)

        remote.title = "Renamed In Cloud"
        store.applyRemote(remote)
        #expect(store.shows.map(\.title) == ["Renamed In Cloud"])

        store.applyRemoteDeletion(id: remote.id)
        #expect(store.shows.isEmpty)
        #expect(spy.deleted.isEmpty)
    }

    @Test func applyRemotePreservesLocalCaches() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        var show = Show(title: "Cached")
        show.podcastId = "42"
        show.episodes = [FeedEpisode(title: "an episode")]
        show.ratingAverage = 4.8
        store.add(show)

        var remote = show
        remote.episodes = []          // remote records never carry caches
        remote.ratingAverage = nil
        remote.title = "Cached (renamed)"
        store.applyRemote(remote)

        let updated = store.show(id: show.id)
        #expect(updated?.title == "Cached (renamed)")
        #expect(updated?.episodes.count == 1)      // cache survived
        #expect(updated?.ratingAverage == 4.8)     // cache survived
    }

    @Test func replaceForDedupeUpsertsOverExistingRemoteRowAndDropsLocalRow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))

        var local = Show(title: "Local Copy")
        local.podcastId = "99"
        local.episodes = [FeedEpisode(title: "locally cached ep")]
        store.add(local)

        // Simulate applyRemoteShow already having appended the cloud twin
        // under its own (different) id, as CloudSyncService does before
        // initialFetchDidComplete runs reconciliation.
        var remote = Show(title: "Remote Copy")
        remote.podcastId = "99"
        remote.sortOrder = local.sortOrder
        store.applyRemote(remote)
        #expect(store.shows.count == 2)

        var merged = remote
        merged.title = "Merged"
        store.replaceForDedupe(localID: local.id, with: merged)

        // Exactly one row survives, under the remote's id, with the local
        // device's cache carried over.
        #expect(store.shows.count == 1)
        #expect(store.shows.map(\.id) == [remote.id])
        #expect(store.show(id: local.id) == nil)
        let survivor = store.show(id: remote.id)
        #expect(survivor?.title == "Merged")
        #expect(survivor?.episodes.map(\.title) == ["locally cached ep"])
    }

    @Test func replaceForDedupeAppendsWhenNoExistingRemoteRow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))

        var local = Show(title: "Local Only")
        local.episodes = [FeedEpisode(title: "locally cached ep")]
        store.add(local)

        // No row for the merged id exists yet (e.g. the remote twin hasn't
        // been fetched into the store under its own id for some reason).
        var merged = Show(title: "Merged")
        merged.sortOrder = local.sortOrder
        store.replaceForDedupe(localID: local.id, with: merged)

        #expect(store.shows.count == 1)
        #expect(store.shows.map(\.id) == [merged.id])
        #expect(store.show(id: local.id) == nil)
        #expect(store.show(id: merged.id)?.episodes.map(\.title) == ["locally cached ep"])
    }

    // MARK: - Ongoing feed-identity dedupe

    /// The steady-state duplicate: two devices enable sync at roughly the same
    /// time, each uploads its own copy of the same feed, and each then fetches
    /// the other's twin. One show has to come out of it, under the survivor's
    /// id, with the local device's caches intact.
    @Test func remoteTwinMergesIntoASingleShow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))

        var local = Show(title: "Comfort Zone")
        local.podcastId = "123"
        local.spotifyURL = "https://spotify.example/local"
        local.episodes = [FeedEpisode(title: "locally cached ep")]
        store.add(local)

        var remote = Show(title: "Comfort Zone")
        remote.podcastId = "123"
        remote.castroURL = "https://castro.example/remote"

        let resolution = ShowDeduplicator.resolveRemoteTwin(local: local, remote: remote)
        store.mergeRemoteTwin(localID: local.id, remoteID: remote.id, merged: resolution.merged)

        #expect(store.shows.count == 1)
        #expect(store.shows.map(\.id) == [resolution.survivorID])
        #expect(store.show(id: resolution.loserID) == nil)
        let survivor = store.show(id: resolution.survivorID)
        #expect(survivor?.spotifyURL == "https://spotify.example/local")
        #expect(survivor?.castroURL == "https://castro.example/remote")
        #expect(survivor?.episodes.map(\.title) == ["locally cached ep"])
    }

    /// The duplicate may already be sitting in the store (an earlier fetch
    /// appended the remote twin under its own id). Whichever row loses has to
    /// go, including when the loser is the remote one.
    @Test func remoteTwinDropsAnAlreadyStoredLoserRow() {
        let dir = makeTempDir()
        let store = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))

        var local = Show(title: "Same Feed")
        local.podcastId = "9"
        local.id = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        var remote = Show(title: "Same Feed")
        remote.podcastId = "9"
        remote.id = UUID(uuidString: "FFFFFFFF-0000-0000-0000-0000000000BB")!

        store.add(local)
        store.applyRemote(remote)   // how the duplicate row got there
        #expect(store.shows.count == 2)

        let resolution = ShowDeduplicator.resolveRemoteTwin(local: local, remote: remote)
        #expect(resolution.survivorID == local.id)   // smaller record name wins
        store.mergeRemoteTwin(localID: local.id, remoteID: remote.id, merged: resolution.merged)

        #expect(store.shows.map(\.id) == [local.id])

        // And it stuck: the duplicate is gone from disk too.
        let reloaded = ShowStore(directory: dir, legacyProfilesURL: dir.appendingPathComponent("none.json"))
        #expect(reloaded.shows.map(\.id) == [local.id])
    }
}
