//
//  SoftwareUpdate.swift
//  ChapterPod
//
//  Updates for the copy of Chapterize downloaded from GitHub. The Mac App
//  Store updates its own copy and does not allow an updater inside the app,
//  so Sparkle is linked only into the ChapterizeDirect target, which sets
//  DIRECT_DISTRIBUTION. Everything else calls this facade, which does nothing
//  in the App Store build.
//

#if os(macOS)
import AppKit
#if DIRECT_DISTRIBUTION
import Sparkle
#endif

enum SoftwareUpdate {
    #if DIRECT_DISTRIBUTION
    static let isSupported = true

    /// Created on first use. Tests and screenshot runs never start it, so
    /// they make no network requests and show no update window.
    private static let controller = SPUStandardUpdaterController(
        startingUpdater: !MacInterface.isRunningTests && !ScreenshotDemo.isActive,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    /// Starts the scheduled background check. Call once at launch.
    static func start() {
        _ = controller
    }

    static func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    static var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    static var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
    #else
    static let isSupported = false
    static func start() {}
    static func checkForUpdates() {}
    static var canCheckForUpdates: Bool { false }
    static var automaticallyChecksForUpdates: Bool {
        get { false }
        set {}
    }
    #endif
}
#endif
