//
//  SyncRecordMapperTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncRecordMapperTests {
    @Test func showRoundTrip() {
        var show = Show(title: "Comfort Zone")
        show.podcastId = "123456"
        show.artistName = "Matt and friends"
        show.feedURL = "https://example.com/feed.xml"
        show.spotifyURL = "https://open.spotify.com/show/x"
        show.castroURL = "https://castro.fm/podcast/x"
        show.accentColorHex = "#0288FF"
        show.sortOrder = 3
        show.episodes = [FeedEpisode(title: "cached episode")]  // cache, must not sync

        let record = SyncRecordMapper.record(for: show, existing: nil)
        #expect(record.recordType == SyncSchema.RecordType.show)
        #expect(record.recordID.recordName == "show-\(show.id.uuidString)")
        #expect(record["podcastId"] == "123456")
        // Feed-backed show: artwork must NOT be uploaded.
        #expect(record["artwork"] == nil)

        let decoded = SyncRecordMapper.show(from: record)
        #expect(decoded.id == show.id)
        #expect(decoded.title == "Comfort Zone")
        #expect(decoded.podcastId == "123456")
        #expect(decoded.spotifyURL == show.spotifyURL)
        #expect(decoded.accentColorHex == "#0288FF")
        #expect(decoded.sortOrder == 3)
        #expect(decoded.episodes.isEmpty)   // caches never travel
        #expect(decoded.ratingAverage == nil)
    }

    @Test func feedlessShowCarriesArtwork() throws {
        var show = Show(title: "Migrated Show")
        show.artworkData = Data([1, 2, 3])
        let record = SyncRecordMapper.record(for: show, existing: nil)
        let asset = try #require(record["artwork"] as? CKAsset)
        let bytes = try Data(contentsOf: try #require(asset.fileURL))
        #expect(bytes == Data([1, 2, 3]))
        let decoded = SyncRecordMapper.show(from: record)
        #expect(decoded.artworkData == Data([1, 2, 3]))
    }

    @Test func episodeRoundTrip() throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mapper-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: audioURL)
        let snapshot = EpisodeSyncSnapshot(
            episodeID: UUID(), episodeTitle: "Ep 1", showName: "Cozy Zone",
            showID: UUID(), originalFileName: "ep1-master", createdAt: Date(timeIntervalSince1970: 1000),
            playbackPosition: 88.5, positionModifiedAt: Date(timeIntervalSince1970: 2000),
            artwork: Data([4, 4]), audioFileURL: audioURL, subtitlesFileURL: nil
        )
        let record = SyncRecordMapper.record(for: snapshot, existing: nil)
        #expect(record.recordID.recordName == "episode-\(snapshot.episodeID.uuidString)")
        #expect(record["subtitles"] == nil)
        // Audio never rides on the Episode record; it has its own type.
        #expect(record["audio"] == nil)

        let decoded = SyncRecordMapper.episodeSnapshot(from: record)
        #expect(decoded.episodeID == snapshot.episodeID)
        #expect(decoded.episodeTitle == "Ep 1")
        #expect(decoded.showID == snapshot.showID)
        #expect(decoded.playbackPosition == 88.5)
        #expect(decoded.positionModifiedAt == Date(timeIntervalSince1970: 2000))
        #expect(decoded.artwork == Data([4, 4]))
        #expect(decoded.audioFileURL == nil)
    }

    /// The MP3 is its own record so an ordinary Episode fetch (a title edit, a
    /// position tick) never drags ~90MB along with it, and it dies with its
    /// episode through the cascade reference.
    @Test func episodeAudioRecordRoundTripAndCascade() throws {
        let episodeID = UUID()
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-record-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let record = SyncRecordMapper.record(forEpisodeAudio: episodeID, fileURL: audioURL, revision: 0, existing: nil)
        #expect(record.recordType == SyncSchema.RecordType.episodeAudio)
        #expect(record.recordID.recordName == "audio-\(episodeID.uuidString)")

        let ref = try #require(record[SyncSchema.episodeReferenceKey] as? CKRecord.Reference)
        #expect(ref.recordID.recordName == "episode-\(episodeID.uuidString)")
        #expect(ref.action == .deleteSelf)

        let fileURL = try #require(SyncRecordMapper.audioFileURL(from: record))
        #expect(try Data(contentsOf: fileURL) == Data([0xFF, 0xFB, 0x01]))

        // The record name alone identifies the episode the audio belongs to,
        // which is what lets audio that outruns its Episode record be placed.
        let parsed = SyncRecordMapper.entityID(fromRecordName: record.recordID.recordName)
        #expect(parsed?.type == SyncSchema.RecordType.episodeAudio)
        #expect(parsed?.id == episodeID)
    }

    /// The revision on an EpisodeAudio record is what lets a fetching device
    /// tell a re-enhanced upload apart from the one it already has.
    @Test func episodeAudioRecordCarriesRevision() {
        let id = UUID()
        let fileURL = URL(fileURLWithPath: "/tmp/current.mp3")
        let record = SyncRecordMapper.record(
            forEpisodeAudio: id, fileURL: fileURL, revision: 2, existing: nil)
        #expect(record[SyncSchema.audioRevisionKey] as? Int == 2)
        #expect(SyncRecordMapper.audioRevision(from: record) == 2)
    }

    /// A record written before audio enhancement existed has no revision
    /// field at all; that must read back as 0, not crash or nil-propagate.
    @Test func missingAudioRevisionReadsAsZero() {
        let record = SyncRecordMapper.record(
            forEpisodeAudio: UUID(), fileURL: URL(fileURLWithPath: "/tmp/current.mp3"),
            revision: 0, existing: nil)
        record[SyncSchema.audioRevisionKey] = nil as CKRecordValue?
        #expect(SyncRecordMapper.audioRevision(from: record) == 0)
    }

    @Test func chapterRoundTripAndCascade() throws {
        let episodeID = UUID()
        let chapter = Chapter(startTime: 42, title: "The Bit",
                              imageData: Data([7]), linkURL: URL(string: "https://b.example"))
        let record = SyncRecordMapper.record(for: chapter, episodeID: episodeID, existing: nil)
        let ref = try #require(record["episode"] as? CKRecord.Reference)
        #expect(ref.recordID.recordName == "episode-\(episodeID.uuidString)")
        #expect(ref.action == .deleteSelf)

        let decoded = SyncRecordMapper.chapter(from: record)
        #expect(decoded.id == chapter.id)
        #expect(decoded.startTime == 42)
        #expect(decoded.imageData == Data([7]))
        #expect(decoded.linkURL == chapter.linkURL)
    }

    /// The big one: a playback-position push must put two scalars on the wire,
    /// never the audio asset. CloudKit uploads only the keys set on the record
    /// instance, so "not set" is what keeps a 90MB MP3 out of a 30 second tick.
    @Test func positionOnlySaveUploadsOnlyPositionKeys() throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sparse-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let episodeID = UUID()
        let snapshot = EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Ep 1", showName: "Cozy Zone",
            showID: nil, originalFileName: "ep1", createdAt: Date(),
            playbackPosition: 120, positionModifiedAt: Date(),
            artwork: Data([4, 4]), audioFileURL: audioURL, subtitlesFileURL: nil
        )
        let mapped = SyncRecordMapper.record(for: snapshot, existing: nil)

        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: ["playbackPosition", "positionModifiedAt"],
            isFirstUpload: false
        )
        let target = CKRecord(recordType: SyncSchema.RecordType.episode,
                              recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        SyncRecordMapper.copy(keys: keys, from: mapped, to: target)

        #expect(Set(target.allKeys()) == ["playbackPosition", "positionModifiedAt"])
        #expect(target["artwork"] == nil)
        #expect(target["playbackPosition"] as? TimeInterval == 120)
    }

    /// The transcript-eating case. A device with no subtitles edits the title
    /// of an episode whose server record carries a transcript another device
    /// generated. The save must leave `subtitles` unset: setting it (to nil,
    /// which is all this device has) would delete the transcript everywhere.
    @Test func titleOnlySaveLeavesTheServersTranscriptAlone() throws {
        let episodeID = UUID()
        let subtitlesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("server-subs-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: subtitlesURL)
        defer { try? FileManager.default.removeItem(at: subtitlesURL) }

        // What the server holds: a complete record, transcript included.
        let serverRecord = SyncRecordMapper.record(for: EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Ep 1", showName: nil, showID: nil,
            originalFileName: "ep1", createdAt: Date(), playbackPosition: 0,
            positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: subtitlesURL
        ), existing: nil)
        #expect(serverRecord[SyncSchema.EpisodeKey.subtitles] != nil)

        // What this device has locally: the same episode, no transcript.
        let local = SyncRecordMapper.record(for: EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Retitled", showName: nil, showID: nil,
            originalFileName: "ep1", createdAt: Date(), playbackPosition: 0,
            positionModifiedAt: Date(), artwork: nil,
            audioFileURL: nil, subtitlesFileURL: nil
        ), existing: nil)

        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: [SyncSchema.EpisodeKey.title],
            isFirstUpload: false
        )
        let outgoing = CKRecord(recordType: SyncSchema.RecordType.episode,
                                recordID: SyncRecordMapper.recordID(forEpisode: episodeID))
        SyncRecordMapper.copy(keys: keys, from: local, to: outgoing)

        #expect(Set(outgoing.allKeys()) == [SyncSchema.EpisodeKey.title])
        #expect(outgoing[SyncSchema.EpisodeKey.subtitles] == nil)
        #expect(!keys.contains(SyncSchema.EpisodeKey.subtitles))
        #expect(outgoing[SyncSchema.EpisodeKey.title] as? String == "Retitled")
    }

    /// Two independent edits between saves both have to travel.
    @Test func unionOfKeyedChangesUploadsBothFields() {
        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: [SyncSchema.EpisodeKey.title, SyncSchema.EpisodeKey.artwork],
            isFirstUpload: false
        )
        #expect(Set(keys) == [SyncSchema.EpisodeKey.title, SyncSchema.EpisodeKey.artwork])
    }

    @Test func firstUploadCarriesEveryField() {
        let keys = SyncRecordMapper.episodeUploadKeys(
            changedKeys: ["playbackPosition"], isFirstUpload: true
        )
        // A record the server has never seen has to arrive complete, whatever
        // the sparse bookkeeping says.
        #expect(Set(keys) == Set(SyncRecordMapper.episodeFieldKeys))
    }

    /// Audio is not an Episode field at all any more, so no save of that
    /// record can drag the MP3 along, and no fetch of it can either.
    @Test func episodeUploadsNeverCarryAudio() {
        for isFirstUpload in [true, false] {
            let keys = SyncRecordMapper.episodeUploadKeys(changedKeys: nil, isFirstUpload: isFirstUpload)
            #expect(!keys.contains(SyncSchema.audioAssetKey))
        }
        #expect(!SyncRecordMapper.episodeFieldKeys.contains(SyncSchema.audioAssetKey))
    }

    /// The decision a fetching device makes: an EpisodeAudio record that
    /// arrives with the asset proves the server already holds the MP3, so this
    /// device must never upload it. No other record type counts.
    @Test func carriesAudioAssetOnlyForAudioRecordsWithTheAsset() throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetched-audio-\(UUID().uuidString).mp3")
        try Data([0xFF, 0xFB, 0x01]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        let episodeID = UUID()
        let audioRecord = SyncRecordMapper.record(forEpisodeAudio: episodeID,
                                                  fileURL: audioURL, revision: 0, existing: nil)
        #expect(SyncRecordMapper.carriesAudioAsset(audioRecord))

        // An Episode record built from a snapshot that has audio on disk still
        // never carries it: that is the whole point of the split.
        let episodeRecord = SyncRecordMapper.record(for: EpisodeSyncSnapshot(
            episodeID: episodeID, episodeTitle: "Ep", showName: nil, showID: nil,
            originalFileName: "ep", createdAt: Date(), playbackPosition: 0,
            positionModifiedAt: Date(), artwork: nil,
            audioFileURL: audioURL, subtitlesFileURL: nil
        ), existing: nil)
        #expect(!SyncRecordMapper.carriesAudioAsset(episodeRecord))

        let show = SyncRecordMapper.record(for: Show(title: "A Show"), existing: nil)
        #expect(!SyncRecordMapper.carriesAudioAsset(show))
    }

    @Test func entityIDParsing() {
        let id = UUID()
        let parsed = SyncRecordMapper.entityID(fromRecordName: "chapter-\(id.uuidString)")
        #expect(parsed?.type == SyncSchema.RecordType.chapter)
        #expect(parsed?.id == id)
        #expect(SyncRecordMapper.entityID(fromRecordName: "garbage") == nil)
    }
}
