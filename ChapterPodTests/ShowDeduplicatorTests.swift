//
//  ShowDeduplicatorTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

@MainActor
struct ShowDeduplicatorTests {
    @Test func matchesByPodcastIdAndKeepsRemoteIdentity() {
        var local = Show(title: "Comfort Zone")
        local.podcastId = "123"
        local.dateAdded = Date(timeIntervalSince1970: 100)   // older
        local.spotifyURL = "https://spotify.example/local"

        var remote = Show(title: "Comfort Zone!")
        remote.podcastId = "123"
        remote.dateAdded = Date(timeIntervalSince1970: 200)
        remote.youtubeChannelURL = "https://youtube.example/remote"

        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.toUpload.isEmpty)
        #expect(resolution.merged.count == 1)
        let pair = resolution.merged[0]
        #expect(pair.localID == local.id)
        #expect(pair.merged.id == remote.id)                       // remote identity survives
        #expect(pair.merged.dateAdded == local.dateAdded)          // earlier date wins
        #expect(pair.merged.spotifyURL == local.spotifyURL)        // union of manual URLs
        #expect(pair.merged.youtubeChannelURL == remote.youtubeChannelURL)
        #expect(pair.mergedNeedsUpload == true)                    // local contributed fields
    }

    @Test func remoteWinsWhenBothSetAManualURL() {
        var local = Show(title: "S"); local.podcastId = "1"
        local.castroURL = "https://castro.example/local"
        var remote = Show(title: "S"); remote.podcastId = "1"
        remote.castroURL = "https://castro.example/remote"
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged[0].merged.castroURL == "https://castro.example/remote")
    }

    @Test func feedlessShowsMatchByTitle() {
        let local = Show(title: "My Old Show")
        let remote = Show(title: "My Old Show")
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged.count == 1)
        #expect(resolution.merged[0].merged.id == remote.id)
    }

    @Test func unmatchedLocalShowsUpload() {
        var local = Show(title: "Only Here"); local.podcastId = "9"
        var remote = Show(title: "Only There"); remote.podcastId = "8"
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.toUpload.map(\.id) == [local.id])
        #expect(resolution.merged.isEmpty)
    }

    // MARK: - Ongoing dedupe

    /// Both devices resolve the same pair independently, from opposite sides,
    /// so they have to agree on which record survives or they will delete each
    /// other's. The rule is the smaller record name, nothing device-local.
    @Test func remoteTwinPicksTheSameSurvivorFromEitherSide() {
        var a = Show(title: "Comfort Zone"); a.podcastId = "123"
        var b = Show(title: "Comfort Zone"); b.podcastId = "123"
        // Force a known ordering so the expectation is not id-luck.
        a.id = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        b.id = UUID(uuidString: "FFFFFFFF-0000-0000-0000-0000000000BB")!

        // Device 1 holds a locally and fetches b; device 2 is the mirror.
        let fromA = ShowDeduplicator.resolveRemoteTwin(local: a, remote: b)
        let fromB = ShowDeduplicator.resolveRemoteTwin(local: b, remote: a)

        #expect(fromA.survivorID == a.id)
        #expect(fromB.survivorID == a.id)
        #expect(fromA.loserID == b.id)
        #expect(fromB.loserID == b.id)
        #expect(fromA.merged.id == a.id)
    }

    @Test func remoteTwinKeepsBothSidesManualURLsAndEarliestDate() {
        var local = Show(title: "Show"); local.podcastId = "42"
        local.dateAdded = Date(timeIntervalSince1970: 100)
        local.spotifyURL = "https://spotify.example/local"
        local.accentColorHex = "#0288FF"
        var remote = Show(title: "Show"); remote.podcastId = "42"
        remote.dateAdded = Date(timeIntervalSince1970: 500)
        remote.castroURL = "https://castro.example/remote"

        let resolution = ShowDeduplicator.resolveRemoteTwin(local: local, remote: remote)

        #expect(resolution.merged.dateAdded == local.dateAdded)
        #expect(resolution.merged.spotifyURL == local.spotifyURL)
        #expect(resolution.merged.castroURL == remote.castroURL)
        // The accent override merges like the manual URLs: a side that has
        // one contributes it when the other side has none.
        #expect(resolution.merged.accentColorHex == "#0288FF")
        // The local side contributed, so the survivor's record has to be sent.
        #expect(resolution.survivorNeedsUpload)
    }

    /// When the remote record survives untouched there is nothing to upload:
    /// the cloud already holds exactly these values.
    @Test func remoteTwinNeedsNoUploadWhenTheRemoteRecordSurvivesUnchanged() {
        var remote = Show(title: "Same"); remote.podcastId = "5"
        remote.id = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        remote.dateAdded = Date(timeIntervalSince1970: 50)
        var local = remote
        local.id = UUID(uuidString: "FFFFFFFF-0000-0000-0000-0000000000BB")!
        local.dateAdded = Date(timeIntervalSince1970: 60)

        let resolution = ShowDeduplicator.resolveRemoteTwin(local: local, remote: remote)
        #expect(resolution.survivorID == remote.id)
        #expect(!resolution.survivorNeedsUpload)
    }

    /// A feed-backed show and a feed-less one are never twins, whatever their
    /// titles say.
    @Test func feedBackedAndFeedlessShowsAreNotTwins() {
        var feedBacked = Show(title: "Same Name"); feedBacked.podcastId = "1"
        let feedless = Show(title: "Same Name")
        #expect(!ShowDeduplicator.isFeedTwin(feedBacked, feedless))
        #expect(ShowDeduplicator.isFeedTwin(feedless, Show(title: "Same Name")))
    }

    @Test func identicalPairNeedsNoReupload() {
        var remote = Show(title: "Same"); remote.podcastId = "5"
        remote.dateAdded = Date(timeIntervalSince1970: 50)
        var local = remote; local.id = UUID()   // same content, different local id
        local.dateAdded = Date(timeIntervalSince1970: 60)  // later; remote's earlier date already wins
        let resolution = ShowDeduplicator.resolve(localShows: [local], remoteShows: [remote])
        #expect(resolution.merged[0].mergedNeedsUpload == false)
    }
}
