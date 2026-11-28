//
//  SyncCatalog.swift
//  ChapterPod
//

import Foundation
import CloudKit

/// On-disk memory for the sync engine: CKSyncEngine's opaque state blob, each
/// synced record's system fields (change tags), which we need to build
/// conflict-free saves, and any conflict-resolved playback positions still
/// waiting on their retry. Lives beside, not inside, the working copies.
@MainActor
final class SyncCatalog {
    /// A playback position a conflict decided in favour of, held until the
    /// retry carrying it is confirmed saved. Persisted because the pending
    /// save itself is durable: it outlives the process, so this must too, or
    /// the retry would upload the stale local position after a relaunch.
    struct PositionOverlay: Codable, Equatable {
        var position: TimeInterval
        var modifiedAt: Date
    }

    /// Which fields a pending save is carrying for a record. Persisted for the
    /// same reason the overlays are: CKSyncEngine's pending changes outlive the
    /// process, so an offline title edit can be sent after a relaunch. If this
    /// lived only in memory, that rebuilt save would find no entry, read it as
    /// "every field", and ship `subtitles = nil` over another device's
    /// transcript. An explicit enum, not nil-as-sentinel: assigning nil to a
    /// Swift dictionary subscript removes the entry, which is a different
    /// meaning entirely.
    enum ChangedKeys: Codable, Equatable {
        case all
        case only(Set<String>)
    }

    private let directory: URL
    private var environmentURL: URL { directory.appendingPathComponent("environment.txt") }
    private var stateURL: URL { directory.appendingPathComponent("engine-state.bin") }
    private var recordsURL: URL { directory.appendingPathComponent("server-records.json") }
    private var overlaysURL: URL { directory.appendingPathComponent("position-overlays.json") }
    private var audioUploadedURL: URL { directory.appendingPathComponent("audio-uploaded.json") }
    private var changedKeysURL: URL { directory.appendingPathComponent("changed-keys.json") }
    private var failedRecordsURL: URL { directory.appendingPathComponent("failed-records.json") }
    private var refetchNeededURL: URL { directory.appendingPathComponent("refetch-needed.json") }

    /// recordName -> archived system fields
    private var systemFields: [String: Data] = [:]
    /// recordName -> conflict-resolved position awaiting confirmation
    private var positionOverlays: [String: PositionOverlay] = [:]
    /// Episode record names whose audio asset the server already holds.
    /// Persisted because the whole point is never sending that asset twice.
    private var audioUploaded: Set<String> = []
    /// recordName -> which fields this device's pending save is carrying
    private var changedKeys: [String: ChangedKeys] = [:]
    /// Records whose save gave up (terminal error or exhausted retries).
    /// Persisted so a relaunch keeps showing the failed row instead of an
    /// eternal "waiting": the pending change is gone from the engine, so
    /// nothing else remembers that this record needs the user's attention.
    private var failedRecords: Set<String> = []
    /// Fetched records whose local apply failed (an audio asset that could
    /// not be copied into the working directory). The engine's change token
    /// advances whether or not an apply succeeds, so an unchanged record is
    /// never redelivered; this list is what lets the download reconcile
    /// re-fetch it directly instead of losing the asset forever.
    private var refetchNeeded: Set<String> = []

    init(directory: URL? = nil) {
        let dir = directory ?? {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("ChapterPod").appendingPathComponent("Sync")
        }()
        self.directory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: recordsURL),
           let decoded = try? JSONDecoder().decode([String: Data].self, from: data) {
            systemFields = decoded
        }
        if let data = try? Data(contentsOf: overlaysURL),
           let decoded = try? JSONDecoder().decode([String: PositionOverlay].self, from: data) {
            positionOverlays = decoded
        }
        if let data = try? Data(contentsOf: audioUploadedURL),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            audioUploaded = decoded
        }
        if let data = try? Data(contentsOf: changedKeysURL),
           let decoded = try? JSONDecoder().decode([String: ChangedKeys].self, from: data) {
            changedKeys = decoded
        }
        if let data = try? Data(contentsOf: failedRecordsURL),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            failedRecords = decoded
        }
        if let data = try? Data(contentsOf: refetchNeededURL),
           let decoded = try? JSONDecoder().decode(Set<String>.self, from: data) {
            refetchNeeded = decoded
        }
    }

    /// Guards the catalog against CloudKit environment mixing. Everything in
    /// here is keyed by record name with no notion of which database confirmed
    /// it, so state written against one environment is actively dangerous in
    /// the other: a stale change tag turns a create into a failed update, and
    /// an `.unknownItem` against a "confirmed" record reads as a remote
    /// deletion. A mismatched stamp therefore wipes the catalog (never local
    /// data) and lets first-sync reconciliation rebuild it.
    ///
    /// A catalog with **no** stamp is adopted as-is: it predates stamping, and
    /// for every single-environment install (all real users) it describes the
    /// environment the app already runs in. Wiping those would force each
    /// device to re-upload its whole library, audio included, for nothing.
    /// Mixed-environment legacy devices repair with Resync from iCloud once.
    ///
    /// - Returns: true when the catalog was foreign and has been wiped.
    @discardableResult
    func validateEnvironment(_ current: String) -> Bool {
        let stamped = (try? String(contentsOf: environmentURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stamped == current { return false }
        guard let stamped else {
            try? current.write(to: environmentURL, atomically: true, encoding: .utf8)
            return false
        }
        print("⚠️ [Sync] Catalog was written against the \(stamped) environment; this build uses \(current). Discarding sync state (local data untouched).")
        removeAll()
        try? current.write(to: environmentURL, atomically: true, encoding: .utf8)
        return true
    }

    var engineState: Data? {
        get { try? Data(contentsOf: stateURL) }
        set {
            if let newValue {
                try? newValue.write(to: stateURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: stateURL)
            }
        }
    }

    func rememberServerRecord(_ record: CKRecord) {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        systemFields[record.recordID.recordName] = archiver.encodedData
        persistRecords()
    }

    func serverRecord(forRecordName name: String) -> CKRecord? {
        guard let data = systemFields[name],
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        return CKRecord(coder: unarchiver)
    }

    /// Whether the server is known to hold this record, without paying to
    /// unarchive it. `serverRecord(forRecordName:)` runs a NSKeyedUnarchiver,
    /// which is far too expensive for the per-row sync indicator to call on
    /// every render.
    func hasServerRecord(forRecordName name: String) -> Bool {
        systemFields[name] != nil
    }

    func forgetRecord(recordName: String) {
        systemFields.removeValue(forKey: recordName)
        persistRecords()
        forgetAudioUploaded(recordName: recordName)
        forgetChangedKeys(recordName: recordName)
        forgetFailedRecord(recordName: recordName)
        forgetRefetchNeeded(recordName: recordName)
    }

    func knownRecordNames() -> Set<String> {
        Set(systemFields.keys)
    }

    // MARK: - Audio assets

    /// Remembered only after a save carrying the asset actually succeeded, so
    /// a failed upload retries with the audio still attached.
    func rememberAudioUploaded(recordName: String) {
        guard audioUploaded.insert(recordName).inserted else { return }
        persistAudioUploaded()
    }

    func hasUploadedAudio(recordName: String) -> Bool {
        audioUploaded.contains(recordName)
    }

    func forgetAudioUploaded(recordName: String) {
        guard audioUploaded.remove(recordName) != nil else { return }
        persistAudioUploaded()
    }

    // MARK: - Changed keys

    /// nil when nothing is pending for this record. `.all` and `.only` are
    /// distinct answers: see the enum's note.
    func changedKeys(forRecordName name: String) -> ChangedKeys? {
        changedKeys[name]
    }

    func rememberChangedKeys(_ entry: ChangedKeys, forRecordName name: String) {
        guard changedKeys[name] != entry else { return }
        changedKeys[name] = entry
        persistChangedKeys()
    }

    /// Called once a save is confirmed (or the record is gone): the pending
    /// change it described no longer exists.
    func forgetChangedKeys(recordName: String) {
        guard changedKeys.removeValue(forKey: recordName) != nil else { return }
        persistChangedKeys()
    }

    /// Disabling sync drops every pending change, so the descriptions of what
    /// those changes carried must go with them; re-enabling declares the whole
    /// library in full anyway.
    func clearAllChangedKeys() {
        guard !changedKeys.isEmpty else { return }
        changedKeys = [:]
        try? FileManager.default.removeItem(at: changedKeysURL)
    }

    // MARK: - Failed records

    func failedRecordNames() -> Set<String> {
        failedRecords
    }

    func rememberFailedRecord(recordName: String) {
        guard failedRecords.insert(recordName).inserted else { return }
        persistFailedRecords()
    }

    func forgetFailedRecord(recordName: String) {
        guard failedRecords.remove(recordName) != nil else { return }
        persistFailedRecords()
    }

    func clearFailedRecords() {
        guard !failedRecords.isEmpty else { return }
        failedRecords = []
        persistFailedRecords()
    }

    // MARK: - Refetch needed

    func refetchNeededRecordNames() -> Set<String> {
        refetchNeeded
    }

    func rememberRefetchNeeded(recordName: String) {
        guard refetchNeeded.insert(recordName).inserted else { return }
        persistRefetchNeeded()
    }

    func forgetRefetchNeeded(recordName: String) {
        guard refetchNeeded.remove(recordName) != nil else { return }
        persistRefetchNeeded()
    }

    // MARK: - Position overlays

    func rememberPositionOverlay(_ overlay: PositionOverlay, forRecordName name: String) {
        positionOverlays[name] = overlay
        persistOverlays()
    }

    func positionOverlay(forRecordName name: String) -> PositionOverlay? {
        positionOverlays[name]
    }

    func forgetPositionOverlay(recordName: String) {
        // Called on every local save, so only touch the disk when there was
        // actually something to drop.
        guard positionOverlays.removeValue(forKey: recordName) != nil else { return }
        persistOverlays()
    }

    func removeAll() {
        systemFields = [:]
        positionOverlays = [:]
        audioUploaded = []
        changedKeys = [:]
        failedRecords = []
        refetchNeeded = []
        engineState = nil
        try? FileManager.default.removeItem(at: recordsURL)
        try? FileManager.default.removeItem(at: overlaysURL)
        try? FileManager.default.removeItem(at: audioUploadedURL)
        try? FileManager.default.removeItem(at: changedKeysURL)
        try? FileManager.default.removeItem(at: failedRecordsURL)
        try? FileManager.default.removeItem(at: refetchNeededURL)
    }

    private func persistRecords() {
        if let data = try? JSONEncoder().encode(systemFields) {
            try? data.write(to: recordsURL, options: .atomic)
        }
    }

    private func persistOverlays() {
        if let data = try? JSONEncoder().encode(positionOverlays) {
            try? data.write(to: overlaysURL, options: .atomic)
        }
    }

    private func persistAudioUploaded() {
        if let data = try? JSONEncoder().encode(audioUploaded) {
            try? data.write(to: audioUploadedURL, options: .atomic)
        }
    }

    private func persistChangedKeys() {
        if let data = try? JSONEncoder().encode(changedKeys) {
            try? data.write(to: changedKeysURL, options: .atomic)
        }
    }

    private func persistFailedRecords() {
        if let data = try? JSONEncoder().encode(failedRecords) {
            try? data.write(to: failedRecordsURL, options: .atomic)
        }
    }

    private func persistRefetchNeeded() {
        if let data = try? JSONEncoder().encode(refetchNeeded) {
            try? data.write(to: refetchNeededURL, options: .atomic)
        }
    }
}
