//
//  MagicChapterService.swift
//  ChapterPod
//
//  Magic Chapters on Apple's models. On iOS 27 and macOS 27 the run goes to
//  Apple's larger server model on Private Cloud Compute, which keeps the
//  transcript inside Apple's privacy guarantees and has a window big enough
//  to see most of an episode at once. If that model is unavailable, over its
//  daily allowance, or fails mid-run, the same job restarts on the on-device
//  model; when neither model exists the feature is not offered. Either way
//  the transcript goes through in chunks sized off the model's context
//  size, each chunk answered with structured output, and
//  ChapterProposalMerger turns the pieces into one list. There is no API
//  key and nothing leaves Apple's platforms.
//

import Foundation
import FoundationModels
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum MagicChapterService {
    enum MagicChapterError: LocalizedError {
        case unavailable(String)
        case noTranscript
        case noChaptersGenerated
        case generation(String)

        var errorDescription: String? {
            switch self {
            case .unavailable(let reason): return reason
            case .noTranscript: return "This episode has no transcript to work from."
            case .noChaptersGenerated: return "The model could not find any chapter boundaries in this transcript."
            case .generation(let message): return message
            }
        }
    }

    /// A finished run: the chapters and the model that produced them.
    struct Result {
        let chapters: [Chapter]
        let provider: MagicChapterProvider
    }

    nonisolated private static let log = Logger(subsystem: "birchtree.ChapterPod", category: "MagicChapters")

    /// The managed entitlement Private Cloud Compute checks at request time.
    /// `PrivateCloudComputeLanguageModel.availability` says `.available`
    /// without it and the first request then traps, so the model is never
    /// even constructed unless the build carries this.
    static let cloudEntitlementKey = "com.apple.developer.private-cloud-compute"

    /// Signing does not change while the process runs.
    private static let isCloudEntitled = AppEntitlements.has(cloudEntitlementKey)

    /// App build plus OS version: the scope of a crash suspension.
    private static let environmentStamp: String = {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(build)/\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }()

    private static let crashGuard = CloudModelCrashGuard(defaults: .standard, environment: environmentStamp)

    /// Call once at launch, before anything reads availability: turns a
    /// cloud call that never returned last time into a suspension, arranges
    /// for a normal quit not to look like one, and logs the state.
    static func noteLaunch() {
        if crashGuard.noteLaunch() {
            log.fault("A Private Cloud Compute call was still in flight when the app last exited; the cloud model is suspended for this app build and OS version")
        }
        NotificationCenter.default.addObserver(forName: Self.willTerminateNotification, object: nil, queue: .main) { _ in
            crashGuard.endCall()
        }
        logAvailability(context: "Launch")
    }

    private static var willTerminateNotification: Notification.Name {
        #if os(macOS)
        NSApplication.willTerminateNotification
        #else
        UIApplication.willTerminateNotification
        #endif
    }

    // MARK: - Availability

    /// Writes one line to the unified log describing both models and which
    /// one a run would use. Called at launch and at the start of every run,
    /// so Console (subsystem birchtree.ChapterPod, category MagicChapters)
    /// shows whether the Private Cloud Compute entitlement is in effect.
    static func logAvailability(context: String) {
        var cloud = "not offered before iOS 27 / macOS 27"
        if !isCloudEntitled {
            cloud = "skipped: this build is not signed with \(cloudEntitlementKey)"
        } else if crashGuard.isSuspended {
            cloud = "suspended: a call never returned in this app build and OS version"
        } else if #available(iOS 27, macOS 27, *) {
            let model = CloudModel.shared
            switch model.availability {
            case .available:
                let quota = model.quotaUsage
                cloud = quota.isLimitReached ? "available, daily quota used up" : "available"
                if case .belowLimit(let status) = quota.status, status.isApproachingLimit {
                    cloud += ", approaching quota"
                }
            case .unavailable(.deviceNotEligible):
                cloud = "unavailable (device not eligible: entitlement missing, region, or Apple Intelligence off)"
            case .unavailable(.systemNotReady):
                cloud = "unavailable (system not ready)"
            case .unavailable:
                cloud = "unavailable"
            }
        }

        let onDevice: String
        switch SystemLanguageModel.default.availability {
        case .available: onDevice = "available"
        case .unavailable(.deviceNotEligible): onDevice = "unavailable (device not eligible)"
        case .unavailable(.appleIntelligenceNotEnabled): onDevice = "unavailable (Apple Intelligence not enabled)"
        case .unavailable(.modelNotReady): onDevice = "unavailable (model not ready)"
        case .unavailable: onDevice = "unavailable"
        }

        let chain = providers.map(\.rawValue).joined(separator: " then ")
        let plan = chain.isEmpty ? "nothing (feature hidden)" : chain
        log.notice("\(context, privacy: .public): cloud model \(cloud, privacy: .public); on-device model \(onDevice, privacy: .public); would use \(plan, privacy: .public)")
    }

    /// The models this device can use right now, first choice first.
    static var providers: [MagicChapterProvider] {
        MagicChapterProviderChain.providers(for: currentAvailability)
    }

    static var isAvailable: Bool {
        !providers.isEmpty
    }

    static var currentAvailability: MagicChapterProviderChain.Availability {
        var cloudAvailable = false
        var cloudQuotaReached = false
        let cloudSuspended = crashGuard.isSuspended
        if #available(iOS 27, macOS 27, *), isCloudEntitled, !cloudSuspended {
            let model = CloudModel.shared
            cloudAvailable = model.isAvailable
            cloudQuotaReached = cloudAvailable && model.quotaUsage.isLimitReached
        }
        return MagicChapterProviderChain.Availability(
            cloudAvailable: cloudAvailable,
            cloudEntitled: isCloudEntitled,
            cloudSuspended: cloudSuspended,
            cloudQuotaReached: cloudQuotaReached,
            onDeviceAvailable: SystemLanguageModel.default.isAvailable
        )
    }

    /// Why the button is hidden, phrased for the person holding the device.
    /// Nil whenever any model can run.
    static var unavailableReason: String? {
        let availability = currentAvailability
        guard MagicChapterProviderChain.providers(for: availability).isEmpty else { return nil }
        if availability.cloudQuotaReached {
            return quotaMessage(resetDate: cloudQuotaResetDate)
        }
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Apple Intelligence is not available right now."
        case .unavailable(.deviceNotEligible):
            return "This device does not support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in Settings to use Magic Chapters."
        case .unavailable(.modelNotReady):
            return "The on-device model is still downloading. Try again in a few minutes."
        case .unavailable:
            return "Apple Intelligence is not available right now."
        }
    }

    private static var cloudQuotaResetDate: Date? {
        if #available(iOS 27, macOS 27, *), isCloudEntitled, !crashGuard.isSuspended {
            return CloudModel.shared.quotaUsage.resetDate
        }
        return nil
    }

    /// One shared instance: the class is observable and reports availability
    /// and quota, so building one per toolbar render would be wasteful.
    @available(iOS 27, macOS 27, *)
    private enum CloudModel {
        static let shared = PrivateCloudComputeLanguageModel()
    }

    // MARK: - Generation

    /// Produces a chapter list for `subtitles`, trying each available model
    /// in order. `progress` is called on the caller's actor with a 0...1
    /// fraction after each chunk, and drops back to 0 if a run restarts on
    /// the next model.
    static func generateChapters(
        from subtitles: [Subtitle],
        duration: TimeInterval,
        progress: @MainActor @Sendable (Double) -> Void
    ) async throws -> Result {
        logAvailability(context: "Magic Chapters run")
        let chain = providers
        guard !chain.isEmpty else {
            throw MagicChapterError.unavailable(unavailableReason ?? "Apple Intelligence is not available right now.")
        }
        guard !TranscriptChunker.blocks(from: subtitles).isEmpty else {
            throw MagicChapterError.noTranscript
        }

        for (position, provider) in chain.enumerated() {
            let isLastResort = position == chain.count - 1
            do {
                let chapters = try await run(on: provider, subtitles: subtitles, duration: duration, progress: progress)
                log.notice("Finished on \(provider.rawValue, privacy: .public) with \(chapters.count) chapters")
                return Result(chapters: chapters, provider: provider)
            } catch is CancellationError {
                log.notice("Cancelled while running on \(provider.rawValue, privacy: .public)")
                throw CancellationError()
            } catch let failure as ProviderFailure {
                log.error("\(provider.rawValue, privacy: .public) is unusable: \(String(describing: failure.underlying), privacy: .public)\(isLastResort ? "" : "; falling back to the next model", privacy: .public)")
                // The model itself could not be used (no network, allowance
                // used up, service down). Hand the whole job to the next
                // model rather than reporting a failure the fallback exists for.
                if isLastResort {
                    throw MagicChapterError.generation(friendlyMessage(for: failure.underlying, provider: provider))
                }
                progress(0)
            } catch {
                // The model ran but produced nothing usable. The next model
                // may read the transcript differently, so it gets a turn too;
                // only the last one's verdict is final.
                log.error("\(provider.rawValue, privacy: .public) produced no chapters: \(String(describing: error), privacy: .public)\(isLastResort ? "" : "; falling back to the next model", privacy: .public)")
                if isLastResort { throw error }
                progress(0)
            }
        }
        throw MagicChapterError.noChaptersGenerated
    }

    /// The provider is unusable for this run, as opposed to having trouble
    /// with one section of it.
    private struct ProviderFailure: Error {
        let underlying: Error
    }

    private static func run(
        on provider: MagicChapterProvider,
        subtitles: [Subtitle],
        duration: TimeInterval,
        progress: @MainActor @Sendable (Double) -> Void
    ) async throws -> [Chapter] {
        let budget = try await chunkTokenBudget(for: provider)
        let chunks = TranscriptChunker.chunks(from: subtitles, tokenBudget: budget)
        guard !chunks.isEmpty else { throw MagicChapterError.noTranscript }
        log.notice("Running on \(provider.rawValue, privacy: .public): \(chunks.count) chunks of up to \(budget) tokens")

        var results: [(chunk: TranscriptChunk, proposals: [ChapterProposal])] = []
        var previous: ChapterProposal?
        var lastError: Error?

        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            do {
                let proposals = try await proposals(for: chunk, on: provider, previous: previous, chunkIndex: index, chunkCount: chunks.count)
                results.append((chunk, proposals))
                if let last = proposals.last { previous = last }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error where isProviderFailure(error, on: provider) {
                throw ProviderFailure(underlying: error)
            } catch {
                // One bad section (a guardrail trip, a decode failure) should
                // not sink the other fifty minutes. Remember it in case every
                // section fails the same way.
                lastError = error
                results.append((chunk, []))
            }
            progress(Double(index + 1) / Double(chunks.count))
        }

        let chapters = ChapterProposalMerger.merge(results, duration: duration)
        if chapters.isEmpty {
            if let lastError, results.allSatisfy({ $0.proposals.isEmpty }) {
                throw MagicChapterError.generation(friendlyMessage(for: lastError, provider: provider))
            }
            throw MagicChapterError.noChaptersGenerated
        }
        return chapters
    }

    /// The token budget one chunk of transcript may use on `provider`.
    static func chunkTokenBudget(for provider: MagicChapterProvider) async throws -> Int {
        let contextSize: Int
        switch provider {
        case .privateCloudCompute:
            guard #available(iOS 27, macOS 27, *) else {
                throw ProviderFailure(underlying: MagicChapterError.unavailable("Apple's cloud model needs iOS 27 or macOS 27."))
            }
            do {
                crashGuard.beginCall()
                defer { crashGuard.endCall() }
                contextSize = try await CloudModel.shared.contextSize
            } catch {
                // If the model cannot even say how big its window is, it is
                // not going to answer a prompt either.
                throw ProviderFailure(underlying: error)
            }
        case .onDevice:
            if #available(iOS 26.4, macOS 26.4, *) {
                contextSize = SystemLanguageModel.default.contextSize
            } else {
                contextSize = 4096
            }
        }
        return MagicChapterBudget.chunkTokens(contextSize: contextSize, provider: provider)
    }

    /// Whether `error` means the model as a whole is unusable right now,
    /// which is what should move the job to the next model. Anything else is
    /// about one section and is skipped per chunk.
    private static func isProviderFailure(_ error: Error, on provider: MagicChapterProvider) -> Bool {
        if error is URLError { return true }
        if #available(iOS 27, macOS 27, *) {
            if error is PrivateCloudComputeLanguageModel.Error { return true }
            if let modelError = error as? LanguageModelError {
                switch modelError {
                case .timeout, .rateLimited:
                    return provider == .privateCloudCompute
                default:
                    return false
                }
            }
        }
        if let generationError = error as? LanguageModelSession.GenerationError {
            switch generationError {
            case .assetsUnavailable, .rateLimited, .concurrentRequests:
                return provider == .privateCloudCompute
            default:
                return false
            }
        }
        return false
    }

    // MARK: - One chunk

    // The `maximumCount` guides mirror `MagicChapterBudget.maximumChaptersPerChunk`:
    // the macro needs a literal, so keep the two in step.

    @Generable(description: "Chapter markers for one section of a podcast transcript")
    struct ChapterSuggestions {
        @Guide(description: "Chapters in order of appearance. Empty when the conversation never changes topic in this section.", .maximumCount(4))
        var chapters: [ChapterSuggestion]
    }

    @Generable(description: "Chapter markers for one long section of a podcast transcript")
    struct LongSectionChapterSuggestions {
        @Guide(description: "Chapters in order of appearance. Empty when the conversation never changes topic in this section.", .maximumCount(12))
        var chapters: [ChapterSuggestion]
    }

    @Generable
    struct ChapterSuggestion {
        @Guide(description: "The timestamp where the chapter begins, copied exactly from one of the [time] markers in the transcript")
        var timestamp: String

        @Guide(description: "A short, specific chapter title of at most six words, without quotes or a timestamp")
        var title: String
    }

    private static let instructions = """
        You are helping a podcaster add chapter markers to an episode.
        You will be given one section of the transcript. Each line starts with a [time] marker.
        Propose a chapter only where the conversation moves to a genuinely new topic. \
        Chapters are usually five to fifteen minutes long, so a short section has zero, one or two chapters and a long one has a handful, never one per line.
        Every chapter's timestamp must be copied exactly from a [time] marker in this section.
        Titles are short and specific, like a table of contents entry, and never mention the time.
        """

    private static func makeSession(for provider: MagicChapterProvider) -> LanguageModelSession {
        switch provider {
        case .privateCloudCompute:
            if #available(iOS 27, macOS 27, *) {
                return LanguageModelSession(model: CloudModel.shared, instructions: instructions)
            }
            return LanguageModelSession(instructions: instructions)
        case .onDevice:
            return LanguageModelSession(instructions: instructions)
        }
    }

    private static func proposals(
        for chunk: TranscriptChunk,
        on provider: MagicChapterProvider,
        previous: ChapterProposal?,
        chunkIndex: Int,
        chunkCount: Int
    ) async throws -> [ChapterProposal] {
        let session = makeSession(for: provider)

        let minutes = Int(((chunk.endTime - chunk.startTime) / 60).rounded())
        var prompt = "Section \(chunkIndex + 1) of \(chunkCount), "
        prompt += "from \(TimeFormatter.string(from: chunk.startTime)) to \(TimeFormatter.string(from: chunk.endTime))"
        prompt += minutes > 0 ? " (about \(minutes) minutes).\n" : ".\n"
        if let previous {
            prompt += "The most recent chapter so far is \"\(previous.title)\" at \(previous.timestamp); do not repeat it.\n"
        } else if chunkIndex == 0 {
            prompt += "This is the start of the episode.\n"
        }
        prompt += "\nTranscript:\n\(chunk.text)"

        let options = GenerationOptions(temperature: 0.4)
        switch provider {
        case .privateCloudCompute:
            crashGuard.beginCall()
            defer { crashGuard.endCall() }
            let response = try await session.respond(to: prompt, generating: LongSectionChapterSuggestions.self, options: options)
            return response.content.chapters.map { ChapterProposal(timestamp: $0.timestamp, title: $0.title) }
        case .onDevice:
            let response = try await session.respond(to: prompt, generating: ChapterSuggestions.self, options: options)
            return response.content.chapters.map { ChapterProposal(timestamp: $0.timestamp, title: $0.title) }
        }
    }

    // MARK: - Messages

    private static func quotaMessage(resetDate: Date?) -> String {
        if let resetDate {
            let when = resetDate.formatted(date: .omitted, time: .shortened)
            return "Today's allowance for Apple's cloud model is used up. It resets at \(when)."
        }
        return "Today's allowance for Apple's cloud model is used up. Try again later."
    }

    private static func friendlyMessage(for error: Error, provider: MagicChapterProvider) -> String {
        let model = provider.displayName.prefix(1).uppercased() + provider.displayName.dropFirst()

        if #available(iOS 27, macOS 27, *) {
            if let cloudError = error as? PrivateCloudComputeLanguageModel.Error {
                switch cloudError {
                case .networkFailure:
                    return "Apple's cloud model could not be reached. Check your connection and try again."
                case .quotaLimitReached(let details):
                    return quotaMessage(resetDate: details.resetDate)
                case .serviceUnavailable:
                    return "Apple's cloud model is not available right now. Try again later."
                @unknown default:
                    return "Apple's cloud model is not available right now. Try again later."
                }
            }
            if let modelError = error as? LanguageModelError {
                switch modelError {
                case .guardrailViolation, .refusal:
                    return "\(model) declined to process part of this transcript."
                case .contextSizeExceeded:
                    return "A section of the transcript was too long for \(provider.displayName)."
                case .unsupportedLanguageOrLocale:
                    return "\(model) does not support this transcript's language."
                case .rateLimited:
                    return "\(model) is busy. Try again in a moment."
                case .timeout:
                    return "\(model) took too long to answer. Try again."
                default:
                    break
                }
            }
        }
        if error is URLError {
            return "Apple's cloud model could not be reached. Check your connection and try again."
        }
        if let generationError = error as? LanguageModelSession.GenerationError {
            switch generationError {
            case .guardrailViolation:
                return "\(model) declined to process part of this transcript."
            case .exceededContextWindowSize:
                return "A section of the transcript was too long for \(provider.displayName)."
            case .unsupportedLanguageOrLocale:
                return "\(model) does not support this transcript's language."
            case .assetsUnavailable:
                return "\(model) is not ready yet. Try again in a few minutes."
            case .rateLimited:
                return "\(model) is busy. Try again in a moment."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
