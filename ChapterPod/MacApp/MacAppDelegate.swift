//
//  MacAppDelegate.swift
//  ChapterPod
//
//  The AppKit app: launch, single-instance guard, app-level menu actions.
//

#if os(macOS)
import AppKit

enum MacAppMain {
    /// NSApplication holds its delegate weakly.
    private static var delegate: MacAppDelegate?

    static func run() {
        let app = NSApplication.shared
        let delegate = MacAppDelegate()
        self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var pendingOpenURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenuBuilder.build()
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unit tests are hosted by the app. They build their own state, and a
        // real launch here would restore the user's library and start sync.
        guard !MacInterface.isRunningTests else { return }

        // Demo mode works in its own folder with sync off, so it can run
        // next to a real copy.
        if !ScreenshotDemo.isActive, let other = MacInterface.otherInstances.first {
            let alert = NSAlert()
            alert.messageText = "Chapterize is already open"
            alert.informativeText = "Two copies would edit the same library at once. Quit the other copy first, then open this one again."
            alert.addButton(withTitle: "Quit This Copy")
            NSApp.activate()
            alert.runModal()
            other.activate()
            NSApp.terminate(nil)
            return
        }

        let app = MacApp()
        MacApp.shared = app
        app.start()
        TextEditingKeyGuard.install()
        SoftwareUpdate.start()
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            app.importAudio(urls: urls)
        }
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let app = MacApp.shared {
            app.importAudio(urls: urls)
        } else {
            pendingOpenURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MacApp.shared?.showLibrary() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app = MacApp.shared else { return .terminateNow }
        // A title typed and not yet confirmed with Return is still an edit.
        app.commitPendingEdits()
        if let unfinished = app.unfinishedWorkDescription {
            let alert = NSAlert()
            alert.messageText = "Quit while work is in progress?"
            alert.informativeText = unfinished
            alert.addButton(withTitle: "Keep Working")
            alert.addButton(withTitle: "Quit Anyway")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        // One more turn of the run loop, so fields that save when they lose
        // the keyboard have handed their text over before the app goes.
        DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        MacApp.shared?.prepareForTermination()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: - App-level actions (end of the responder chain)

    @objc func openDocument(_ sender: Any?) {
        MacApp.shared?.presentOpenPanel()
    }

    @objc func showSettingsWindow(_ sender: Any?) {
        MacApp.shared?.showSettings()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        SoftwareUpdate.checkForUpdates()
    }

    @objc func showLibrary(_ sender: Any?) {
        MacApp.shared?.showLibrary()
    }

    @objc func showNextEpisode(_ sender: Any?) {
        MacApp.shared?.showAdjacentEpisode(1)
    }

    @objc func showPreviousEpisode(_ sender: Any?) {
        MacApp.shared?.showAdjacentEpisode(-1)
    }

    @objc func openHelp(_ sender: Any?) {
        if let url = URL(string: "https://birchtree.productions/apps/chapterpod/") { NSWorkspace.shared.open(url) }
    }

    @objc func switchToClassicInterface(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Switch to the classic interface?"
        alert.informativeText = "Chapterize will quit and reopen with the previous design. You can switch back from the Chapterize menu."
        alert.addButton(withTitle: "Switch and Relaunch")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        MacApp.shared?.prepareForTermination()
        MacInterface.switchTo(classic: true)
    }

    // Undo and Redo in windows other than the main one (Settings, sheets).
    @objc func undoEdit(_ sender: Any?) { NSApp.keyWindow?.firstResponder?.undoManager?.undo() }
    @objc func redoEdit(_ sender: Any?) { NSApp.keyWindow?.firstResponder?.undoManager?.redo() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undoEdit(_:)):
            let manager = NSApp.keyWindow?.firstResponder?.undoManager
            menuItem.title = manager?.undoMenuItemTitle ?? "Undo"
            return manager?.canUndo ?? false
        case #selector(redoEdit(_:)):
            let manager = NSApp.keyWindow?.firstResponder?.undoManager
            menuItem.title = manager?.redoMenuItemTitle ?? "Redo"
            return manager?.canRedo ?? false
        case #selector(openDocument(_:)), #selector(showSettingsWindow(_:)), #selector(showLibrary(_:)):
            return MacApp.shared != nil
        case #selector(checkForUpdates(_:)):
            return SoftwareUpdate.canCheckForUpdates
        case #selector(showNextEpisode(_:)), #selector(showPreviousEpisode(_:)):
            return (MacApp.shared?.libraryDocuments.count ?? 0) > 1
        default:
            return true
        }
    }
}
#endif
