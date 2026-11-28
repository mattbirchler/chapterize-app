//
//  ScreenshotDemo.swift
//  ChapterPod
//
//  Debug-only demo mode used by the App Store screenshot pipeline
//  (fastlane screenshots). Launch with:
//    -ScreenshotDemo 1 -ScreenshotScreen <screen> [-ScreenshotAppearance dark]
//  Screens: chapters, transcript, magic, enhance, shows, export, import.
//  On macOS, add -ScreenshotOutput name.png to have the app render its own
//  window to a PNG and terminate.
//
//  In Release builds everything here compiles to inert stubs, and the
//  bundled demo resources are excluded via EXCLUDED_SOURCE_FILE_NAMES.
//

import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import ScreenCaptureKit
#endif

enum ScreenshotDemo {

    #if DEBUG
    static let isActive = UserDefaults.standard.bool(forKey: "ScreenshotDemo")
    #else
    static let isActive = false
    #endif

    /// Which screen the capture script wants.
    static var screen: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "ScreenshotScreen")
    }

    static var initialViewMode: EditorViewMode? {
        screen == "transcript" ? .transcript : nil
    }

    static var shouldShowTextImporter: Bool {
        screen == "import"
    }

    static var shouldShowExportSummary: Bool {
        screen == "export"
    }

    /// The Shows directory the ShowStore should read. Nil outside demo mode,
    /// so the real library is untouched.
    static var showsDirectory: URL? {
        guard isActive else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ChapterPod")
            .appendingPathComponent("Shows-Screenshots")
    }

    /// Sample text shown in the import sheet instead of reading the clipboard
    /// (programmatic clipboard reads trigger a paste permission alert on iOS):
    /// the first demo episode's chapters, as `TIME - Title` lines.
    static var sampleImportText: String {
        #if DEBUG
        guard let document = DemoLibrary.shared?.documents.first else { return "" }
        return document.chapters
            .map { "\(TimeFormatter.string(from: $0.start)) - \($0.title)" }
            .joined(separator: "\n")
        #else
        return ""
        #endif
    }

    #if !DEBUG
    @MainActor static func seedIfNeeded() {}
    @MainActor static func applyFakeActivity(to document: DocumentState) {}
    #if os(macOS)
    @MainActor static func prepareWindowAndCaptureIfNeeded() {}
    #endif
    #endif

    #if DEBUG


    // MARK: - Session Seeding

    /// Mirrors the legacy v1 session format, which DocumentSessionStore still
    /// reads transparently (chapter image bytes ride inline on each Chapter).
    private struct SessionData: Codable {
        let originalFileName: String
        let chapters: [Chapter]
        let hasUnsavedChanges: Bool
        var playbackPosition: TimeInterval = 0
        var showName: String?
        var artworkBase64: String?
        var showID: UUID?
        var episodeTitle: String?
    }

    /// `ChapterPod/ScreenshotDemo/DemoLibrary.json`, written by
    /// `scripts/make_demo_library.py` from the public feeds of Comfort Zone
    /// and A Better Computer: real episodes, chapters, chapter art, links,
    /// ratings, and an on-device transcript of the first episode's opening.
    private struct DemoLibrary: Decodable {
        struct DemoShow: Decodable {
            let key, podcastId, title, artistName, feedURL, artwork, artworkURL: String
            let description, genre, applePodcastsURL: String
            let ratingAverage: Double?
            let ratingCount: Int?
            let episodes: [DemoFeedEpisode]
        }
        struct DemoFeedEpisode: Decodable {
            let guid: String?
            let trackId: Int
            let title, description, rssDescription, releaseDate, episodeURL: String
            let durationMillis: Int
        }
        struct DemoDocument: Decodable {
            let key, show, title, audio: String
            let duration: Double
            let chapters: [DemoChapter]
            let subtitles: [DemoLine]?
        }
        struct DemoChapter: Decodable {
            let start: Double
            let title: String
            let link: String?
            let image: String?
        }
        struct DemoLine: Decodable {
            let start, end: Double
            let text: String
        }
        let shows: [DemoShow]
        let documents: [DemoDocument]

        static let shared: DemoLibrary? = {
            guard let url = Bundle.main.url(forResource: "DemoLibrary", withExtension: "json"),
                  let data = try? Data(contentsOf: url) else {
                print("⚠️ [ScreenshotDemo] DemoLibrary.json missing from bundle")
                return nil
            }
            do {
                return try JSONDecoder().decode(DemoLibrary.self, from: data)
            } catch {
                print("⚠️ [ScreenshotDemo] DemoLibrary.json: \(error)")
                return nil
            }
        }()
    }

    private static func resource(_ name: String) -> URL? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return Bundle.main.url(forResource: base, withExtension: ext)
    }

    /// Stable ids, so a second capture lands on the same selection.
    private static func documentID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "D0C0FFEE-0000-4000-8000-%012d", index + 1))!
    }

    private static func showID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "5E0C0FFE-0000-4000-8000-%012d", index + 1))!
    }

    /// Wipes and repopulates the (screenshot-specific) working copy root with
    /// the demo library: the episodes being edited, plus the two shows.
    /// Called before AppState restores sessions.
    @MainActor static func seedIfNeeded() {
        guard isActive else { return }
        guard let library = DemoLibrary.shared else { return }

        let fm = FileManager.default
        let root = AppState.workingCopyRoot
        try? fm.removeItem(at: root)

        do {
            var artworkByShow: [String: Data] = [:]
            var showIDs: [String: UUID] = [:]
            var showNames: [String: String] = [:]
            for (index, show) in library.shows.enumerated() {
                guard let url = resource(show.artwork) else { continue }
                artworkByShow[show.key] = try Data(contentsOf: url)
                showIDs[show.key] = showID(index)
                showNames[show.key] = show.title
            }

            var tabOrder: [String] = []
            for (index, document) in library.documents.enumerated() {
                let id = documentID(index)
                let dir = root.appendingPathComponent(id.uuidString)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                guard let audio = resource(document.audio) else {
                    print("⚠️ [ScreenshotDemo] Missing \(document.audio)")
                    continue
                }
                try fm.copyItem(at: audio, to: dir.appendingPathComponent("current.mp3"))

                let chapters = document.chapters.map { chapter in
                    Chapter(startTime: chapter.start,
                            title: chapter.title,
                            imageData: chapter.image.flatMap(resource).flatMap { try? Data(contentsOf: $0) },
                            linkURL: chapter.link.flatMap(URL.init(string:)))
                }

                // The episode being edited is parked mid-episode, inside a
                // chapter with art, so the player and the chapter readout look
                // alive; early on the transcript screens so the opening lines
                // and a highlighted one are in view.
                let position: TimeInterval
                if index == 0 {
                    switch screen {
                    case "transcript": position = 43
                    case "magic": position = 120
                    default: position = 612
                    }
                } else {
                    position = 0
                }

                let session = SessionData(
                    originalFileName: document.title,
                    chapters: chapters,
                    hasUnsavedChanges: false,
                    playbackPosition: position,
                    showName: showNames[document.show],
                    artworkBase64: artworkByShow[document.show]?.base64EncodedString(),
                    showID: showIDs[document.show],
                    episodeTitle: document.title
                )
                try JSONEncoder().encode(session).write(to: dir.appendingPathComponent("session.json"))

                // Every screen gets the transcript: it fills the Mac and iPad
                // editors' second pane, which otherwise asks for one.
                if let lines = document.subtitles {
                    let subtitles = lines.map { Subtitle(startTime: $0.start, endTime: $0.end, text: $0.text) }
                    try JSONEncoder().encode(subtitles).write(to: dir.appendingPathComponent("subtitles.json"))
                }
                tabOrder.append(id.uuidString)
            }

            let tabs = TabState(tabOrder: tabOrder, selectedTabID: tabOrder.first)
            try JSONEncoder().encode(tabs).write(to: root.appendingPathComponent("tabs.json"))

            if let showsDir = showsDirectory {
                try? fm.removeItem(at: showsDir)
                try fm.createDirectory(at: showsDir, withIntermediateDirectories: true)
                let shows = library.shows.enumerated().map { index, show in
                    demoShow(show, id: showID(index), artwork: artworkByShow[show.key], order: index)
                }
                try JSONEncoder().encode(shows).write(to: showsDir.appendingPathComponent("shows.json"))
            }

            // Keep first-run UI out of the screenshots
            UserDefaults.standard.set(true, forKey: "hasSeenToolbarOnboarding")
            UserDefaults.standard.set(true, forKey: "hasSeenEnhanceAudioIntro")
            UserDefaults.standard.set(screen == "shows" ? AppMode.dashboard.rawValue : AppMode.studio.rawValue,
                                      forKey: "appMode")

            print("📸 [ScreenshotDemo] Seeded demo library (screen: \(screen ?? "default"))")
        } catch {
            print("⚠️ [ScreenshotDemo] Seeding failed: \(error)")
        }
    }

    /// The in-progress screens show a job part way through without running
    /// one: the state is set directly on the restored document.
    @MainActor static func applyFakeActivity(to document: DocumentState) {
        switch screen {
        #if os(macOS)
        case "enhance":
            document.isEnhancing = true
            document.enhancementStepLabel = AudioEnhancementStep.leveling.label
            document.enhancementProgress = 0.58
        #endif
        case "magic":
            document.magicChaptersState = .generating
            document.magicChaptersProgress = 0.64
        default:
            break
        }
    }

    // MARK: - Demo Content

    private static func demoShow(_ show: DemoLibrary.DemoShow, id: UUID, artwork: Data?, order: Int) -> Show {
        let dates = ISO8601DateFormatter()
        let episodes = show.episodes.map { episode in
            FeedEpisode(
                guid: episode.guid,
                trackId: episode.trackId,
                title: episode.title,
                episodeDescription: episode.description,
                rssDescription: episode.rssDescription,
                releaseDate: dates.date(from: episode.releaseDate),
                durationMillis: episode.durationMillis,
                artworkURL: show.artworkURL,
                episodeURL: episode.episodeURL
            )
        }
        let now = Date()
        var result = Show(
            podcastId: show.podcastId,
            title: show.title,
            artistName: show.artistName,
            feedURL: show.feedURL,
            artworkData: artwork,
            showDescription: show.description,
            genre: show.genre,
            applePodcastsURL: show.applePodcastsURL,
            lastRefreshed: Calendar.current.date(byAdding: .minute, value: -4, to: now),
            episodes: episodes
        )
        result.id = id
        result.artworkURL = show.artworkURL
        result.sortOrder = order
        // Stamped now so neither the feed nor the rating hits the network
        // during a capture.
        result.ratingAverage = show.ratingAverage
        result.ratingCount = show.ratingCount
        result.ratingFetchedAt = now
        return result
    }

    // MARK: - macOS Window Capture

    #if os(macOS)
    /// In demo mode on macOS: set the appearance, resize the window to a
    /// consistent size, wait for the UI to settle, capture the window (plus
    /// any attached sheet) to a PNG, and quit.
    ///
    /// -ScreenshotOutput is a file NAME, not a path: the app is sandboxed, so
    /// it writes into its own container (Application Support/ChapterPod/
    /// Screenshots/) and the capture script copies the file out.
    ///
    /// The window is 1440x900 points: at 2x that is exactly the 2880x1800 the
    /// Mac App Store wants, so the compose step only ever scales down.
    @MainActor static func prepareWindowAndCaptureIfNeeded() {
        guard isActive,
              let outputName = UserDefaults.standard.string(forKey: "ScreenshotOutput") else { return }

        let outputDir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ChapterPod")
            .appendingPathComponent("Screenshots")
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let outputURL = outputDir.appendingPathComponent(outputName)

        let dark = UserDefaults.standard.string(forKey: "ScreenshotAppearance") == "dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && !($0.contentViewController is NSTabViewController) }) else {
                print("⚠️ [ScreenshotDemo] No visible window to capture")
                NSApp.terminate(nil)
                return
            }
            // Launched from a script the app is not frontmost, and an inactive
            // window captures with grey traffic lights and a dimmed title.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.center()

            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                Task { @MainActor in
                    await captureWindow(window, to: outputURL)
                    // NSApp.terminate can hang while a sheet is attached
                    exit(0)
                }
            }
        }
    }

    /// Reads the window back from the window server rather than re-rendering
    /// its views: cacheDisplay drew sidebar materials, the glass player card
    /// and the show hero as flat black. An attached sheet is a child window
    /// and comes along in the same capture.
    @MainActor private static func captureWindow(_ window: NSWindow, to url: URL) async {
        do {
            let image = try await capture(window)
            let rep = NSBitmapImageRep(cgImage: image)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: url)
            print("📸 [ScreenshotDemo] Wrote \(url.path) (\(image.width)x\(image.height))")
        } catch {
            print("⚠️ [ScreenshotDemo] Capture failed: \(error)")
        }
    }

    /// One window, at backing resolution, without its shadow.
    private static func capture(_ window: NSWindow) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        let scale = await MainActor.run { window.backingScaleFactor }
        let size = await MainActor.run { window.frame.size }
        config.width = Int(size.width * scale)
        config.height = Int(size.height * scale)
        config.scalesToFit = false
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
    #endif

    #endif  // DEBUG
}
