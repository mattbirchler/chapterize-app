//
//  ChapterizeMain.swift
//  ChapterPod
//
//  Entry point. iOS always runs the SwiftUI app. The Mac runs the AppKit
//  interface in MacApp/ unless the user switched back to the classic one.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
enum ChapterizeMain {
    static func main() {
        #if os(macOS)
        MacInterface.waitForOtherInstancesToExit()
        if MacInterface.usesClassic {
            ChapterPodApp.main()
        } else {
            MacAppMain.run()
        }
        #else
        ChapterPodApp.main()
        #endif
    }
}

#if os(macOS)
/// Which Mac interface launches. Stored so the choice survives relaunch.
enum MacInterface {
    static let classicKey = "useClassicMacInterface"

    static var usesClassic: Bool {
        UserDefaults.standard.bool(forKey: classicKey)
    }

    static var isRunningTests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }

    /// Other running copies of this app (the same bundle id, any path).
    static var otherInstances: [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// A relaunch (switching interfaces) starts this process while the old
    /// one is still quitting. Both read and write the same library, so give
    /// the old one a few seconds to finish before starting.
    static func waitForOtherInstancesToExit(timeout: TimeInterval = 4) {
        guard !isRunningTests, !ScreenshotDemo.isActive else { return }
        let deadline = Date().addingTimeInterval(timeout)
        while !otherInstances.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Saves the choice and relaunches into it. The new process waits for
    /// this one to exit (see `MacAppDelegate.waitForOtherInstances`).
    static func switchTo(classic: Bool) {
        UserDefaults.standard.set(classic, forKey: classicKey)
        UserDefaults.standard.synchronize()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
#endif
