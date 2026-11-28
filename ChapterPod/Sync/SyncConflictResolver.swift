//
//  SyncConflictResolver.swift
//  ChapterPod
//

import CloudKit

/// Merge policy for CloudKit save conflicts. The server record is the base
/// (its change tag lets the retry succeed); we lay our own edits back on top.
enum SyncConflictResolver {
    private static let positionKeys: Set<String> = ["playbackPosition", "positionModifiedAt"]

    static func resolve(serverRecord: CKRecord, localRecord: CKRecord, locallyChangedKeys: Set<String>) -> CKRecord {
        for key in locallyChangedKeys where !positionKeys.contains(key) {
            serverRecord[key] = localRecord[key]
        }

        if locallyChangedKeys.contains("playbackPosition") {
            let serverStamp = serverRecord["positionModifiedAt"] as? Date ?? .distantPast
            let localStamp = localRecord["positionModifiedAt"] as? Date ?? .distantPast
            if localStamp > serverStamp {
                serverRecord["playbackPosition"] = localRecord["playbackPosition"]
                serverRecord["positionModifiedAt"] = localRecord["positionModifiedAt"]
            }
        }
        return serverRecord
    }
}
