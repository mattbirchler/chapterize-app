//
//  SyncSchema.swift
//  ChapterPod
//

import CloudKit

/// Names shared by everything that touches CloudKit. One custom zone in the
/// private database holds all three record types.
enum SyncSchema {
    static let containerIdentifier = "iCloud.birchtree.ChapterPod"
    static let zoneID = CKRecordZone.ID(zoneName: "ChapterPodZone", ownerName: CKCurrentUserDefaultName)

    enum RecordType {
        static let show = "Show"
        static let episode = "Episode"
        static let chapter = "Chapter"
        /// The episode's MP3, deliberately its own record. CKSyncEngine hands
        /// fetches over as complete records with their assets materialized, so
        /// an audio asset living on the Episode record would make every other
        /// device re-download ~90MB whenever a title edit or a position tick
        /// touched that record. Chapters are split out for merge semantics;
        /// audio is split out for bandwidth.
        static let episodeAudio = "EpisodeAudio"
    }

    /// Reference back to the owning Episode record, on both Chapter and
    /// EpisodeAudio records. `.deleteSelf`, so deleting the episode cascades.
    static let episodeReferenceKey: CKRecord.FieldKey = "episode"

    /// The MP3 asset on an EpisodeAudio record.
    static let audioAssetKey: CKRecord.FieldKey = "audio"

    /// Monotonic content counter on an EpisodeAudio record. 0 or absent for
    /// audio written before enhancement existed; a device replaces its local
    /// file only when a fetched record's revision is greater than its own.
    static let audioRevisionKey: CKRecord.FieldKey = "audioRevision"

    /// Episode record field names. Named constants because sparse saves match
    /// a device's changed-key set against these by string: a typo would
    /// silently drop a field from every upload it should have travelled in.
    enum EpisodeKey {
        static let title: CKRecord.FieldKey = "episodeTitle"
        static let showName: CKRecord.FieldKey = "showName"
        static let showID: CKRecord.FieldKey = "showID"
        static let originalFileName: CKRecord.FieldKey = "originalFileName"
        static let createdAt: CKRecord.FieldKey = "createdAt"
        static let playbackPosition: CKRecord.FieldKey = "playbackPosition"
        static let positionModifiedAt: CKRecord.FieldKey = "positionModifiedAt"
        static let artwork: CKRecord.FieldKey = "artwork"
        static let subtitles: CKRecord.FieldKey = "subtitles"
        /// Size of the episode's MP3 in bytes. It travels on the Episode
        /// record rather than the EpisodeAudio record on purpose: a device
        /// waiting on the audio has only the Episode record, so this is the
        /// one way it can tell the user how much is still coming. CloudKit
        /// reports no transfer progress, so the size is the only honest
        /// number available while a download is outstanding.
        static let audioByteCount: CKRecord.FieldKey = "audioByteCount"
        /// The Birchcast draft this episode was sent to (`BirchcastEpisodeLink`
        /// as one JSON string), so a second send from any device updates
        /// that draft. Absent until the episode is first sent.
        static let birchcastEpisode: CKRecord.FieldKey = "birchcastEpisode"
    }
}
