//
//  SyncRetryPolicyTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CloudKit
@testable import Chapterize

/// The policy that decides whether a failed save is retried. These tests exist
/// because the original policy was an allowlist with a `default:` that dropped
/// the change forever, and the codes a large asset upload actually hits were
/// all in the default branch. The direction of the default is the bug.
struct SyncRetryPolicyTests {

    /// The codes that stranded episodes in the field. Every one of them used
    /// to fall through to "give up silently".
    @Test(arguments: [
        CKError.Code.limitExceeded,
        .assetFileModified,
        .assetFileNotFound,
        .internalError,
        .serverResponseLost,
        .operationCancelled,
        .notAuthenticated,
        .changeTokenExpired,
        .partialFailure
    ])
    func previouslyAbandonedCodesAreRetried(code: CKError.Code) {
        #expect(SyncRetryPolicy.disposition(for: code) == .retry)
    }

    /// The transient codes the old allowlist did cover must keep working.
    @Test(arguments: [
        CKError.Code.networkFailure,
        .networkUnavailable,
        .serviceUnavailable,
        .requestRateLimited,
        .zoneBusy,
        .batchRequestFailed,
        .referenceViolation
    ])
    func knownTransientCodesAreStillRetried(code: CKError.Code) {
        #expect(SyncRetryPolicy.disposition(for: code) == .retry)
    }

    /// Giving up is now an explicit, short list: requests that are malformed,
    /// refused, or impossible for this app to make.
    @Test(arguments: [
        CKError.Code.invalidArguments,
        .permissionFailure,
        .serverRejectedRequest,
        .constraintViolation,
        .badContainer,
        .badDatabase,
        .missingEntitlement,
        .incompatibleVersion
    ])
    func hopelessCodesAreTerminal(code: CKError.Code) {
        #expect(SyncRetryPolicy.disposition(for: code) == .terminal)
    }

    /// The codes with dedicated handling keep it: they are not plain retries.
    @Test func specialCasesKeepTheirOwnDisposition() {
        #expect(SyncRetryPolicy.disposition(for: .serverRecordChanged) == .resolveConflict)
        #expect(SyncRetryPolicy.disposition(for: .unknownItem) == .deletedRemotely)
        #expect(SyncRetryPolicy.disposition(for: .quotaExceeded) == .quotaExceeded)
        #expect(SyncRetryPolicy.disposition(for: .zoneNotFound) == .recreateZone)
        #expect(SyncRetryPolicy.disposition(for: .userDeletedZone) == .recreateZone)
    }

    /// A failed save is never a deletion signal. unknownItem can mean a schema
    /// the environment lacks or a change tag cached from a database the record
    /// was never in; genuine deletions arrive through the fetch stream as
    /// explicit deletion events. The worst case of recreating is a
    /// resurrected episode; the worst case of the old tombstone reading was
    /// the user's original MP3 destroyed over a bookkeeping error.
    @Test func unknownItemOnASaveRecreatesInsteadOfDeleting() {
        #expect(SyncRetryPolicy.saveDisposition(for: .unknownItem) == .recreate)
        // The delete path keeps the tombstone reading: a delete that finds
        // the record already gone has achieved its goal.
        #expect(SyncRetryPolicy.disposition(for: .unknownItem) == .deletedRemotely)
    }

    /// The save override touches exactly one code; every other failure is
    /// handled the same way on both paths.
    @Test func saveDispositionOnlyDivergesOnUnknownItem() {
        for code: CKError.Code in [.serverRecordChanged, .quotaExceeded, .zoneNotFound,
                                   .networkFailure, .invalidArguments, .permissionFailure,
                                   .batchRequestFailed, .limitExceeded] {
            #expect(SyncRetryPolicy.saveDisposition(for: code)
                == SyncRetryPolicy.disposition(for: code))
        }
    }

    /// Zone batches are atomic, so one bad record fails every record batched
    /// with it as .batchRequestFailed. Those casualties must not burn their
    /// own retry budgets: a poison episode record would otherwise take all of
    /// its chapters down with it. The guilty record still pays normally, which
    /// is what bounds the loop.
    @Test func batchCasualtiesDoNotBurnTheRetryBudget() {
        #expect(!SyncRetryPolicy.countsAgainstAttemptBudget(.batchRequestFailed))
        for code: CKError.Code in [.networkFailure, .serviceUnavailable, .limitExceeded,
                                   .assetFileModified, .internalError, .zoneBusy] {
            #expect(SyncRetryPolicy.countsAgainstAttemptBudget(code))
        }
    }

    /// CloudKit's own retry hint wins when it has one; otherwise back off
    /// geometrically rather than hammering the server.
    @Test func retryDelayPrefersTheServerHint() {
        let hinted = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 12.0])
        #expect(SyncRetryPolicy.retryDelay(for: hinted, attempt: 1) == 12.0)
    }

    @Test func retryDelayBacksOffAndIsCapped() {
        let error = CKError(.networkFailure)
        #expect(SyncRetryPolicy.retryDelay(for: error, attempt: 1) == 2)
        #expect(SyncRetryPolicy.retryDelay(for: error, attempt: 3) == 8)
        // Capped so a long-lived failure does not drift into hours.
        #expect(SyncRetryPolicy.retryDelay(for: error, attempt: 99) == 32)
    }
}
