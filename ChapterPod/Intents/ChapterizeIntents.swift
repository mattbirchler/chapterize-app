//
//  ChapterizeIntents.swift
//  ChapterPod
//
//  The actions Siri, Shortcuts and Spotlight can drive. Every intent reaches
//  the live app state through AppDependencyManager (registered in
//  ChapterPodApp.init), so they operate on the same documents the editor
//  shows. Nothing here needs the app to be in front except the two Open
//  intents, which exist precisely to bring a thing on screen.
//

import AppIntents
import Foundation

enum ChapterizeIntentError: LocalizedError, CustomLocalizedStringResourceConvertible {
    case noEpisode
    case episodeNotFound
    case invalidTime(String)
    case noTranscript
    case transcriptionFailed(String)
    case magicChaptersFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noEpisode:
            return "There is no episode open in Chapterize."
        case .episodeNotFound:
            return "That episode is no longer open in Chapterize."
        case .invalidTime(let text):
            return "\"\(text)\" is not a time. Use MM:SS or H:MM:SS."
        case .noTranscript:
            return "This episode has no transcript yet. Generate or import one first."
        case .transcriptionFailed(let message):
            return "Transcription failed: \(message)"
        case .magicChaptersFailed(let message):
            return "Magic Chapters failed: \(message)"
        }
    }

    var errorDescription: String? { String(localized: localizedStringResource) }
}

/// Shared parameter resolution: a missing episode parameter means "the one
/// on screen", which is what a voice command almost always wants.
@MainActor
private func resolveDocument(_ entity: EpisodeEntity?, in appState: AppState) throws -> DocumentState {
    if let entity {
        guard let id = entity.documentID,
              let document = appState.documents.first(where: { $0.id == id }),
              document.episode != nil else {
            throw ChapterizeIntentError.episodeNotFound
        }
        return document
    }
    guard let document = appState.selectedDocument, document.episode != nil else {
        throw ChapterizeIntentError.noEpisode
    }
    return document
}

// MARK: - Open

struct OpenEpisodeIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Episode"
    static let description = IntentDescription("Opens an episode in the Chapterize editor.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Episode", requestValueDialog: "Which episode?")
    var target: EpisodeEntity

    @Dependency private var appState: AppState

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = target.documentID,
              appState.documents.contains(where: { $0.id == id }) else {
            throw ChapterizeIntentError.episodeNotFound
        }
        AppModeSwitcher.switchTo(.studio)
        appState.selectDocument(id: id)
        appState.pendingEpisodeSelection = id
        return .result()
    }
}

struct OpenShowIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Show"
    static let description = IntentDescription("Opens a show in the Chapterize dashboard.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Show", requestValueDialog: "Which show?")
    var target: ShowEntity

    @Dependency private var appState: AppState

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = target.showID, appState.showStore.show(id: id) != nil else {
            throw ChapterizeIntentError.episodeNotFound
        }
        AppModeSwitcher.switchTo(.dashboard)
        appState.pendingShowSelection = id
        return .result()
    }
}

// MARK: - Chapters

struct AddChapterIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Chapter"
    static let description = IntentDescription(
        "Adds a chapter to an episode. With no time, the chapter goes at the playhead, the same as Command+M.",
        categoryName: "Chapters"
    )
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    @Parameter(title: "Title", requestValueDialog: "What should the chapter be called?")
    var chapterTitle: String

    @Parameter(title: "Time", description: "MM:SS or H:MM:SS. Leave empty to use the playhead.")
    var time: String?

    @Parameter(title: "Episode", description: "Leave empty for the episode that is open.")
    var episode: EpisodeEntity?

    @Dependency private var appState: AppState
    @Dependency private var audioPlayer: AudioPlayerService

    static var parameterSummary: some ParameterSummary {
        Summary("Add chapter \(\.$chapterTitle) at \(\.$time)") {
            \.$episode
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ChapterEntity> & ProvidesDialog {
        let document = try resolveDocument(episode, in: appState)
        let startTime = try IntentTimeResolver.startTime(
            from: time,
            playhead: audioPlayer.source == .document(document.id) ? audioPlayer.currentTime : nil,
            chapterOffset: UserDefaults.standard.integer(forKey: "chapterOffset")
        )
        let trimmedTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        document.addChapter(startTime: startTime, title: trimmedTitle)

        guard let entity = EpisodeEntity(document: document),
              let chapter = document.episode?.chapters.last(where: { $0.startTime == startTime && $0.title == trimmedTitle })
        else { throw ChapterizeIntentError.noEpisode }

        let value = ChapterEntity(chapter: chapter, episode: entity)
        return .result(
            value: value,
            dialog: "Added \"\(trimmedTitle)\" at \(value.formattedStartTime)."
        )
    }
}

struct GetChaptersIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Chapters"
    static let description = IntentDescription(
        "Returns an episode's chapters as structured items with titles, start times and links.",
        categoryName: "Chapters"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Episode", description: "Leave empty for the episode that is open.")
    var episode: EpisodeEntity?

    @Dependency private var appState: AppState

    static var parameterSummary: some ParameterSummary {
        Summary("Get chapters from \(\.$episode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ChapterEntity]> {
        let document = try resolveDocument(episode, in: appState)
        guard let entity = EpisodeEntity(document: document) else {
            throw ChapterizeIntentError.noEpisode
        }
        let chapters = (document.episode?.chapters ?? []).map { ChapterEntity(chapter: $0, episode: entity) }
        return .result(value: chapters)
    }
}

struct GetChaptersAsTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Chapters as Text"
    static let description = IntentDescription(
        "Returns an episode's chapters as one line per chapter in TIME - Title form, ready for show notes.",
        categoryName: "Chapters"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Episode", description: "Leave empty for the episode that is open.")
    var episode: EpisodeEntity?

    @Dependency private var appState: AppState

    static var parameterSummary: some ParameterSummary {
        Summary("Get chapters as text from \(\.$episode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let document = try resolveDocument(episode, in: appState)
        let text = ChapterTextFormatter.text(for: document.episode?.chapters ?? [])
        return .result(value: text)
    }
}

// MARK: - Transcript

/// Runs the on-device transcriber and waits for it, so a Shortcut can chain
/// "transcribe, then get chapters". On iOS 27 and macOS 27 this is a
/// LongRunningIntent, which lifts the 30 second budget and shows the
/// transcription's progress as a Live Activity for free.
@available(iOS 27, macOS 27, *)
struct TranscribeEpisodeIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Transcribe Episode"
    static let description = IntentDescription(
        "Generates a transcript for an episode on device. Long episodes take a few minutes.",
        categoryName: "Transcript"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Episode", description: "Leave empty for the episode that is open.")
    var episode: EpisodeEntity?

    @Dependency private var appState: AppState

    static var parameterSummary: some ParameterSummary {
        Summary("Transcribe \(\.$episode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<EpisodeEntity> & ProvidesDialog {
        let document = try resolveDocument(episode, in: appState)

        progress.totalUnitCount = 100
        document.startBackgroundTranscription()

        try await performBackgroundTask(operation: {
            try await IntentProgressWaiter.waitForTranscription(on: document, reportingTo: progress)
        }, onCancel: { _ in
            Task { @MainActor in document.cancelTranscription() }
        })

        guard let entity = EpisodeEntity(document: document) else {
            throw ChapterizeIntentError.noEpisode
        }
        let segmentCount = document.generatedSubtitles.count
        return .result(
            value: entity,
            dialog: "Transcribed \"\(entity.title)\" into \(segmentCount) segments."
        )
    }
}

// MARK: - Magic Chapters

/// Runs Magic Chapters (Apple's cloud model, or the on-device model when
/// the cloud one cannot run) and waits for it. The chapter
/// list is replaced outright, the same as the toolbar button after its
/// confirmation, so a Shortcut author should treat this as destructive.
@available(iOS 27, macOS 27, *)
struct GenerateMagicChaptersIntent: LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Generate Magic Chapters"
    static let description = IntentDescription(
        "Builds a chapter list from the episode's transcript with on-device intelligence, replacing the current chapters.",
        categoryName: "Chapters"
    )
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Episode", description: "Leave empty for the episode that is open.")
    var episode: EpisodeEntity?

    @Dependency private var appState: AppState

    static var parameterSummary: some ParameterSummary {
        Summary("Generate Magic Chapters for \(\.$episode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ChapterEntity]> & ProvidesDialog {
        let document = try resolveDocument(episode, in: appState)
        guard !document.generatedSubtitles.isEmpty else {
            throw ChapterizeIntentError.noTranscript
        }
        if let reason = MagicChapterService.unavailableReason {
            throw ChapterizeIntentError.magicChaptersFailed(reason)
        }

        progress.totalUnitCount = 100
        document.generateMagicChapters()

        try await performBackgroundTask(operation: {
            try await IntentProgressWaiter.waitForMagicChapters(on: document, reportingTo: progress)
        }, onCancel: { _ in
            Task { @MainActor in document.cancelMagicChapters() }
        })

        guard let entity = EpisodeEntity(document: document) else {
            throw ChapterizeIntentError.noEpisode
        }
        let chapters = (document.episode?.chapters ?? []).map { ChapterEntity(chapter: $0, episode: entity) }
        return .result(
            value: chapters,
            dialog: "Added \(chapters.count) chapters to \"\(entity.title)\"."
        )
    }
}

/// Polls the published transcription state instead of subscribing, because
/// the intent has to keep `progress` moving anyway and a half-second tick is
/// plenty for a job measured in minutes.
enum IntentProgressWaiter {
    static func waitForTranscription(on document: DocumentState, reportingTo progress: Progress) async throws {
        while true {
            try Task.checkCancellation()
            let (state, fraction) = await MainActor.run {
                (document.transcriptionState, document.transcriptionProgress)
            }
            switch state {
            case .transcribing:
                progress.completedUnitCount = Int64(max(0, min(100, fraction * 100)))
            case .completed:
                progress.completedUnitCount = 100
                return
            case .idle:
                // Cancelled from the app while we waited.
                throw CancellationError()
            case .failed(let message):
                throw ChapterizeIntentError.transcriptionFailed(message)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    static func waitForMagicChapters(on document: DocumentState, reportingTo progress: Progress) async throws {
        while true {
            try Task.checkCancellation()
            let (state, fraction) = await MainActor.run {
                (document.magicChaptersState, document.magicChaptersProgress)
            }
            switch state {
            case .generating:
                progress.completedUnitCount = Int64(max(0, min(100, fraction * 100)))
            case .completed:
                progress.completedUnitCount = 100
                return
            case .idle:
                // Either cancelled from the app, or already finished and
                // reset: a completed run reports progress 1 before it resets.
                if fraction >= 1 { return }
                throw CancellationError()
            case .failed(let message):
                throw ChapterizeIntentError.magicChaptersFailed(message)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}

// MARK: - Helpers

/// Pure time resolution for AddChapterIntent, kept separate so it is testable.
enum IntentTimeResolver {
    /// - Parameters:
    ///   - text: the user's time string, nil or blank for "use the playhead".
    ///   - playhead: the player position when it holds this document, nil otherwise.
    ///   - chapterOffset: the reaction-time compensation from Settings (0-3s),
    ///     applied only to the playhead, never to a typed time.
    static func startTime(from text: String?, playhead: TimeInterval?, chapterOffset: Int) throws -> TimeInterval {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return max(0, (playhead ?? 0) - Double(max(0, chapterOffset)))
        }
        guard let parsed = TimeFormatter.timeInterval(from: trimmed) else {
            throw ChapterizeIntentError.invalidTime(trimmed)
        }
        return parsed
    }
}

/// The same `TIME - Title` lines "Copy Chapters as Text" puts on the pasteboard.
enum ChapterTextFormatter {
    static func text(for chapters: [Chapter]) -> String {
        chapters
            .sortedByStartTime()
            .map { "\(TimeFormatter.string(from: $0.startTime)) - \($0.title)" }
            .joined(separator: "\n")
    }
}

/// Intents flip modes by writing the same UserDefaults key `@AppStorage("appMode")`
/// reads, so every view that watches it follows along.
@MainActor
enum AppModeSwitcher {
    static func switchTo(_ mode: AppMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: "appMode")
    }
}
