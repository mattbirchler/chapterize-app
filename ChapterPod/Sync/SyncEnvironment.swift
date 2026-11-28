//
//  SyncEnvironment.swift
//  ChapterPod
//

import Foundation
#if os(macOS)
import Security
#endif

/// Which CloudKit environment this process talks to ("Production" or
/// "Development"). CloudKit's two environments are fully separate databases,
/// but everything the sync layer remembers on disk - server change tags,
/// engine change tokens, audio-uploaded marks - is keyed by record name alone.
/// Feeding one environment's memory to the other is what once let an
/// `.unknownItem` be misread as a remote deletion and destroy local episodes,
/// so the catalog stamps itself with this value and treats a mismatch as
/// foreign state.
enum SyncEnvironment {
    static var current: String {
        #if os(macOS)
        // macOS is where two differently-entitled copies genuinely coexist
        // (an Xcode-installed build beside the App Store copy, sharing one
        // container), so read the truth off this process's code signature. A
        // dev-signed build with no environment entitlement defaults to the
        // Development (Sandbox) database.
        if let task = SecTaskCreateFromSelf(nil),
           let value = SecTaskCopyValueForEntitlement(
               task,
               "com.apple.developer.icloud-container-environment" as CFString,
               nil
           ) as? String {
            return value
        }
        return "Development"
        #else
        // iOS has no public API to introspect signed entitlements, but it also
        // cannot install two copies of one bundle ID side by side. Every build
        // is pinned to Production in ChapterPod.entitlements; keep this
        // constant in step with that file.
        return "Production"
        #endif
    }
}
