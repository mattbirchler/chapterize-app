//
//  MacApp.swift
//  ChapterPod
//
//  Owns the app's services and its windows: the main window (episodes and
//  Shows in a sidebar) and Settings. Nothing leaves the library unless the
//  user removes it.
//

#if os(macOS)
import AppKit
import AppIntents
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MacApp {
    static var shared: MacApp?

    let appState: AppState
    let player: AudioPlayerService
    let feedPlayback = FeedPlaybackModel()
    private let inbox = InboxService()

    /// Editors are made the first time an episode is selected and kept, so
    /// each one keeps its undo history and scroll position.
    private(set) var episodeControllers: [UUID: EpisodeViewController] = [:]
    private(set) var mainWindow: MainWindowController!
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    static let audioTypes: [UTType] = [.mp3, .mpeg4Audio, .aiff, .wav, .mpeg4Movie]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "mp4", "m4b", "m4p", "wav", "wave", "aiff", "aif"]
    private static let selectionKey = ScreenshotDemo.isActive ? "macSidebarSelection-Demo" : "macSidebarSelection"

    init() {
        appState = AppState()
        player = AudioPlayerService()
        AppDependencyManager.shared.add(dependency: self.appState)
        AppDependencyManager.shared.add(dependency: self.player)
        MagicChapterService.noteLaunch()
    }

    func start() {
        inbox.start(appState: appState)

        mainWindow = MainWindowController(app: self)

        // File imports from anywhere (Open, drops, the CLI inbox) get selected.
        appState.onDocumentImported = { [weak self] doc in
            guard let self, doc.hasEpisode || doc.isConverting else { return }
            self.openEpisode(doc)
        }

        // A new import asks which show it belongs to, when there are shows
        // to choose from: that is what fills in the show name and artwork.
        appState.$pendingAssociationDocumentID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in if let id { self?.askWhichShow(for: id) } }
            .store(in: &cancellables)

        // Errors raised by a document with no window open still need saying.
        appState.$documents
            .sink { [weak self] docs in self?.watchErrors(for: docs) }
            .store(in: &cancellables)

        // An episode can leave the library without this Mac removing it:
        // deleted on another device. Its editor must go too, or it stays on
        // screen as a ghost whose edits go nowhere.
        appState.$documents
            .map { Set($0.map(\.id)) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ids in self?.discardEditors(notIn: ids) }
            .store(in: &cancellables)

        // Open Episode from Siri, Shortcuts or a Spotlight result.
        appState.$pendingEpisodeSelection
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                guard let self, let id else { return }
                self.appState.pendingEpisodeSelection = nil
                if let doc = self.libraryDocuments.first(where: { $0.id == id }) { self.openEpisode(doc) }
            }
            .store(in: &cancellables)

        restoreWindows()
        #if DEBUG
        showScreenshotScreen()
        #endif
    }

    #if DEBUG
    /// Screenshot demo mode: put the screen the capture script asked for in
    /// front. Also the way to look at a sheet or the Settings window from a
    /// script, without driving the interface by hand.
    private func showScreenshotScreen() {
        guard let screen = ScreenshotDemo.screen else { return }
        // With -ScreenshotOutput the window is sized, captured and the app
        // quits; without it the screen just stays up to be looked at.
        ScreenshotDemo.prepareWindowAndCaptureIfNeeded()
        if let appearance = UserDefaults.standard.string(forKey: "ScreenshotAppearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        if screen == "shows", let show = appState.showStore.shows.first {
            mainWindow.select(.show(show.id))
            return
        }
        if let first = libraryDocuments.first { openEpisode(first) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            let episode = self.mainWindow.currentEpisode
            switch screen {
            case "settings": self.showSettings()
            case "birchcastsettings":
                self.showSettings()
                (self.settingsWindow?.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = 2
            case "birchcast": episode?.sendToBirchcast(nil)
            case "birchcastsend": episode?.sendToBirchcastWithoutReview()
            case "addchapter": episode?.addChapterWithPrompt(nil)
            case "export": episode?.exportMP3(nil)
            case "import": episode?.importChaptersFromText(nil)
            default: break
            }
        }
    }
    #endif

    /// Episodes in the library: documents with an episode, or one on its way.
    var libraryDocuments: [DocumentState] {
        appState.documents.filter { $0.hasEpisode || $0.isLoading || $0.isConverting || $0.isAwaitingRemoteAudio }
    }

    // MARK: - Episodes

    func episodeController(for doc: DocumentState) -> EpisodeViewController {
        if let existing = episodeControllers[doc.id] { return existing }
        let controller = EpisodeViewController(document: doc, app: self)
        episodeControllers[doc.id] = controller
        return controller
    }

    func openEpisode(_ doc: DocumentState) {
        mainWindow.select(.episode(doc.id))
    }

    /// Control+Tab and Control+Shift+Tab: the next or previous episode in
    /// the sidebar, wrapping at the ends.
    func showAdjacentEpisode(_ step: Int) {
        let docs = libraryDocuments
        guard !docs.isEmpty else { return }
        showLibrary()
        let current: Int?
        if case .episode(let id) = mainWindow.sidebar.selection {
            current = docs.firstIndex { $0.id == id }
        } else {
            current = nil
        }
        let next = current.map { ($0 + step + docs.count) % docs.count } ?? (step > 0 ? 0 : docs.count - 1)
        openEpisode(docs[next])
    }

    func saveSelection(_ item: SidebarItem?) {
        UserDefaults.standard.set(item?.storageValue, forKey: Self.selectionKey)
    }

    private func restoreWindows() {
        let saved = UserDefaults.standard.string(forKey: Self.selectionKey).flatMap(SidebarItem.init(storageValue:))
        let item: SidebarItem?
        switch saved {
        case .episode(let id) where libraryDocuments.contains(where: { $0.id == id }):
            item = saved
        case .show(let id) where appState.showStore.show(id: id) != nil:
            item = saved
        default:
            item = (appState.selectedDocument.flatMap { doc in libraryDocuments.first { $0 === doc } } ?? libraryDocuments.first)
                .map { .episode($0.id) }
        }
        mainWindow.select(item)
    }

    /// Takes a document out of the library for good: working copy, chapters,
    /// transcript, and its iCloud copy. Callers confirm first.
    func removeFromLibrary(_ doc: DocumentState) {
        if case .document(let id) = player.source, id == doc.id { player.stop() }
        episodeControllers[doc.id]?.tearDown()
        if mainWindow.sidebar.selection == .episode(doc.id) {
            // Select the neighbour, the way the sidebar would after a delete.
            let docs = libraryDocuments
            let index = docs.firstIndex { $0 === doc } ?? 0
            let next = docs.indices.contains(index + 1) ? docs[index + 1] : (index > 0 ? docs[index - 1] : nil)
            mainWindow.sidebar.selection = next.map { .episode($0.id) }
        }
        episodeControllers[doc.id] = nil
        appState.closeDocument(id: doc.id)
    }

    /// Tears down editors whose episode is no longer in the library.
    private func discardEditors(notIn ids: Set<UUID>) {
        let gone = episodeControllers.keys.filter { !ids.contains($0) }
        guard !gone.isEmpty || mainWindow.sidebar.selection.map({ item in
            if case .episode(let id) = item { return !ids.contains(id) }
            return false
        }) == true else { return }
        for id in gone {
            if case .document(let playing) = player.source, playing == id { player.stop() }
            episodeControllers[id]?.tearDown()
            episodeControllers[id] = nil
        }
        if case .episode(let id) = mainWindow.sidebar.selection, !ids.contains(id) {
            // The neighbour AppState picked, or the first episode left.
            let docs = libraryDocuments
            let next = appState.selectedDocument.flatMap { doc in docs.first { $0 === doc } } ?? docs.first
            mainWindow.sidebar.selection = next.map { .episode($0.id) }
        }
    }

    /// The episodes highlighted in the sidebar, in sidebar order.
    var selectedLibraryDocuments: [DocumentState] {
        let items = mainWindow.sidebar.selectedItems
        return libraryDocuments.filter { items.contains(.episode($0.id)) }
    }

    /// Removes several episodes with one confirmation.
    func confirmRemoveFromLibrary(_ docs: [DocumentState]) {
        guard docs.count > 1 else {
            if let doc = docs.first { confirmRemoveFromLibrary(doc) }
            return
        }
        let window = mainWindow.window
        let alert = NSAlert()
        alert.messageText = "Remove \(docs.count) episodes?"
        alert.informativeText = "They will be removed from Chapterize on all your devices, along with their chapters and transcripts. Export any MP3 first if you want to keep your changes."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove \(docs.count) Episodes")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.removeFromLibrary(docs) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handler) } else { handler(alert.runModal()) }
    }

    /// Takes several episodes out of the library, then shows the nearest
    /// one that is left (never one that is about to go too).
    func removeFromLibrary(_ docs: [DocumentState]) {
        let removing = Set(docs.map(\.id))
        let all = libraryDocuments
        if case .episode(let shown) = mainWindow.sidebar.selection, removing.contains(shown) {
            let index = all.firstIndex { $0.id == shown } ?? 0
            let next = all[index...].first { !removing.contains($0.id) }
                ?? all[..<index].last { !removing.contains($0.id) }
            mainWindow.sidebar.selectedItems = []
            mainWindow.sidebar.selection = next.map { .episode($0.id) }
        } else {
            // Keep what is showing; drop the highlight on the rows going away.
            mainWindow.sidebar.selectedItems = mainWindow.sidebar.selection.map { [$0] } ?? []
        }
        for doc in docs where all.contains(where: { $0 === doc }) {
            removeFromLibrary(doc)
        }
    }

    func confirmRemoveFromLibrary(_ doc: DocumentState) {
        let window = mainWindow.window
        let alert = NSAlert()
        let title = doc.episode?.title.trimmingCharacters(in: .whitespaces) ?? ""
        alert.messageText = title.isEmpty ? "Remove this episode?" : "Remove \u{201C}\(title)\u{201D}?"
        alert.informativeText = "It will be removed from Chapterize on all your devices, along with its chapters and transcript. Export the MP3 first if you want to keep your changes."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove Episode")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.removeFromLibrary(doc) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handler) } else { handler(alert.runModal()) }
    }

    // MARK: - Importing

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.audioTypes
        panel.message = "Choose an episode to work on. MP3s open directly; other formats are converted to MP3."
        guard panel.runModal() == .OK else { return }
        importAudio(urls: panel.urls)
    }

    func importAudio(urls: [URL], show: Show? = nil) {
        let audio = urls.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else { return }
        Task {
            for url in audio {
                // addDocument reuses an empty selected document, so make sure
                // the one it reuses is not showing in a window.
                if let selected = appState.selectedDocument, !selected.hasEpisode, episodeControllers[selected.id] != nil {
                    appState.addEmptyDocument()
                }
                let doc = await appState.addDocument(from: url, show: show)
                // A failed load leaves an errorMessage, which watchErrors shows.
                if doc.hasEpisode || doc.isConverting {
                    openEpisode(doc)
                }
            }
        }
    }

    // MARK: - Show for a new import

    private var associateSheet: NSViewController?

    private func askWhichShow(for documentID: UUID) {
        guard associateSheet == nil,
              let window = mainWindow.window, let content = window.contentViewController,
              appState.documents.contains(where: { $0.id == documentID }),
              !appState.showStore.shows.isEmpty else {
            if associateSheet == nil { appState.pendingAssociationDocumentID = nil }
            return
        }
        // Another sheet (an error, the export review) is up: ask once it closes.
        if window.attachedSheet != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.appState.pendingAssociationDocumentID == documentID else { return }
                self.askWhichShow(for: documentID)
            }
            return
        }
        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            if let sheet = self.associateSheet { content.dismiss(sheet) }
            self.associateSheet = nil
            if self.appState.pendingAssociationDocumentID == documentID {
                self.appState.pendingAssociationDocumentID = nil
            }
        }
        let sheet = AssociateShowSheet(
            shows: appState.showStore.shows,
            onAssociate: { [weak self] show in
                self?.appState.associate(documentID: documentID, with: show)
                finish()
            },
            onSkip: finish
        )
        let host = NSHostingController(rootView: sheet)
        associateSheet = host
        showLibrary()
        content.presentAsSheet(host)
    }

    // MARK: - Library and Settings

    func showLibrary() {
        mainWindow.showWindow(nil)
        mainWindow.window?.makeKeyAndOrderFront(nil)
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = MacSettingsWindow.make(appState: appState)
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Errors

    private var errorWatchers: [UUID: AnyCancellable] = [:]

    private func watchErrors(for docs: [DocumentState]) {
        let ids = Set(docs.map(\.id))
        for id in errorWatchers.keys where !ids.contains(id) { errorWatchers[id] = nil }
        for doc in docs where errorWatchers[doc.id] == nil {
            errorWatchers[doc.id] = doc.$errorMessage
                .compactMap { $0 }
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak doc] message in
                    guard let self, let doc else { return }
                    doc.errorMessage = nil
                    self.showError(message, in: self.mainWindow.window)
                }
        }
    }

    func showError(_ message: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Something went wrong"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Quit

    /// Saves text still being typed in the episode on screen.
    func commitPendingEdits() {
        mainWindow.currentEpisode?.commitPendingEdits()
    }

    /// What would be lost by quitting now, in words, or nil when nothing is
    /// running. A conversion that is interrupted takes its import with it.
    var unfinishedWorkDescription: String? {
        let docs = appState.documents
        let converting = docs.filter(\.isConverting).count
        let enhancing = docs.filter(\.isEnhancing).count
        let transcribing = docs.filter { $0.transcriptionState == .transcribing }.count
        let generating = docs.filter { $0.magicChaptersState == .generating }.count
        var parts: [String] = []
        if converting > 0 {
            parts.append(converting == 1
                ? "An episode is still being converted to MP3. Quitting now removes it from your library, along with any chapters you have added to it."
                : "\(converting) episodes are still being converted to MP3. Quitting now removes them from your library, along with any chapters you have added to them.")
        }
        var jobs: [String] = []
        if enhancing > 0 { jobs.append("audio enhancement") }
        if transcribing > 0 { jobs.append("a transcript") }
        if generating > 0 { jobs.append("AI chapters") }
        if !jobs.isEmpty {
            parts.append("Still in progress: \(jobs.joined(separator: ", ")). Quitting stops this work and it will need to be started again.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    func prepareForTermination() {
        for controller in episodeControllers.values { controller.savePlaybackPosition() }
    }
}
#endif
