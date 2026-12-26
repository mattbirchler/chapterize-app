//
//  SyncRecordMapper.swift
//  ChapterPod
//

import CloudKit
import Foundation

/// Pure mapping between app models and CKRecords. No networking; CKRecord and
/// CKAsset construction needs no iCloud account, so this is fully unit-testable.
struct EpisodeSyncSnapshot {
    var episodeID: UUID
    var episodeTitle: String
    var showName: String?
    var showID: UUID?
    var originalFileName: String
    var createdAt: Date
    var playbackPosition: TimeInterval
    var positionModifiedAt: Date
    var artwork: Data?
    /// nil until conversion finished; record not enqueued until set.
    var audioFileURL: URL?
    /// Size of `audioFileURL` in bytes, 0 when there is no audio yet. Uploaded
    /// with the episode metadata so a device still waiting on the asset can
    /// say how large the download is.
    var audioByteCount: Int64 = 0
    /// Monotonic counter bumped every time `current.mp3` is replaced
    /// (enhance or revert); travels on the EpisodeAudio record, not this one.
    var audioRevision: Int = 0
    /// nil when the episode has no subtitles.
    var subtitlesFileURL: URL?
    /// The Birchcast draft this episode was sent to, if it has been.
    var birchcastEpisode: BirchcastEpisodeLink?
}

enum SyncRecordMapper {

    // MARK: - Record IDs

    static func recordID(forShow id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "show-\(id.uuidString)", zoneID: SyncSchema.zoneID)
    }

    static func recordID(forEpisode id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "episode-\(id.uuidString)", zoneID: SyncSchema.zoneID)
    }

    static func recordID(forChapter id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "chapter-\(id.uuidString)", zoneID: SyncSchema.zoneID)
    }

    /// Keyed by the episode it belongs to: one audio record per episode, and
    /// the name alone is enough to find its owner when a fetch arrives.
    static func recordID(forEpisodeAudio episodeID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "audio-\(episodeID.uuidString)", zoneID: SyncSchema.zoneID)
    }

    /// Record names are prefixed so a name alone identifies its type, which is
    /// all CloudKit gives you in a deletion notification.
    static func entityID(fromRecordName name: String) -> (type: String, id: UUID)? {
        for (prefix, type) in [("show-", SyncSchema.RecordType.show),
                                ("episode-", SyncSchema.RecordType.episode),
                                ("chapter-", SyncSchema.RecordType.chapter),
                                ("audio-", SyncSchema.RecordType.episodeAudio)] {
            if name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))) {
                return (type, id)
            }
        }
        return nil
    }

    // MARK: - Asset helpers

    private static func asset(for data: Data) -> CKAsset {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck-asset-\(UUID().uuidString)")
        try? data.write(to: url)
        return CKAsset(fileURL: url)
    }

    /// A CKAsset over a **copy** of a working-directory file.
    ///
    /// CloudKit reads an asset's file lazily, while the upload runs. Pointing
    /// an asset straight at `current.mp3` or `subtitles.json` means any write
    /// to that file mid-upload (an enhancement swap, a transcript finishing, a
    /// re-import) fails the save with `.assetFileModified`. A 127MB MP3 leaves
    /// that window open for minutes. Copying first costs one disk copy and
    /// removes the race entirely; the temp file is reclaimed by the system.
    ///
    /// Falls back to the live URL if the copy fails, since an upload that might
    /// race is still better than no upload at all.
    static func stableAsset(copying fileURL: URL) -> CKAsset {
        let fm = FileManager.default
        let destination = fm.temporaryDirectory
            .appendingPathComponent("ck-asset-\(UUID().uuidString)-\(fileURL.lastPathComponent)")
        do {
            try fm.copyItem(at: fileURL, to: destination)
            return CKAsset(fileURL: destination)
        } catch {
            print("⚠️ [Sync] Could not snapshot \(fileURL.lastPathComponent) for upload: \(error)")
            return CKAsset(fileURL: fileURL)
        }
    }

    /// Size of a file in bytes, 0 when it cannot be read.
    static func byteCount(of fileURL: URL) -> Int64 {
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func data(from asset: CKAsset?) -> Data? {
        guard let url = asset?.fileURL else { return nil }
        return try? Data(contentsOf: url)
    }

    // MARK: - Show

    static func record(for show: Show, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncSchema.RecordType.show, recordID: recordID(forShow: show.id))
        record["title"] = show.title
        record["artistName"] = show.artistName
        record["podcastId"] = show.podcastId
        record["feedURL"] = show.feedURL
        record["applePodcastsURL"] = show.applePodcastsURL
        record["spotifyURL"] = show.spotifyURL
        record["youtubeChannelURL"] = show.youtubeChannelURL
        record["castroURL"] = show.castroURL
        record["accentColor"] = show.accentColorHex
        record["dateAdded"] = show.dateAdded
        record["sortOrder"] = show.sortOrder
        // Feed-less shows have no other artwork source, so only they carry it.
        let showArtwork: CKAsset? = (show.podcastId == nil) ? show.artworkData.map { asset(for: $0) } : nil
        record["artwork"] = showArtwork
        return record
    }

    static func show(from record: CKRecord) -> Show {
        var show = Show(title: record["title"] as? String ?? "")
        if let id = entityID(fromRecordName: record.recordID.recordName)?.id {
            show.id = id
        }
        show.artistName = record["artistName"] as? String ?? ""
        show.podcastId = record["podcastId"] as? String
        show.feedURL = record["feedURL"] as? String
        show.applePodcastsURL = record["applePodcastsURL"] as? String
        show.spotifyURL = record["spotifyURL"] as? String
        show.youtubeChannelURL = record["youtubeChannelURL"] as? String
        show.castroURL = record["castroURL"] as? String
        show.accentColorHex = record["accentColor"] as? String
        show.dateAdded = record["dateAdded"] as? Date ?? Date()
        show.sortOrder = record["sortOrder"] as? Int ?? 0
        show.artworkData = data(from: record["artwork"] as? CKAsset)
        // Caches never travel over sync; leave every cache field at its default.
        show.episodes = []
        show.artworkURL = nil
        show.showDescription = nil
        show.genre = nil
        show.unseenEpisodeCount = 0
        show.lastRefreshed = nil
        show.ratingAverage = nil
        show.ratingCount = nil
        show.ratingFetchedAt = nil
        show.storefrontRatings = nil
        show.storefrontRatingsFetchedAt = nil
        return show
    }

    // MARK: - Episode

    static func record(for episode: EpisodeSyncSnapshot, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncSchema.RecordType.episode, recordID: recordID(forEpisode: episode.episodeID))
        record[SyncSchema.EpisodeKey.title] = episode.episodeTitle
        record[SyncSchema.EpisodeKey.showName] = episode.showName
        record[SyncSchema.EpisodeKey.showID] = episode.showID?.uuidString
        record[SyncSchema.EpisodeKey.originalFileName] = episode.originalFileName
        record[SyncSchema.EpisodeKey.createdAt] = episode.createdAt
        record[SyncSchema.EpisodeKey.playbackPosition] = episode.playbackPosition
        record[SyncSchema.EpisodeKey.positionModifiedAt] = episode.positionModifiedAt
        record[SyncSchema.EpisodeKey.artwork] = episode.artwork.map { asset(for: $0) }
        record[SyncSchema.EpisodeKey.subtitles] = episode.subtitlesFileURL.map { stableAsset(copying: $0) }
        record[SyncSchema.EpisodeKey.audioByteCount] = episode.audioByteCount as CKRecordValue
        record[SyncSchema.EpisodeKey.birchcastEpisode] = episode.birchcastEpisode?.encoded
        return record
    }

    /// Every field an Episode record carries, listed explicitly rather than
    /// read back off `allKeys()`: a nil value (a cleared show name, removed
    /// artwork) is absent from `allKeys()` but still has to travel. Audio is
    /// not among them; it lives on its own EpisodeAudio record.
    static let episodeFieldKeys: [CKRecord.FieldKey] = [
        SyncSchema.EpisodeKey.title, SyncSchema.EpisodeKey.showName,
        SyncSchema.EpisodeKey.showID, SyncSchema.EpisodeKey.originalFileName,
        SyncSchema.EpisodeKey.createdAt, SyncSchema.EpisodeKey.playbackPosition,
        SyncSchema.EpisodeKey.positionModifiedAt, SyncSchema.EpisodeKey.artwork,
        SyncSchema.EpisodeKey.subtitles, SyncSchema.EpisodeKey.audioByteCount,
        SyncSchema.EpisodeKey.birchcastEpisode
    ]

    /// Which Episode fields a save actually puts on the wire. CloudKit uploads
    /// only the keys set on the record instance and leaves the rest untouched
    /// server-side, so narrowing this list is what keeps a playback-position
    /// push from re-uploading the whole episode.
    ///
    /// - Parameters:
    ///   - changedKeys: keys this device changed, or nil for "all of them".
    ///   - isFirstUpload: true when the server has never seen the record, in
    ///     which case it must arrive complete whatever the bookkeeping says.
    static func episodeUploadKeys(changedKeys: Set<String>?,
                                  isFirstUpload: Bool) -> [CKRecord.FieldKey] {
        // Sparse saves are only safe against a record the server already
        // holds; a brand new one has to arrive complete.
        guard let changedKeys, !isFirstUpload else { return episodeFieldKeys }
        return episodeFieldKeys.filter { changedKeys.contains($0) }
    }

    // MARK: - Episode audio

    /// The MP3, as its own record so ordinary Episode fetches stay tiny. No
    /// longer strictly write-once: `current.mp3` can be replaced by an
    /// enhance or a revert, so this is replace-with-newer, keyed by
    /// `audioRevision`. The reference makes CloudKit delete it with its episode.
    static func record(forEpisodeAudio episodeID: UUID, fileURL: URL, revision: Int, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncSchema.RecordType.episodeAudio,
                                          recordID: recordID(forEpisodeAudio: episodeID))
        record[SyncSchema.audioAssetKey] = stableAsset(copying: fileURL)
        record[SyncSchema.audioRevisionKey] = revision as CKRecordValue
        record[SyncSchema.episodeReferenceKey] = CKRecord.Reference(
            recordID: recordID(forEpisode: episodeID), action: .deleteSelf
        )
        return record
    }

    /// Where a fetched EpisodeAudio record's MP3 landed on disk.
    static func audioFileURL(from record: CKRecord) -> URL? {
        guard record.recordType == SyncSchema.RecordType.episodeAudio else { return nil }
        return (record[SyncSchema.audioAssetKey] as? CKAsset)?.fileURL
    }

    /// The revision a fetched EpisodeAudio record carries; 0 when the record
    /// predates audio enhancement.
    static func audioRevision(from record: CKRecord) -> Int {
        (record[SyncSchema.audioRevisionKey] as? Int) ?? 0
    }

    /// Whether a record actually carries the audio asset. A fetched
    /// EpisodeAudio record that has it proves the server already holds the
    /// MP3, so the receiving device must never send it back.
    static func carriesAudioAsset(_ record: CKRecord) -> Bool {
        audioFileURL(from: record) != nil
    }

    /// Copies `keys` from one record onto another, nil values included (that is
    /// how a field gets cleared). Keys left out keep their server value.
    static func copy(keys: [CKRecord.FieldKey], from source: CKRecord, to target: CKRecord) {
        for key in keys {
            target[key] = source[key]
        }
    }

    static func episodeSnapshot(from record: CKRecord) -> EpisodeSyncSnapshot {
        let episodeID = entityID(fromRecordName: record.recordID.recordName)?.id ?? UUID()
        let showID = (record[SyncSchema.EpisodeKey.showID] as? String).flatMap(UUID.init(uuidString:))
        return EpisodeSyncSnapshot(
            episodeID: episodeID,
            episodeTitle: record[SyncSchema.EpisodeKey.title] as? String ?? "",
            showName: record[SyncSchema.EpisodeKey.showName] as? String,
            showID: showID,
            originalFileName: record[SyncSchema.EpisodeKey.originalFileName] as? String ?? "",
            createdAt: record[SyncSchema.EpisodeKey.createdAt] as? Date ?? Date(),
            playbackPosition: record[SyncSchema.EpisodeKey.playbackPosition] as? TimeInterval ?? 0,
            positionModifiedAt: record[SyncSchema.EpisodeKey.positionModifiedAt] as? Date ?? Date(),
            artwork: data(from: record[SyncSchema.EpisodeKey.artwork] as? CKAsset),
            // Audio travels on its own record type, never on this one.
            audioFileURL: nil,
            audioByteCount: (record[SyncSchema.EpisodeKey.audioByteCount] as? Int64) ?? 0,
            subtitlesFileURL: (record[SyncSchema.EpisodeKey.subtitles] as? CKAsset)?.fileURL,
            birchcastEpisode: BirchcastEpisodeLink(encoded: record[SyncSchema.EpisodeKey.birchcastEpisode] as? String)
        )
    }

    // MARK: - Chapter

    static func record(for chapter: Chapter, episodeID: UUID, existing: CKRecord?) -> CKRecord {
        let record = existing ?? CKRecord(recordType: SyncSchema.RecordType.chapter, recordID: recordID(forChapter: chapter.id))
        record["startTime"] = chapter.startTime
        record["title"] = chapter.title
        record["linkURL"] = chapter.linkURL?.absoluteString
        record["image"] = chapter.imageData.map { asset(for: $0) }
        // CloudKit cascades chapter deletion when the owning episode record dies.
        record[SyncSchema.episodeReferenceKey] = CKRecord.Reference(
            recordID: recordID(forEpisode: episodeID), action: .deleteSelf
        )
        return record
    }

    static func chapter(from record: CKRecord) -> Chapter {
        let id = entityID(fromRecordName: record.recordID.recordName)?.id ?? UUID()
        let linkURL = (record["linkURL"] as? String).flatMap(URL.init(string:))
        return Chapter(
            id: id,
            startTime: record["startTime"] as? TimeInterval ?? 0,
            title: record["title"] as? String ?? "",
            imageData: data(from: record["image"] as? CKAsset),
            linkURL: linkURL
        )
    }
}
