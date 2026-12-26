//
//  BirchcastEpisodeLinkTests.swift
//  ChapterPodTests
//
//  The Birchcast draft link survives a relaunch (session.json) and a trip
//  through CloudKit (the Episode record), and travels as a sparse key.
//

import CloudKit
import Foundation
import Testing
@testable import Chapterize

@MainActor
struct BirchcastEpisodeLinkTests {

    private let link = BirchcastEpisodeLink(server: "https://birchcast.app", showSlug: "comfort-zone",
                                            episodeID: "0b9c4f6e-1d2a-4c3b-9e8f-112233445566")

    @Test func encodingRoundTrips() {
        #expect(BirchcastEpisodeLink(encoded: link.encoded) == link)
        #expect(BirchcastEpisodeLink(encoded: nil) == nil)
        #expect(BirchcastEpisodeLink(encoded: "not json") == nil)
        #expect(link.belongs(to: URL(string: "https://birchcast.app")!))
        #expect(!link.belongs(to: URL(string: "https://pod.example.com")!))
    }

    @Test func sessionStoreKeepsTheLink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bc-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DocumentSessionStore(directory: dir)
        var snapshot = DocumentSessionSnapshot(
            originalFileName: "f", episodeTitle: "t", showName: nil, showID: nil,
            hasUnsavedChanges: false, chapters: [], artwork: nil
        )
        store.save(snapshot)
        #expect(store.load()?.birchcastEpisode == nil)
        snapshot.birchcastEpisode = link
        store.save(snapshot)
        #expect(store.load()?.birchcastEpisode == link)
    }

    @Test func episodeRecordCarriesTheLink() {
        var snapshot = EpisodeSyncSnapshot(
            episodeID: UUID(), episodeTitle: "Ep 1", showName: nil, showID: nil,
            originalFileName: "ep1", createdAt: Date(), playbackPosition: 0,
            positionModifiedAt: Date(), artwork: nil, audioFileURL: nil, subtitlesFileURL: nil
        )
        let bare = SyncRecordMapper.record(for: snapshot, existing: nil)
        #expect(SyncRecordMapper.episodeSnapshot(from: bare).birchcastEpisode == nil)

        snapshot.birchcastEpisode = link
        let record = SyncRecordMapper.record(for: snapshot, existing: nil)
        #expect(SyncRecordMapper.episodeSnapshot(from: record).birchcastEpisode == link)
        #expect(SyncRecordMapper.episodeFieldKeys.contains(SyncSchema.EpisodeKey.birchcastEpisode))
    }

    @Test func theLinkTravelsAlone() {
        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: [SyncSchema.EpisodeKey.birchcastEpisode], isFirstUpload: false
        )
        #expect(keys == [SyncSchema.EpisodeKey.birchcastEpisode])
    }
}
