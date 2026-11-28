//
//  SyncCatalogTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

@MainActor
struct SyncCatalogTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncCatalogTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func persistsEngineStateAcrossInstances() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        catalog.engineState = Data([1, 2, 3])
        let catalog2 = SyncCatalog(directory: dir)
        #expect(catalog2.engineState == Data([1, 2, 3]))
    }

    /// The receiving device must learn that the server already holds an
    /// episode's MP3, and must remember it across relaunches: otherwise its
    /// first full save re-uploads tens of megabytes everyone then re-downloads.
    @Test func audioUploadedFlagPersistsAndClears() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        #expect(!catalog.hasUploadedAudio(recordName: name))

        catalog.rememberAudioUploaded(recordName: name)
        #expect(SyncCatalog(directory: dir).hasUploadedAudio(recordName: name))

        // Forgetting the record (deleted here or elsewhere) forgets the asset,
        // so a re-created episode uploads its audio again.
        catalog.forgetRecord(recordName: name)
        #expect(!SyncCatalog(directory: dir).hasUploadedAudio(recordName: name))
    }

    @Test func removeAllDropsAudioUploadedFlags() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        catalog.rememberAudioUploaded(recordName: name)
        catalog.removeAll()
        #expect(!catalog.hasUploadedAudio(recordName: name))
        #expect(!SyncCatalog(directory: dir).hasUploadedAudio(recordName: name))
    }

    @Test func remembersServerRecords() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let recordID = CKRecord.ID(recordName: "show-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)
        let record = CKRecord(recordType: SyncSchema.RecordType.show, recordID: recordID)
        catalog.rememberServerRecord(record)

        let reloaded = SyncCatalog(directory: dir)
        let restored = reloaded.serverRecord(forRecordName: recordID.recordName)
        #expect(restored?.recordID == recordID)
        #expect(restored?.recordType == SyncSchema.RecordType.show)
        #expect(reloaded.knownRecordNames() == [recordID.recordName])

        reloaded.forgetRecord(recordName: recordID.recordName)
        #expect(reloaded.serverRecord(forRecordName: recordID.recordName) == nil)
        #expect(reloaded.knownRecordNames().isEmpty)
    }

    @Test func persistsPositionOverlaysAcrossInstances() {
        let dir = makeTempDir()
        let name = "episode-\(UUID().uuidString)"
        let modifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let catalog = SyncCatalog(directory: dir)
        #expect(catalog.positionOverlay(forRecordName: name) == nil)
        catalog.rememberPositionOverlay(
            SyncCatalog.PositionOverlay(position: 605, modifiedAt: modifiedAt), forRecordName: name)

        // A relaunch mid-retry must still find the conflict-resolved position.
        let reloaded = SyncCatalog(directory: dir)
        let restored = reloaded.positionOverlay(forRecordName: name)
        #expect(restored?.position == 605)
        #expect(restored?.modifiedAt == modifiedAt)

        reloaded.forgetPositionOverlay(recordName: name)
        #expect(reloaded.positionOverlay(forRecordName: name) == nil)
        #expect(SyncCatalog(directory: dir).positionOverlay(forRecordName: name) == nil)
    }

    @Test func forgettingAnUnknownPositionOverlayIsHarmless() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let kept = "episode-\(UUID().uuidString)"
        catalog.rememberPositionOverlay(
            SyncCatalog.PositionOverlay(position: 12, modifiedAt: Date()), forRecordName: kept)
        catalog.forgetPositionOverlay(recordName: "episode-\(UUID().uuidString)")
        #expect(catalog.positionOverlay(forRecordName: kept)?.position == 12)
    }

    /// CKSyncEngine's pending changes outlive the process, so what those saves
    /// are carrying has to as well: an offline title-only edit sent after a
    /// relaunch must still be title-only, not a full record that ships
    /// `subtitles = nil` over another device's transcript.
    @Test func persistsChangedKeysAcrossInstances() {
        let dir = makeTempDir()
        let keyed = "episode-\(UUID().uuidString)"
        let full = "episode-\(UUID().uuidString)"
        let catalog = SyncCatalog(directory: dir)
        #expect(catalog.changedKeys(forRecordName: keyed) == nil)

        catalog.rememberChangedKeys(.only(["episodeTitle", "artwork"]), forRecordName: keyed)
        catalog.rememberChangedKeys(.all, forRecordName: full)

        let reloaded = SyncCatalog(directory: dir)
        #expect(reloaded.changedKeys(forRecordName: keyed) == .only(["episodeTitle", "artwork"]))
        // `.all` and `.only` are different answers, and "no entry" is a third.
        #expect(reloaded.changedKeys(forRecordName: full) == .all)
        #expect(reloaded.changedKeys(forRecordName: "episode-\(UUID().uuidString)") == nil)

        // A confirmed save drops its entry, and that sticks.
        reloaded.forgetChangedKeys(recordName: keyed)
        #expect(reloaded.changedKeys(forRecordName: keyed) == nil)
        #expect(SyncCatalog(directory: dir).changedKeys(forRecordName: keyed) == nil)
        #expect(SyncCatalog(directory: dir).changedKeys(forRecordName: full) == .all)
    }

    /// Forgetting the record forgets what its pending save was carrying, along
    /// with the audio bookkeeping.
    @Test func forgetRecordDropsItsChangedKeys() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        catalog.rememberChangedKeys(.only(["episodeTitle"]), forRecordName: name)
        catalog.forgetRecord(recordName: name)
        #expect(catalog.changedKeys(forRecordName: name) == nil)
        #expect(SyncCatalog(directory: dir).changedKeys(forRecordName: name) == nil)
    }

    /// A save that gave up must still read as failed after a relaunch: the
    /// pending change is gone from the engine by then, so this file is the
    /// only thing standing between the user and an eternal "waiting" row.
    @Test func failedRecordsPersistAcrossInstances() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        #expect(!catalog.failedRecordNames().contains(name))

        catalog.rememberFailedRecord(recordName: name)
        #expect(SyncCatalog(directory: dir).failedRecordNames().contains(name))

        catalog.forgetFailedRecord(recordName: name)
        #expect(SyncCatalog(directory: dir).failedRecordNames().isEmpty)

        catalog.rememberFailedRecord(recordName: name)
        catalog.clearFailedRecords()
        #expect(SyncCatalog(directory: dir).failedRecordNames().isEmpty)
    }

    /// Deleting a record (locally or remotely) also retires its failure.
    @Test func forgetRecordDropsItsFailureMark() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "chapter-\(UUID().uuidString)"
        catalog.rememberFailedRecord(recordName: name)
        catalog.forgetRecord(recordName: name)
        #expect(catalog.failedRecordNames().isEmpty)
        #expect(SyncCatalog(directory: dir).failedRecordNames().isEmpty)
    }

    /// A fetched asset whose local apply failed is never redelivered by the
    /// engine, so the re-fetch queue must survive a relaunch.
    @Test func refetchNeededPersistsAcrossInstances() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "audio-\(UUID().uuidString)"

        catalog.rememberRefetchNeeded(recordName: name)
        #expect(SyncCatalog(directory: dir).refetchNeededRecordNames().contains(name))

        catalog.forgetRefetchNeeded(recordName: name)
        #expect(SyncCatalog(directory: dir).refetchNeededRecordNames().isEmpty)

        catalog.rememberRefetchNeeded(recordName: name)
        catalog.forgetRecord(recordName: name)
        #expect(catalog.refetchNeededRecordNames().isEmpty)
    }

    /// A catalog from before environment stamping existed (every real user's)
    /// must be adopted, not wiped: wiping would re-upload whole libraries.
    @Test func environmentStampAdoptsALegacyCatalogWithoutWiping() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        catalog.rememberAudioUploaded(recordName: name)
        catalog.engineState = Data([7])

        #expect(!catalog.validateEnvironment("Production"))
        #expect(catalog.hasUploadedAudio(recordName: name))
        #expect(catalog.engineState == Data([7]))

        // The stamp sticks, and re-validating the same environment is a no-op.
        #expect(!SyncCatalog(directory: dir).validateEnvironment("Production"))
        #expect(SyncCatalog(directory: dir).hasUploadedAudio(recordName: name))
    }

    /// State written against the other CloudKit environment is foreign: stale
    /// change tags there are what turned .unknownItem into a false tombstone.
    /// A mismatch wipes the catalog and engine state, never local data.
    @Test func environmentMismatchWipesTheCatalog() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let name = "episode-\(UUID().uuidString)"
        catalog.validateEnvironment("Development")
        catalog.rememberAudioUploaded(recordName: name)
        catalog.rememberChangedKeys(.all, forRecordName: name)
        catalog.rememberServerRecord(CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: CKRecord.ID(recordName: name, zoneID: SyncSchema.zoneID)))
        catalog.engineState = Data([1])

        #expect(catalog.validateEnvironment("Production"))
        #expect(!catalog.hasUploadedAudio(recordName: name))
        #expect(catalog.changedKeys(forRecordName: name) == nil)
        #expect(catalog.knownRecordNames().isEmpty)
        #expect(catalog.engineState == nil)

        // The wipe re-stamps: the next launch in this environment keeps state.
        let reloaded = SyncCatalog(directory: dir)
        #expect(!reloaded.validateEnvironment("Production"))
        #expect(reloaded.knownRecordNames().isEmpty)
    }

    @Test func removeAllClearsEverything() {
        let dir = makeTempDir()
        let catalog = SyncCatalog(directory: dir)
        let overlayName = "episode-\(UUID().uuidString)"
        catalog.engineState = Data([9])
        catalog.rememberServerRecord(CKRecord(
            recordType: SyncSchema.RecordType.episode,
            recordID: CKRecord.ID(recordName: "episode-\(UUID().uuidString)", zoneID: SyncSchema.zoneID)))
        catalog.rememberPositionOverlay(
            SyncCatalog.PositionOverlay(position: 42, modifiedAt: Date()), forRecordName: overlayName)
        catalog.rememberChangedKeys(.only(["episodeTitle"]), forRecordName: overlayName)

        catalog.removeAll()
        #expect(catalog.engineState == nil)
        #expect(catalog.knownRecordNames().isEmpty)
        #expect(catalog.positionOverlay(forRecordName: overlayName) == nil)
        #expect(catalog.changedKeys(forRecordName: overlayName) == nil)
        // An account switch must not leave any of it on disk for the next account.
        #expect(SyncCatalog(directory: dir).positionOverlay(forRecordName: overlayName) == nil)
        #expect(SyncCatalog(directory: dir).changedKeys(forRecordName: overlayName) == nil)
    }
}
