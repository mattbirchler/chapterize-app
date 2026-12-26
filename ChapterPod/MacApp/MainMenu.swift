//
//  MainMenu.swift
//  ChapterPod
//
//  The menu bar. Every item targets the first responder, so it reaches
//  whichever episode window is in front and is enabled by that window's
//  validateMenuItem. Every editing feature is here, not only in the toolbar.
//

#if os(macOS)
import AppKit
import Combine

enum MainMenuBuilder {
    private static var birchcastItems: [NSMenuItem] = []
    private static var birchcastObserver: AnyCancellable?

    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(chapterMenu()))
        main.addItem(submenu(transcriptMenu()))
        main.addItem(submenu(audioMenu()))
        main.addItem(submenu(playbackMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "Help")
        help.addItem(item("Chapterize Help", #selector(MacAppDelegate.openHelp(_:)), "?"))
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        item.tag = tag
        return item
    }

    private static func arrow(_ scalar: Int) -> String { String(Character(UnicodeScalar(scalar)!)) }
    private static var leftArrow: String { arrow(NSLeftArrowFunctionKey) }
    private static var rightArrow: String { arrow(NSRightArrowFunctionKey) }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Chapterize")
        menu.addItem(item("About Chapterize", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        // Only the copy downloaded from GitHub updates itself.
        if SoftwareUpdate.isSupported {
            menu.addItem(item("Check for Updates\u{2026}", #selector(MacAppDelegate.checkForUpdates(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(item("Settings\u{2026}", #selector(MacAppDelegate.showSettingsWindow(_:)), ","))
        menu.addItem(item("Switch to the Classic Interface\u{2026}", #selector(MacAppDelegate.switchToClassicInterface(_:))))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("Hide Chapterize", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit Chapterize", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Open Audio File\u{2026}", #selector(MacAppDelegate.openDocument(_:)), "o"))
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(item("Export MP3\u{2026}", #selector(EpisodeViewController.exportMP3(_:)), "e"))
        // Only once a Birchcast account is connected in Settings.
        let send = item("Send to Birchcast\u{2026}", #selector(EpisodeViewController.sendToBirchcast(_:)), "e", [.command, .shift])
        let openDraft = item("Open Draft in Birchcast", #selector(EpisodeViewController.openBirchcastDraft(_:)))
        menu.addItem(send)
        menu.addItem(openDraft)
        birchcastItems = [send, openDraft]
        birchcastObserver = BirchcastAccount.shared.$connection
            .map { $0 == nil }
            .removeDuplicates()
            .sink { hidden in birchcastItems.forEach { $0.isHidden = hidden } }
        menu.addItem(.separator())
        menu.addItem(item("Remove Episode from Library\u{2026}", #selector(EpisodeViewController.removeEpisodeFromLibrary(_:))))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // Routed by MainWindow (and the app delegate for other windows), so
        // the sidebar's own undo stack never hides the episode's.
        menu.addItem(item("Undo", #selector(MainWindow.undoEdit(_:)), "z"))
        menu.addItem(item("Redo", #selector(MainWindow.redoEdit(_:)), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Delete", #selector(NSText.delete(_:))))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())
        menu.addItem(item("Copy Chapters as Text", #selector(EpisodeViewController.copyChaptersAsText(_:)), "c", [.command, .shift]))
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(item("Find in Transcript\u{2026}", #selector(EpisodeViewController.findInTranscript(_:)), "f"))
        find.addItem(item("Find Next", #selector(EpisodeViewController.findNext(_:)), "g"))
        find.addItem(item("Find Previous", #selector(EpisodeViewController.findPrevious(_:)), "g", [.command, .shift]))
        menu.addItem(submenu(find))
        return menu
    }

    private static func chapterMenu() -> NSMenu {
        let menu = NSMenu(title: "Chapter")
        // Command+M, as it has always been in Chapterize. Plain M does the
        // same from the window's bare-key handler.
        menu.addItem(item("Add Chapter at Playhead", #selector(EpisodeViewController.addChapterAtPlayhead(_:)), "m"))
        menu.addItem(item("Add Chapter\u{2026}", #selector(EpisodeViewController.addChapterWithPrompt(_:)), "\r"))
        menu.addItem(item("Rename Chapter", #selector(EpisodeViewController.renameChapter(_:))))
        menu.addItem(item("Edit Link", #selector(EpisodeViewController.editChapterLink(_:)), "l"))
        menu.addItem(item("Play from Chapter Start", #selector(EpisodeViewController.playSelectedChapter(_:)), "p", [.command, .option]))
        menu.addItem(item("Set Start to Playhead", #selector(EpisodeViewController.setChapterStartToPlayhead(_:)), "m", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Nudge Earlier 1 Second", #selector(EpisodeViewController.nudgeEarlier(_:)), leftArrow, .option))
        menu.addItem(item("Nudge Later 1 Second", #selector(EpisodeViewController.nudgeLater(_:)), rightArrow, .option))
        menu.addItem(item("Nudge Earlier 0.1 Second", #selector(EpisodeViewController.nudgeEarlierFine(_:)), leftArrow, [.option, .shift]))
        menu.addItem(item("Nudge Later 0.1 Second", #selector(EpisodeViewController.nudgeLaterFine(_:)), rightArrow, [.option, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Generate Chapters with AI\u{2026}", #selector(EpisodeViewController.generateChaptersWithAI(_:)), "g", [.command, .option]))
        menu.addItem(item("Import Chapters from Text\u{2026}", #selector(EpisodeViewController.importChaptersFromText(_:)), "i"))
        menu.addItem(.separator())
        menu.addItem(item("Delete Chapter", #selector(EpisodeViewController.deleteSelectedChapters(_:))))
        return menu
    }

    private static func transcriptMenu() -> NSMenu {
        let menu = NSMenu(title: "Transcript")
        menu.addItem(item("Generate Transcript", #selector(EpisodeViewController.generateTranscript(_:)), "t", [.command, .option]))
        menu.addItem(item("Cancel Transcription", #selector(EpisodeViewController.cancelTranscription(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Import SRT or VTT\u{2026}", #selector(EpisodeViewController.importTranscript(_:))))
        menu.addItem(item("Save as SRT\u{2026}", #selector(EpisodeViewController.saveTranscriptSRT(_:)), "s", [.command, .shift]))
        menu.addItem(item("Save as VTT\u{2026}", #selector(EpisodeViewController.saveTranscriptVTT(_:))))
        return menu
    }

    private static func audioMenu() -> NSMenu {
        let menu = NSMenu(title: "Audio")
        menu.addItem(item("Enhance Audio\u{2026}", #selector(EpisodeViewController.enhanceAudio(_:))))
        menu.addItem(item("Cancel Enhancement", #selector(EpisodeViewController.cancelEnhancement(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Convert Audio\u{2026}", #selector(EpisodeViewController.convertAudio(_:))))
        menu.addItem(item("Cancel Conversion", #selector(EpisodeViewController.cancelConversion(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Revert to Original Audio\u{2026}", #selector(EpisodeViewController.revertAudio(_:))))
        return menu
    }

    private static func playbackMenu() -> NSMenu {
        let menu = NSMenu(title: "Playback")
        menu.addItem(item("Play", #selector(EpisodeViewController.togglePlayback(_:)), " ", []))
        menu.addItem(.separator())
        menu.addItem(item("Back 5 Seconds", #selector(EpisodeViewController.shuttleBack(_:)), "j", []))
        menu.addItem(item("Pause", #selector(EpisodeViewController.shuttlePause(_:)), "k", []))
        menu.addItem(item("Play Faster", #selector(EpisodeViewController.shuttleForward(_:)), "l", []))
        menu.addItem(.separator())
        menu.addItem(item("Skip Back 15 Seconds", #selector(EpisodeViewController.skipBack(_:)), "["))
        menu.addItem(item("Skip Forward 30 Seconds", #selector(EpisodeViewController.skipForward(_:)), "]"))
        menu.addItem(item("Previous Chapter", #selector(EpisodeViewController.previousChapter(_:)), leftArrow, [.command, .option]))
        menu.addItem(item("Next Chapter", #selector(EpisodeViewController.nextChapter(_:)), rightArrow, [.command, .option]))
        menu.addItem(.separator())
        let speed = NSMenu(title: "Speed")
        for rate in AudioPlayerService.supportedPlaybackRates {
            let title = rate == 1 ? "Normal" : String(format: "%g\u{00D7}", rate)
            speed.addItem(item(title, #selector(EpisodeViewController.setPlaybackSpeed(_:)), tag: Int(rate * 100)))
        }
        menu.addItem(submenu(speed))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]))
        menu.addItem(item("Show Inspector", #selector(EpisodeViewController.toggleInspectorPane(_:)), "i", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        // No Command+M here: that adds a chapter, and has since 1.0.
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", [.command, .control]))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Show Next Episode", #selector(MacAppDelegate.showNextEpisode(_:)), "\t", .control))
        menu.addItem(item("Show Previous Episode", #selector(MacAppDelegate.showPreviousEpisode(_:)), "\u{19}", [.control, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Chapterize", #selector(MacAppDelegate.showLibrary(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }
}
#endif
