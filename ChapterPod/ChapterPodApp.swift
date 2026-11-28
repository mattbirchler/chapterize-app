//
//  ChapterPodApp.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import AppIntents
import SwiftUI
import TipKit
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// The SwiftUI app. It is the whole app on iOS and the classic interface on
/// the Mac; `ChapterizeMain` decides which one launches.
struct ChapterPodApp: App {
    @StateObject private var appState: AppState
    @StateObject private var audioPlayer: AudioPlayerService
    #if os(macOS)
    @StateObject private var inboxService = InboxService()
    @StateObject private var editorWindows = EditorWindowTracker()
    #endif

    init() {
        // App Intents reach the live state through AppDependencyManager, so
        // the objects are built here and handed to both SwiftUI and intents.
        let appState = AppState()
        let audioPlayer = AudioPlayerService()
        _appState = StateObject(wrappedValue: appState)
        _audioPlayer = StateObject(wrappedValue: audioPlayer)
        AppDependencyManager.shared.add(dependency: appState)
        AppDependencyManager.shared.add(dependency: audioPlayer)

        if ScreenshotDemo.isActive {
            Tips.hideAllTipsForTesting()
        } else {
            try? Tips.configure([
                .displayFrequency(.immediate)
            ])
        }
        MagicChapterService.noteLaunch()
    }

    var body: some Scene {
        #if os(macOS)
        Window("Chapterize", id: "main") {
            ContentView()
                .environmentObject(appState)
                .environmentObject(appState.showStore)
                .environmentObject(appState.syncService)
                .environmentObject(audioPlayer)
                .environment(\.audioPlayerService, audioPlayer)
                .task {
                    inboxService.start(appState: appState)
                    SoftwareUpdate.start()
                }
                .onAppear {
                    ScreenshotDemo.prepareWindowAndCaptureIfNeeded()
                }
                .background(EditorWindowMarker(tracker: editorWindows))
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 900, height: 600)
        .commands {
            FileMenuCommands(appState: appState)
            EditMenuCommands(appState: appState)
            ChapterMenuCommands(appState: appState, audioPlayer: audioPlayer)
            PlaybackMenuCommands(audioPlayer: audioPlayer, appState: appState)
            DocumentMenuCommands(appState: appState, editorWindows: editorWindows)
            ViewMenuCommands()
            CommandGroup(after: .appInfo) {
                if SoftwareUpdate.isSupported {
                    Button("Check for Updates\u{2026}") {
                        SoftwareUpdate.checkForUpdates()
                    }
                }
            }
            CommandGroup(after: .appSettings) {
                Button("Switch to the New Mac Interface") {
                    MacInterface.switchTo(classic: false)
                }
            }
        }

        // A real Settings scene, not a plain Window: this is what puts
        // "Settings..." in the app menu with Command+comma, keeps a single
        // instance of the window, and leaves it out of state restoration.
        Settings {
            MacSettingsView()
                .environmentObject(appState)
                .environmentObject(appState.showStore)
                .environmentObject(appState.syncService)
        }
        #else
        WindowGroup {
            IOSRootView()
                .environmentObject(appState)
                .environmentObject(appState.showStore)
                .environmentObject(appState.syncService)
                .environmentObject(audioPlayer)
                .environment(\.audioPlayerService, audioPlayer)
        }
        #endif
    }
}

#if os(macOS)
// MARK: - File Menu Commands
struct FileMenuCommands: Commands {
    @ObservedObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                openWindow(id: "main")
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Open File...") {
                openFilePicker()
            }
            .keyboardShortcut("o", modifiers: .command)

            Divider()

            Button("Export MP3...") {
                NotificationCenter.default.post(name: .triggerExport, object: nil)
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(appState.currentEpisode == nil || appState.isConverting || appState.isAwaitingRemoteAudio || appState.isEnhancing)

            Divider()

            Button("Close Window") {
                NSApplication.shared.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .aiff, .wav]

        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                await appState.loadAudioFile(from: url)
                // Ensure window is visible after loading a file
                openWindow(id: "main")
            }
        }
    }
}

// MARK: - Edit Menu Commands
struct EditMenuCommands: Commands {
    @ObservedObject var appState: AppState

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()

            Button("Copy Chapters as Text") {
                copyChaptersAsText()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(appState.currentEpisode?.chapters.isEmpty ?? true)
        }
    }

    private func copyChaptersAsText() {
        guard let chapters = appState.currentEpisode?.chapters, !chapters.isEmpty else { return }

        let text = chapters.map { chapter in
            "\(TimeFormatter.string(from: chapter.startTime)) - \(chapter.title)"
        }.joined(separator: "\n")

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Chapter Menu Commands
struct ChapterMenuCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject var audioPlayer: AudioPlayerService
    @AppStorage("chapterOffset") private var chapterOffset: Int = 0

    var body: some Commands {
        CommandMenu("Chapter") {
            Button("Add Chapter at Current Time") {
                let offsetTime = max(0, audioPlayer.currentTime - Double(chapterOffset))
                appState.pendingChapterTime = offsetTime
            }
            .keyboardShortcut("m", modifiers: .command)
            .disabled(appState.currentEpisode == nil)

            Button("Import Chapters from Text...") {
                NotificationCenter.default.post(name: .triggerImportChapters, object: nil)
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(appState.currentEpisode == nil)
        }
    }
}

// MARK: - Playback Menu Commands
struct PlaybackMenuCommands: Commands {
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var appState: AppState

    var body: some Commands {
        CommandMenu("Playback") {
            Button(audioPlayer.isPlaying ? "Pause" : "Play") {
                audioPlayer.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(appState.currentEpisode == nil)

            Divider()

            Button("Skip Forward 30 Seconds") {
                audioPlayer.skipForward(30)
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(appState.currentEpisode == nil)

            Button("Skip Backward 15 Seconds") {
                audioPlayer.skipBackward(15)
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(appState.currentEpisode == nil)
        }
    }
}

// MARK: - View Menu Commands
struct ViewMenuCommands: Commands {
    @AppStorage("appMode") private var mode: AppMode = .studio

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()

            Button("Studio") {
                mode = .studio
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("Shows") {
                mode = .dashboard
            }
            .keyboardShortcut("2", modifiers: .command)
        }
    }
}

// MARK: - Document Menu Commands
struct DocumentMenuCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject var editorWindows: EditorWindowTracker

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Divider()

            Button("New Document") {
                appState.addEmptyDocument()
            }
            .keyboardShortcut("t", modifiers: .command)

            // Command+W follows the front window the way Safari's does: it
            // closes the document you are editing, but in any other window
            // (Settings, most of the time) it just closes that window.
            Button(editorWindows.isEditorWindowFront ? "Remove Document" : "Close Window") {
                if editorWindows.isEditorWindowFront {
                    appState.requestCloseEpisode()
                } else {
                    NSApplication.shared.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(editorWindows.isEditorWindowFront && appState.documents.isEmpty)

            Divider()

            Button("Show Next Document") {
                selectNextDocument()
            }
            .keyboardShortcut(.tab, modifiers: .control)
            .disabled(appState.documents.count < 2)

            Button("Show Previous Document") {
                selectPreviousDocument()
            }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])
            .disabled(appState.documents.count < 2)
        }
    }

    private func selectNextDocument() {
        guard let currentID = appState.selectedDocumentID,
              let currentIndex = appState.documents.firstIndex(where: { $0.id == currentID }) else { return }
        let nextIndex = (currentIndex + 1) % appState.documents.count
        appState.selectDocument(id: appState.documents[nextIndex].id)
    }

    private func selectPreviousDocument() {
        guard let currentID = appState.selectedDocumentID,
              let currentIndex = appState.documents.firstIndex(where: { $0.id == currentID }) else { return }
        let prevIndex = currentIndex == 0 ? appState.documents.count - 1 : currentIndex - 1
        appState.selectDocument(id: appState.documents[prevIndex].id)
    }
}

// MARK: - Notification Names for Menu Actions
extension Notification.Name {
    static let triggerExport = Notification.Name("triggerExport")
    static let triggerImportChapters = Notification.Name("triggerImportChapters")
}
#endif
