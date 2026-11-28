//
//  SyncRetryPolicy.swift
//  ChapterPod
//

import CloudKit
import Foundation

/// What to do about a failed record save. Pure and table-driven so the policy
/// can be unit tested without an engine or an iCloud account.
///
/// The policy is deliberately **retry by default**. It used to be the other way
/// round: a short allowlist of codes was re-enqueued and everything else fell
/// through to a `default:` that printed a line and dropped the change forever.
/// That silently stranded episodes, because the codes a large asset upload
/// actually hits (`.limitExceeded`, `.assetFileModified`, `.internalError`,
/// `.serverResponseLost`) were all in the "everything else" bucket. Giving up
/// is now an explicit, short list of failures where retrying provably cannot
/// help, and even those surface to the user rather than disappearing.
enum SyncRetryPolicy {

    /// How many times one record may fail before we stop retrying it and show
    /// the user a failed state with a Retry action. High enough that a bad
    /// network or a busy zone recovers on its own, low enough that a
    /// deterministic failure stops burning battery within a session.
    static let maxAttempts = 5

    enum Disposition: Equatable {
        /// `.serverRecordChanged`: merge against the server copy and re-send.
        case resolveConflict
        /// `.unknownItem` on a delete: already gone, which was the goal.
        case deletedRemotely
        /// `.unknownItem` on a save: the server does not hold the record our
        /// bookkeeping says it does. Forget the stale server memory and
        /// re-send as a fresh, full create.
        case recreate
        /// `.quotaExceeded`: the user's iCloud is full. Keep it queued and tell them.
        case quotaExceeded
        /// The custom zone is missing; recreate it, then re-send.
        case recreateZone
        /// Transient. Re-enqueue and let the engine try again.
        case retry
        /// Retrying cannot help. Surface it instead of hiding it.
        case terminal
    }

    /// Failures that will fail identically no matter how often they are tried:
    /// malformed requests, misconfiguration, and refusals. Everything not
    /// listed here is treated as transient, which is the safe direction to be
    /// wrong in: a pointless retry costs a request, an abandoned save costs the
    /// user their episode.
    private static let terminalCodes: Set<CKError.Code> = [
        .invalidArguments,
        .permissionFailure,
        .serverRejectedRequest,
        .constraintViolation,
        .badContainer,
        .badDatabase,
        .missingEntitlement,
        .incompatibleVersion,
        .managedAccountRestricted,
        .participantMayNeedVerification
    ]

    static func disposition(for code: CKError.Code) -> Disposition {
        switch code {
        case .serverRecordChanged:
            return .resolveConflict
        case .unknownItem:
            return .deletedRemotely
        case .quotaExceeded:
            return .quotaExceeded
        case .zoneNotFound, .userDeletedZone:
            return .recreateZone
        default:
            return terminalCodes.contains(code) ? .terminal : .retry
        }
    }

    /// What to do about a failed **save**. Differs from `disposition(for:)` in
    /// exactly one code: `.unknownItem` is never read as a tombstone.
    ///
    /// It used to be ("someone deleted this, delete wins"), and acting on it
    /// destroyed the local copy - working MP3 included, for an episode. But a
    /// save can hit `.unknownItem` with no deletion anywhere: a schema the
    /// environment does not have, or a cached change tag from a database this
    /// record was never in (the CloudKit environment split made that real).
    /// Genuine deletions arrive through the fetch stream as explicit deletion
    /// events, and that remains the only signal allowed to delete local data.
    /// The worst case of recreating is a deleted episode resurrecting on the
    /// other device; the worst case of the tombstone reading was the user's
    /// original audio destroyed over a bookkeeping error.
    static func saveDisposition(for code: CKError.Code) -> Disposition {
        let disposition = disposition(for: code)
        return disposition == .deletedRemotely ? .recreate : disposition
    }

    /// Whether a failure counts against the record's retry budget.
    ///
    /// Custom-zone batches are atomic: when one record in a batch is rejected,
    /// every other record in it fails with `.batchRequestFailed` despite being
    /// perfectly valid. Counting those would let a single poison record burn
    /// the budget of a whole episode's chapters riding in the same batch; the
    /// poison record's own failures are still counted, so once it exhausts its
    /// budget (or goes terminal) it leaves the queue and the innocents' next
    /// batch goes through - the loop is bounded by the guilty record's budget.
    static func countsAgainstAttemptBudget(_ code: CKError.Code) -> Bool {
        code != .batchRequestFailed
    }

    /// How long to wait before the next attempt. CloudKit supplies
    /// `retryAfterSeconds` on the errors where it has an opinion (rate
    /// limiting, service unavailable); otherwise this backs off geometrically
    /// so a persistent failure does not hammer the server.
    ///
    /// - Parameter attempt: how many times this record has already failed.
    static func retryDelay(for error: CKError, attempt: Int) -> TimeInterval {
        if let suggested = error.retryAfterSeconds, suggested > 0 {
            return suggested
        }
        // 2, 4, 8, 16, 32 seconds.
        return min(pow(2.0, Double(max(attempt, 1))), 32)
    }
}
