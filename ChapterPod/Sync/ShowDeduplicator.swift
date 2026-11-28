//
//  ShowDeduplicator.swift
//  ChapterPod
//

import CloudKit
import Foundation

/// Reconciliation between shows that describe the same feed under different
/// UUIDs: a device's pre-sync list against what CloudKit already had, and the
/// steady-state case of a remote twin arriving for a show this device already
/// has.
enum ShowDeduplicator {
    struct Resolution {
        var toUpload: [Show] = []
        var merged: [(localID: UUID, merged: Show, mergedNeedsUpload: Bool)] = []
    }

    /// Two shows are the same show when they point at the same feed. Feed-less
    /// shows (migrated profiles, "Save as Show") have nothing but their title
    /// to go on, and a feed-backed show is never the same thing as a feed-less
    /// one even if the titles match.
    static func isFeedTwin(_ a: Show, _ b: Show) -> Bool {
        if let aFeed = a.podcastId, let bFeed = b.podcastId { return aFeed == bFeed }
        if a.podcastId == nil && b.podcastId == nil { return a.title == b.title }
        return false
    }

    /// Folds a local show into its remote twin: the earlier `dateAdded` wins
    /// and any manual platform URL the remote is missing comes from the local
    /// copy. Reports whether the local side actually contributed anything, ie.
    /// whether the surviving record has to be re-uploaded.
    static func merge(local: Show, into remote: Show) -> (merged: Show, localContributed: Bool) {
        var merged = remote
        var localContributed = false
        if local.dateAdded < merged.dateAdded {
            merged.dateAdded = local.dateAdded
            localContributed = true
        }
        for keyPath in [\Show.spotifyURL, \Show.youtubeChannelURL, \Show.castroURL, \Show.accentColorHex] {
            if merged[keyPath: keyPath] == nil, let localValue = local[keyPath: keyPath] {
                merged[keyPath: keyPath] = localValue
                localContributed = true
            }
        }
        return (merged, localContributed)
    }

    static func resolve(localShows: [Show], remoteShows: [Show]) -> Resolution {
        var resolution = Resolution()

        for local in localShows {
            guard let remote = remoteShows.first(where: { isFeedTwin(local, $0) }) else {
                resolution.toUpload.append(local)
                continue
            }
            let (merged, localContributed) = merge(local: local, into: remote)
            resolution.merged.append((localID: local.id, merged: merged, mergedNeedsUpload: localContributed))
        }
        return resolution
    }

    // MARK: - Ongoing dedupe

    /// What to do when a fetched show turns out to be a twin of one this
    /// device already has under a different id. Two devices enabling sync at
    /// roughly the same time each upload their own copy and then each fetch
    /// the other's, so first-sync dedupe alone leaves two records per feed
    /// forever; this runs on every apply instead.
    struct RemoteTwinResolution {
        /// The single show that survives. Its `id` is the survivor's id.
        var merged: Show
        var survivorID: UUID
        var loserID: UUID
        /// True when the survivor's record in CloudKit does not yet hold these
        /// values (the local side contributed a field, or the local record is
        /// the survivor and may never have been uploaded).
        var survivorNeedsUpload: Bool
    }

    /// The survivor is the one with the lexicographically smaller record name.
    /// It has to be a property of the pair and nothing else: both devices run
    /// this independently, on opposite sides of the same pair, and they have
    /// to reach the same answer or they will delete each other's records.
    static func resolveRemoteTwin(local: Show, remote: Show) -> RemoteTwinResolution {
        let (folded, localContributed) = merge(local: local, into: remote)
        let localName = SyncRecordMapper.recordID(forShow: local.id).recordName
        let remoteName = SyncRecordMapper.recordID(forShow: remote.id).recordName
        let localSurvives = localName < remoteName

        var merged = folded
        merged.id = localSurvives ? local.id : remote.id
        return RemoteTwinResolution(
            merged: merged,
            survivorID: merged.id,
            loserID: localSurvives ? remote.id : local.id,
            survivorNeedsUpload: localContributed || localSurvives
        )
    }
}
