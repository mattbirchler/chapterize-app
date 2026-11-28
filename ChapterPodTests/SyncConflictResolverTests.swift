//
//  SyncConflictResolverTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncConflictResolverTests {
    private func makeRecords() -> (server: CKRecord, local: CKRecord) {
        let id = CKRecord.ID(recordName: "episode-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)
        let server = CKRecord(recordType: SyncSchema.RecordType.episode, recordID: id)
        let local = CKRecord(recordType: SyncSchema.RecordType.episode, recordID: id)
        return (server, local)
    }

    @Test func reappliesOnlyLocallyChangedKeys() {
        let (server, local) = makeRecords()
        server["episodeTitle"] = "Server Title"
        server["showName"] = "Server Show"
        local["episodeTitle"] = "Local Title"
        local["showName"] = "Local Show"

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local, locallyChangedKeys: ["episodeTitle"]
        )
        #expect(merged["episodeTitle"] == "Local Title")   // we changed it: ours wins
        #expect(merged["showName"] == "Server Show")       // we did not: server wins
    }

    @Test func newerLocalPositionWins() {
        let (server, local) = makeRecords()
        server["playbackPosition"] = 100.0
        server["positionModifiedAt"] = Date(timeIntervalSince1970: 1000)
        local["playbackPosition"] = 200.0
        local["positionModifiedAt"] = Date(timeIntervalSince1970: 2000)

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local,
            locallyChangedKeys: ["playbackPosition", "positionModifiedAt"]
        )
        #expect(merged["playbackPosition"] == 200.0)
    }

    @Test func newerServerPositionWinsEvenWhenLocallyChanged() {
        let (server, local) = makeRecords()
        server["playbackPosition"] = 100.0
        server["positionModifiedAt"] = Date(timeIntervalSince1970: 5000)
        local["playbackPosition"] = 200.0
        local["positionModifiedAt"] = Date(timeIntervalSince1970: 2000)

        let merged = SyncConflictResolver.resolve(
            serverRecord: server, localRecord: local,
            locallyChangedKeys: ["playbackPosition", "positionModifiedAt"]
        )
        #expect(merged["playbackPosition"] == 100.0)
        #expect(merged["positionModifiedAt"] as? Date == Date(timeIntervalSince1970: 5000))
    }
}
