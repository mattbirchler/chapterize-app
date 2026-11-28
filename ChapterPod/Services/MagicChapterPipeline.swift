//
//  MagicChapterPipeline.swift
//  ChapterPod
//
//  The model-free half of Magic Chapters: which of Apple's models a run may
//  use, how a transcript is cut into pieces small enough for that model's
//  context window, and how the per-piece suggestions come back together as
//  one chapter list. Nothing here
//  imports FoundationModels, so all of it is unit-testable on any machine.
//

import Foundation

/// One section of transcript sized to fit a single model call.
struct TranscriptChunk: Equatable {
    /// Start of the first line in the chunk.
    let startTime: TimeInterval
    /// End of the last line in the chunk.
    let endTime: TimeInterval
    /// `[MM:SS] text` lines, one per block of speech.
    let text: String
}

enum TranscriptChunker {
    /// Rough English tokens-per-character for Apple's models. Apple
    /// documents 3 to 4 characters per token; 3 is the conservative end so a
    /// chunk never overruns the window it was sized for.
    static let charactersPerToken = 3

    /// Subtitle segments are often a few words each. Folding them into
    /// blocks of about this length keeps the timestamp overhead down without
    /// losing the resolution a chapter boundary needs.
    static let blockLength: TimeInterval = 30

    /// Groups subtitles into `[time] text` blocks, then packs blocks into
    /// chunks whose text stays under `tokenBudget` tokens. Blocks never split,
    /// so every chunk starts on a spoken boundary.
    static func chunks(from subtitles: [Subtitle], tokenBudget: Int) -> [TranscriptChunk] {
        let blocks = blocks(from: subtitles)
        guard !blocks.isEmpty else { return [] }

        let characterBudget = max(1, tokenBudget) * charactersPerToken
        var chunks: [TranscriptChunk] = []
        var current: [Block] = []
        var currentLength = 0

        for block in blocks {
            let line = block.line
            if !current.isEmpty, currentLength + line.count + 1 > characterBudget {
                chunks.append(makeChunk(current))
                current = []
                currentLength = 0
            }
            current.append(block)
            currentLength += line.count + 1
        }
        if !current.isEmpty {
            chunks.append(makeChunk(current))
        }
        return chunks
    }

    struct Block: Equatable {
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String

        var line: String { "[\(TimeFormatter.string(from: startTime))] \(text)" }
    }

    static func blocks(from subtitles: [Subtitle]) -> [Block] {
        let sorted = subtitles
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startTime < $1.startTime }
        guard !sorted.isEmpty else { return [] }

        var blocks: [Block] = []
        var start = sorted[0].startTime
        var end = sorted[0].endTime
        var words: [String] = []

        for subtitle in sorted {
            let text = subtitle.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty, subtitle.startTime - start >= blockLength {
                blocks.append(Block(startTime: start, endTime: end, text: words.joined(separator: " ")))
                words = []
                start = subtitle.startTime
            }
            words.append(text)
            end = max(end, subtitle.endTime)
        }
        if !words.isEmpty {
            blocks.append(Block(startTime: start, endTime: end, text: words.joined(separator: " ")))
        }
        return blocks
    }

    private static func makeChunk(_ blocks: [Block]) -> TranscriptChunk {
        TranscriptChunk(
            startTime: blocks.first?.startTime ?? 0,
            endTime: blocks.last?.endTime ?? 0,
            text: blocks.map(\.line).joined(separator: "\n")
        )
    }
}

/// What the model proposes for one chunk, before validation.
struct ChapterProposal: Equatable {
    var timestamp: String
    var title: String
}

enum ChapterProposalMerger {
    /// Two chapters closer than this collapse into the first. Podcast chapters
    /// a minute apart read as noise, and the per-chunk model has no memory of
    /// what its neighbour just proposed.
    static let minimumGap: TimeInterval = 120

    /// How far outside its chunk a proposal may land before it is treated as
    /// a hallucinated timestamp and dropped.
    static let chunkTolerance: TimeInterval = 5

    /// Chapters must cover the episode from the top. If the first real
    /// chapter starts later than this, an intro chapter is added at 0:00.
    static let introThreshold: TimeInterval = 20

    static let maximumTitleLength = 80

    /// Validates every proposal against the chunk it came from, then merges
    /// all chunks into one sorted, de-duplicated chapter list.
    static func merge(_ proposals: [(chunk: TranscriptChunk, proposals: [ChapterProposal])], duration: TimeInterval) -> [Chapter] {
        var candidates: [(time: TimeInterval, title: String)] = []

        for (chunk, chunkProposals) in proposals {
            for proposal in chunkProposals {
                guard let time = TimeFormatter.timeInterval(from: proposal.timestamp.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                guard time >= chunk.startTime - chunkTolerance, time <= chunk.endTime + chunkTolerance else { continue }
                if duration > 0, time > duration { continue }
                guard let title = cleanTitle(proposal.title) else { continue }
                candidates.append((max(0, time), title))
            }
        }

        candidates.sort { $0.time < $1.time }

        var chapters: [Chapter] = []
        for candidate in candidates {
            if let last = chapters.last, candidate.time - last.startTime < minimumGap {
                continue
            }
            chapters.append(Chapter(startTime: candidate.time, title: candidate.title))
        }

        if let first = chapters.first, first.startTime > introThreshold {
            chapters.insert(Chapter(startTime: 0, title: "Introduction"), at: 0)
        } else if let first = chapters.first, first.startTime > 0, first.startTime <= introThreshold {
            // Close enough to the top that it is the intro: snap it there so
            // the first chapter covers the first seconds too.
            chapters[0] = Chapter(id: first.id, startTime: 0, title: first.title)
        }

        return chapters
    }

    static func cleanTitle(_ raw: String) -> String? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Models like to quote titles, and to hand back the timestamp again.
        while let first = title.first, "\"'“”‘’".contains(first) { title.removeFirst() }
        while let last = title.last, "\"'“”‘’.".contains(last) { title.removeLast() }
        if let range = title.range(of: #"^\[?\d{1,2}:\d{2}(:\d{2})?\]?\s*[-:–]?\s*"#, options: .regularExpression) {
            title.removeSubrange(range)
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if title.count > maximumTitleLength {
            title = String(title.prefix(maximumTitleLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }
}

// MARK: - Providers

/// Which Apple model a Magic Chapters run uses. The raw value is a stable
/// identifier for logging.
enum MagicChapterProvider: String, CaseIterable, Sendable {
    /// Apple's larger server model on Private Cloud Compute (iOS 27, macOS 27).
    case privateCloudCompute = "apple_private_cloud_compute"
    /// The on-device Apple Intelligence model (iOS 26, macOS 26).
    case onDevice = "apple_on_device"

    /// How the model is named in messages to the user.
    var displayName: String {
        switch self {
        case .privateCloudCompute: return "Apple's cloud model"
        case .onDevice: return "the on-device model"
        }
    }
}

/// Decides which providers a run may use and in what order, from plain
/// availability facts so the policy is testable without either model.
enum MagicChapterProviderChain {
    struct Availability: Equatable {
        /// Private Cloud Compute reports itself available on this device.
        var cloudAvailable: Bool
        /// The app is signed with the Private Cloud Compute entitlement. The
        /// framework reports the model available without it and then traps
        /// on the first request, so this is checked before anything else.
        var cloudEntitled: Bool
        /// A previous launch died with a cloud call in flight
        /// (`CloudModelCrashGuard`), so the cloud model sits out this build.
        var cloudSuspended: Bool
        /// The daily Private Cloud Compute allowance is used up.
        var cloudQuotaReached: Bool
        /// The on-device model is available.
        var onDeviceAvailable: Bool
    }

    /// Providers to try, first choice first. Empty means the feature should
    /// not be offered at all.
    static func providers(for availability: Availability) -> [MagicChapterProvider] {
        var chain: [MagicChapterProvider] = []
        if availability.cloudAvailable, availability.cloudEntitled, !availability.cloudSuspended, !availability.cloudQuotaReached {
            chain.append(.privateCloudCompute)
        }
        if availability.onDeviceAvailable {
            chain.append(.onDevice)
        }
        return chain
    }
}

/// How much transcript one model call may carry, per provider.
enum MagicChapterBudget {
    /// Tokens held back from every chunk for instructions, the output schema
    /// and the answer itself. The cloud model answers with more chapters per
    /// section, so it needs more room.
    static func reservedTokens(for provider: MagicChapterProvider) -> Int {
        switch provider {
        case .privateCloudCompute: return 1500
        case .onDevice: return 700
        }
    }

    /// Never ask for more than this per call even on a roomy model. On
    /// device, shorter sections give sharper boundaries and a smoother
    /// progress bar; in the cloud a section can cover most of an hour so the
    /// model sees whole conversations, not fragments of them.
    static func maximumChunkTokens(for provider: MagicChapterProvider) -> Int {
        switch provider {
        case .privateCloudCompute: return 12_000
        case .onDevice: return 3000
        }
    }

    /// The floor keeps a tiny or misreported context size from producing
    /// one block per chunk.
    static let minimumChunkTokens = 500

    /// Upper bound on chapters the model may propose for one chunk, sized so
    /// a full chunk can still have a chapter every few minutes.
    static func maximumChaptersPerChunk(for provider: MagicChapterProvider) -> Int {
        switch provider {
        case .privateCloudCompute: return 12
        case .onDevice: return 4
        }
    }

    /// The token budget one chunk of transcript may use on `provider` given
    /// the model's reported `contextSize`.
    static func chunkTokens(contextSize: Int, provider: MagicChapterProvider) -> Int {
        let usable = contextSize - reservedTokens(for: provider)
        return max(minimumChunkTokens, min(maximumChunkTokens(for: provider), usable))
    }
}

/// Remembers whether a Private Cloud Compute call was in flight when the
/// process last died. The framework traps rather than throws when the
/// entitlement it checks at request time turns out to be missing, and Swift
/// cannot catch a trap, so the fallback for that case has to happen on the
/// next launch: a marker is set before every cloud call and cleared after
/// it, and a marker still present at launch means the last call never
/// returned. The cloud model then sits out every run for as long as the app
/// build and OS version stay the same; a new build of either gets a fresh try.
struct CloudModelCrashGuard {
    static let inFlightKey = "magicChaptersCloudCallInFlight"
    static let suspendedKey = "magicChaptersCloudSuspendedIn"

    let defaults: UserDefaults
    /// App build plus OS version, the scope of a suspension.
    let environment: String

    /// Call once per launch before any cloud call. Returns true when this
    /// launch found a stale marker and suspended the cloud model.
    @discardableResult
    func noteLaunch() -> Bool {
        let stale = defaults.string(forKey: Self.inFlightKey)
        defaults.removeObject(forKey: Self.inFlightKey)
        guard let stale, stale == environment else { return false }
        defaults.set(environment, forKey: Self.suspendedKey)
        return true
    }

    var isSuspended: Bool {
        defaults.string(forKey: Self.suspendedKey) == environment
    }

    /// Marks a cloud call as in flight. Flushed straight away: the whole
    /// point is to survive the process dying on the very next instruction.
    func beginCall() {
        defaults.set(environment, forKey: Self.inFlightKey)
        defaults.synchronize()
    }

    /// Clears the marker: the call returned, threw, or the app is quitting
    /// normally with one still running.
    func endCall() {
        defaults.removeObject(forKey: Self.inFlightKey)
    }
}
