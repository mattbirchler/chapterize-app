//
//  AppState.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import Combine

// MARK: - State Enums (file-scope, referenced by DocumentState)

enum ClipExportState: Equatable {
    case idle
    case exporting
    case completed(URL)
    case failed(String)
}

enum MagicChaptersState: Equatable {
    case idle
    case generating
    case completed
    case failed(String)
}

enum TranscriptionState: Equatable {
    case idle
    case transcribing
    case completed
    case failed(String)
}

// MARK: - Tab State

struct TabState: Codable {
    var tabOrder: [String]   // UUID strings
    var selectedTabID: String?
}

// MARK: - AppState (Multi-Document Coordinator)

@MainActor
class AppState: ObservableObject {

    // MARK: - Document Management

    @Published var documents: [DocumentState] = []
    @Published var selectedDocumentID: UUID?

    /// Set when the user asks to close a document that still has an episode
    /// loaded. `ContentView` presents the confirmation alert for it.
    @Published var pendingCloseDocumentID: UUID?

    var selectedDocument: DocumentState? {
        guard let id = selectedDocumentID else { return nil }
        return documents.first { $0.id == id }
    }

    // MARK: - Shows (global)

    let showStore: ShowStore

    /// Document waiting for the user to pick a show in the associate sheet.
    @Published var pendingAssociationDocumentID: UUID?

    /// Set by OpenShowIntent: ContentView hands it to the DashboardModel (which
    /// owns the Dashboard's selection) and clears it.
    @Published var pendingShowSelection: UUID?

    /// Set by OpenEpisodeIntent (Siri, Shortcuts, a Spotlight result): the
    /// front end shows that episode and clears it. A request, not a state,
    /// so opening the episode that was already selected still navigates.
    @Published var pendingEpisodeSelection: UUID?

    /// Mirrors open episodes and shows into Spotlight. Only started for a real
    /// session: tests and screenshot runs never touch the on-device index.
    private let spotlightIndexer = SpotlightIndexer()

    // MARK: - Sync (global)

    let syncService = CloudSyncService()

    /// Chapters fetched before the episode record they belong to, staged on
    /// disk and drained when that episode lands. CloudKit batches are
    /// unordered and the change token advances either way, so an unchanged
    /// episode record is never redelivered: dropping these would lose them for
    /// good, and so would holding them only in memory across a relaunch.
    /// Internal rather than private so `AppState+Sync` can reach it.
    let pendingRemoteChapters = PendingChapterStore()


    // MARK: - Document Observation

    /// Forward objectWillChange from each DocumentState so views observing
    /// AppState via the compatibility bridge get updates when per-document state changes.
    private var documentCancellables: [UUID: AnyCancellable] = [:]

    /// The selected document's changes go straight through: the compatibility
    /// layer reads it. Background documents (a transcription or an iCloud
    /// download running in another episode) used to rebuild every AppState
    /// observer on every progress callback; their changes now reach AppState
    /// at most once a second, which is plenty for the sidebar and Spotlight.
    /// Views that show one document observe that document directly.
    func observeDocument(_ doc: DocumentState) {
        let id = doc.id
        let selected = doc.objectWillChange
            .filter { [weak self] _ in self?.selectedDocumentID == id }
        let background = doc.objectWillChange
            .filter { [weak self] _ in self?.selectedDocumentID != id }
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
        documentCancellables[id] = selected.merge(with: background)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    func stopObservingDocument(id: UUID) {
        documentCancellables.removeValue(forKey: id)
    }

    // MARK: - Working Copy Root

    /// Test hook: points every document and tabs.json at a throwaway
    /// directory so persistence tests never touch the real library. Tests run
    /// inside the app host, against the real Application Support container.
    nonisolated(unsafe) static var workingCopyRootOverride: URL?

    static var workingCopyRoot: URL {
        if let override = workingCopyRootOverride {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        // Screenshot demo mode uses its own root so it never touches real sessions
        let folderName = ScreenshotDemo.isActive ? "WorkingCopy-Screenshots" : "WorkingCopy"
        let root = appSupport
            .appendingPathComponent("ChapterPod")
            .appendingPathComponent(folderName)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private var tabsURL: URL {
        Self.workingCopyRoot.appendingPathComponent("tabs.json")
    }

    private let isSessionPersistenceEnabled: Bool

    // MARK: - Initialization

    init(restoreSessions: Bool = true) {
        isSessionPersistenceEnabled = restoreSessions

        // Seeding runs before the store reads its file, and in demo mode the
        // store points at a throwaway library so the real one is never read.
        if restoreSessions {
            ScreenshotDemo.seedIfNeeded()
        }
        showStore = ShowStore(directory: ScreenshotDemo.showsDirectory)

        if restoreSessions {
            migrateIfNeeded()
            restoreAllSessions()

            // Observe all restored documents
            for doc in documents {
                observeDocument(doc)
            }
            if let doc = selectedDocument {
                ScreenshotDemo.applyFakeActivity(to: doc)
            }
        }

        if documents.isEmpty {
            let doc = DocumentState()
            doc.syncNotifier = syncService
            observeDocument(doc)
            documents.append(doc)
            selectedDocumentID = doc.id
        }

        syncService.dataSource = self
        syncService.applier = self
        showStore.syncNotifier = syncService
        if restoreSessions {
            syncService.startIfEnabled()
            if !ScreenshotDemo.isActive {
                spotlightIndexer.start(appState: self)
            }
        }
    }

    // MARK: - Coordinator Methods

    func addEmptyDocument() {
        let doc = DocumentState()
        doc.syncNotifier = syncService
        observeDocument(doc)
        documents.append(doc)
        selectedDocumentID = doc.id
        saveTabState()
    }

    /// If the selected document is empty (no episode), replace it. Otherwise add a new tab.
    @discardableResult
    func addDocumentSmartly() -> DocumentState {
        // A document still loading or converting has no episode yet, but
        // clearing its working directory would wipe the import in progress.
        if let current = selectedDocument, !current.hasEpisode,
           !current.isLoading, !current.isConverting, !current.isAwaitingRemoteAudio {
            // Replace the empty tab
            stopObservingDocument(id: current.id)
            let newDoc = DocumentState()
            newDoc.syncNotifier = syncService
            observeDocument(newDoc)
            if let index = documents.firstIndex(where: { $0.id == current.id }) {
                current.clearWorkingDirectory()
                documents[index] = newDoc
            }
            selectedDocumentID = newDoc.id
            saveTabState()
            return newDoc
        } else {
            let newDoc = DocumentState()
            newDoc.syncNotifier = syncService
            observeDocument(newDoc)
            documents.append(newDoc)
            selectedDocumentID = newDoc.id
            saveTabState()
            return newDoc
        }
    }

    /// Entry point for every user-initiated close (Command+W, the sidebar
    /// swipe and context menu, the Remove Episode menu item). Documents with an
    /// episode loaded need an explicit confirmation, because closing throws
    /// away the working copy and any un-exported chapters.
    func requestCloseDocument(id: UUID) {
        guard let doc = documents.first(where: { $0.id == id }) else { return }

        if doc.hasEpisode {
            pendingCloseDocumentID = id
        } else {
            closeDocument(id: id)
        }
    }

    /// Title of the episode awaiting close confirmation, for the alert copy.
    var pendingCloseEpisodeTitle: String? {
        guard let id = pendingCloseDocumentID,
              let doc = documents.first(where: { $0.id == id }) else { return nil }
        let title = doc.episode?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }

    func confirmPendingClose() {
        guard let id = pendingCloseDocumentID else { return }
        pendingCloseDocumentID = nil
        closeDocument(id: id)
    }

    func cancelPendingClose() {
        pendingCloseDocumentID = nil
    }

    func closeDocument(id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }

        if pendingCloseDocumentID == id {
            pendingCloseDocumentID = nil
        }

        let doc = documents[index]
        stopObservingDocument(id: id)
        // Stop any ffmpeg pipeline still writing into this document's working
        // directory before the directory disappears out from under it.
        doc.cancelAllJobs()
        doc.clearWorkingDirectory()
        // Closing a document is a real delete: the working copy is gone, so
        // the cloud copy (and its cascading chapters) goes with it.
        if doc.hasEpisode {
            syncService.episodeDeleted(id)
        }
        documents.remove(at: index)

        if documents.isEmpty {
            selectedDocumentID = nil
        } else if selectedDocumentID == id {
            // Select a neighbor
            let newIndex = min(index, documents.count - 1)
            selectedDocumentID = documents[newIndex].id
        }
        saveTabState()
    }

    func selectDocument(id: UUID) {
        guard documents.contains(where: { $0.id == id }) else { return }
        selectedDocumentID = id
        saveTabState()
    }

    @discardableResult
    func addDocument(from url: URL, show: Show? = nil, allowAssociationPrompt: Bool = true, autoTranscribe: Bool = true) async -> DocumentState {
        let doc = addDocumentSmartly()
        doc.syncNotifier = syncService

        // An explicit show (drop onto a show in the Dashboard) skips the
        // prompt. Capture plain values so the @Sendable closure doesn't need
        // actor access.
        let showTitle = show?.title
        let showArtwork = show?.artworkData

        await doc.loadAudioFile(from: url, autoTranscribe: autoTranscribe) { _, episode in
            if let showTitle {
                episode.showName = showTitle
                if episode.artwork == nil, let showArtwork {
                    episode.artwork = showArtwork
                }
            }
        }
        if let show {
            doc.showID = show.id
            doc.saveSession()
        } else if allowAssociationPrompt, doc.hasEpisode, !showStore.shows.isEmpty {
            pendingAssociationDocumentID = doc.id
        }
        saveTabState()
        onDocumentImported?(doc)
        return doc
    }

    /// Called after every file import (Open, drops, CLI inbox), never for
    /// episodes that arrive from iCloud. The Mac interface uses it to open a
    /// window for the new episode.
    var onDocumentImported: ((DocumentState) -> Void)?

    // MARK: - Tab Persistence

    func saveTabState() {
        guard isSessionPersistenceEnabled else { return }

        let state = TabState(
            tabOrder: documents.map { $0.id.uuidString },
            selectedTabID: selectedDocumentID?.uuidString
        )

        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: tabsURL, options: .atomic)
        } catch {
            print("⚠️ Failed to save tab state: \(error)")
        }
    }

    func restoreAllSessions() {
        guard FileManager.default.fileExists(atPath: tabsURL.path) else { return }

        let tabState: TabState
        do {
            let data = try Data(contentsOf: tabsURL)
            tabState = try JSONDecoder().decode(TabState.self, from: data)
        } catch {
            // tabs.json is unreadable (a crash mid-write, before writes were
            // atomic). Every document directory is still on disk, so rebuild
            // the tab list from them instead of showing an empty window and
            // silently orphaning the whole library.
            print("⚠️ Failed to restore tab state, rebuilding it from the documents on disk: \(error)")
            let corruptCopy = tabsURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: corruptCopy)
            try? FileManager.default.moveItem(at: tabsURL, to: corruptCopy)
            tabState = TabState(tabOrder: Self.documentDirectoriesOnDisk().map(\.uuidString), selectedTabID: nil)
        }

        var restored: [DocumentState] = []
        for uuidString in tabState.tabOrder {
            guard let uuid = UUID(uuidString: uuidString) else { continue }
            let doc = DocumentState(id: uuid)
            doc.restoreSession()
            // Attached after the restore so replaying saved state can
            // never look like a fresh local edit.
            doc.syncNotifier = syncService
            restored.append(doc)
        }

        // Only keep documents that successfully restored or are empty placeholders
        documents = restored
        if let selectedID = tabState.selectedTabID, let uuid = UUID(uuidString: selectedID) {
            selectedDocumentID = uuid
        } else {
            selectedDocumentID = documents.first?.id
        }
        if !FileManager.default.fileExists(atPath: tabsURL.path) {
            saveTabState()
        }
    }

    /// Every UUID-named directory under the working root that holds a saved
    /// session, oldest first. Directories that only hold staged audio or
    /// chapters for an episode that has not arrived yet are not documents.
    static func documentDirectoriesOnDisk() -> [UUID] {
        let fm = FileManager.default
        let root = workingCopyRoot
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        return names
            .compactMap { name -> (UUID, Date)? in
                guard let id = UUID(uuidString: name) else { return nil }
                let sessionURL = root.appendingPathComponent(name).appendingPathComponent("session.json")
                guard fm.fileExists(atPath: sessionURL.path) else { return nil }
                let created = (try? sessionURL.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                return (id, created)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    // MARK: - Migration

    /// Migrate from old single-document format (WorkingCopy/current.mp3) to UUID subdirectory
    func migrateIfNeeded() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!

        // Old path: Application Support/WorkingCopy/
        let oldWorkingDir = appSupport.appendingPathComponent("WorkingCopy")
        let oldMP3 = oldWorkingDir.appendingPathComponent("current.mp3")
        let oldSession = oldWorkingDir.appendingPathComponent("session.json")

        guard fm.fileExists(atPath: oldMP3.path),
              fm.fileExists(atPath: oldSession.path) else {
            return
        }

        // Create a new UUID-based document directory
        let docID = UUID()
        let newDir = Self.workingCopyRoot.appendingPathComponent(docID.uuidString)

        do {
            try fm.createDirectory(at: newDir, withIntermediateDirectories: true)

            // Move files from old location to new UUID directory
            let filesToMove = ["current.mp3", "session.json", "subtitles.json"]
            for filename in filesToMove {
                let oldFile = oldWorkingDir.appendingPathComponent(filename)
                let newFile = newDir.appendingPathComponent(filename)
                if fm.fileExists(atPath: oldFile.path) {
                    try fm.moveItem(at: oldFile, to: newFile)
                }
            }

            // Create a tabs.json pointing to the migrated document
            let tabState = TabState(
                tabOrder: [docID.uuidString],
                selectedTabID: docID.uuidString
            )
            let tabData = try JSONEncoder().encode(tabState)
            try tabData.write(to: tabsURL, options: .atomic)

            // Clean up old directory (it should be empty now)
            try? fm.removeItem(at: oldWorkingDir)

            print("📝 Migrated single-document session to UUID-based: \(docID.uuidString)")
        } catch {
            print("⚠️ Migration failed: \(error)")
        }
    }

    // MARK: - Shows

    /// Associate a loaded document with a show: remember the link and prefill
    /// the episode's show name and artwork (artwork only if the file has none).
    func associate(documentID: UUID, with show: Show) {
        guard let doc = documents.first(where: { $0.id == documentID }) else {
            pendingAssociationDocumentID = nil
            return
        }
        doc.showID = show.id
        if var ep = doc.episode {
            ep.showName = show.title
            if ep.artwork == nil, let artwork = show.artworkData {
                ep.artwork = artwork
            }
            doc.episode = ep
        }
        doc.saveSession()
        syncService.episodeChanged(documentID, keys: [
            SyncSchema.EpisodeKey.showID,
            SyncSchema.EpisodeKey.showName,
            SyncSchema.EpisodeKey.artwork
        ])
        if pendingAssociationDocumentID == documentID {
            pendingAssociationDocumentID = nil
        }
    }

    /// Create a feed-less Show from episode metadata (the "Save as Show"
    /// action on the episode artwork). Replaces the old show profile save.
    func saveAsShow(name: String, artwork: Data?) {
        var show = Show(title: name)
        show.artworkData = artwork
        showStore.add(show)
    }

    // MARK: - Compatibility Bridge (computed properties)

    var currentEpisode: Episode? {
        get { selectedDocument?.episode }
        set { selectedDocument?.episode = newValue }
    }

    var hasEpisode: Bool {
        selectedDocument?.hasEpisode ?? false
    }

    var hasUnsavedChanges: Bool {
        get { selectedDocument?.hasUnsavedChanges ?? false }
        set { selectedDocument?.hasUnsavedChanges = newValue }
    }

    var isLoading: Bool {
        selectedDocument?.isLoading ?? false
    }

    var originalFileName: String? {
        selectedDocument?.originalFileName
    }

    /// The selected document's error, or failing that any document's: an
    /// import that fails while another episode is on screen still has to be
    /// said, or the episode just vanishes from the library with no reason.
    var errorMessage: String? {
        get { selectedDocument?.errorMessage ?? documents.lazy.compactMap(\.errorMessage).first }
        set {
            if let newValue {
                selectedDocument?.errorMessage = newValue
            } else {
                for doc in documents where doc.errorMessage != nil { doc.errorMessage = nil }
            }
        }
    }

    var pendingChapterTime: TimeInterval? {
        get { selectedDocument?.pendingChapterTime }
        set { selectedDocument?.pendingChapterTime = newValue }
    }

    var waveformLevels: [Float]? {
        selectedDocument?.waveformLevels
    }

    var savedPlaybackPosition: TimeInterval {
        selectedDocument?.savedPlaybackPosition ?? 0
    }

    var isConverting: Bool {
        selectedDocument?.isConverting ?? false
    }

    var conversionProgress: Double {
        selectedDocument?.conversionProgress ?? 0
    }

    /// True while the selected document arrived from iCloud but its audio
    /// asset has not landed yet. Gates the same UI as `isConverting`.
    var isAwaitingRemoteAudio: Bool {
        selectedDocument?.isAwaitingRemoteAudio ?? false
    }

    var isExporting: Bool {
        selectedDocument?.isExporting ?? false
    }

    var isEnhancing: Bool { selectedDocument?.isEnhancing ?? false }
    var enhancementStepLabel: String { selectedDocument?.enhancementStepLabel ?? "" }
    var enhancementProgress: Double { selectedDocument?.enhancementProgress ?? 0 }
    var canRevertEnhancement: Bool { selectedDocument?.canRevertEnhancement ?? false }

    func enhanceCurrentAudio() {
        #if os(macOS)
        selectedDocument?.enhanceAudio()
        #endif
    }

    func cancelCurrentEnhancement() {
        selectedDocument?.cancelEnhancement()
    }

    func revertCurrentEnhancement() {
        selectedDocument?.revertEnhancement()
    }

    var isReencoding: Bool { selectedDocument?.isReencoding ?? false }

    func convertCurrentAudio(to quality: MP3Quality) {
        selectedDocument?.convertAudio(to: quality)
    }

    func cancelCurrentConversion() {
        selectedDocument?.cancelConversion()
    }

    var transcriptionState: TranscriptionState {
        get { selectedDocument?.transcriptionState ?? .idle }
        set { selectedDocument?.transcriptionState = newValue }
    }

    var transcriptionProgress: Double {
        selectedDocument?.transcriptionProgress ?? 0
    }

    var generatedSubtitles: [Subtitle] {
        selectedDocument?.generatedSubtitles ?? []
    }

    var clipExportState: ClipExportState {
        get { selectedDocument?.clipExportState ?? .idle }
        set { selectedDocument?.clipExportState = newValue }
    }

    var clipExportProgress: Double {
        selectedDocument?.clipExportProgress ?? 0
    }

    var magicChaptersState: MagicChaptersState {
        get { selectedDocument?.magicChaptersState ?? .idle }
        set { selectedDocument?.magicChaptersState = newValue }
    }

    var srtFilename: String {
        selectedDocument?.srtFilename ?? "subtitles.srt"
    }

    /// Artwork tint of the selected document; nil when it has no artwork.
    var artworkTint: DocumentTint? {
        selectedDocument?.artworkTint
    }

    // MARK: - Compatibility Bridge (forwarding methods)

    func closeEpisode() {
        guard let id = selectedDocumentID else { return }
        closeDocument(id: id)
    }

    /// Ask to close the selected document, confirming first if it has an episode.
    func requestCloseEpisode() {
        guard let id = selectedDocumentID else { return }
        requestCloseDocument(id: id)
    }

    func loadAudioFile(from url: URL) async {
        await addDocument(from: url)
    }

    /// Legacy method name for compatibility
    func loadMP3(from url: URL) async {
        await loadAudioFile(from: url)
    }

    func exportMP3(to url: URL) async {
        await selectedDocument?.exportMP3(to: url)
    }

    func updateEpisodeTitle(_ newTitle: String) {
        selectedDocument?.updateEpisodeTitle(newTitle)
    }

    func updateShowName(_ newShowName: String?) {
        selectedDocument?.updateShowName(newShowName)
    }

    func addChapter(startTime: TimeInterval, title: String) {
        selectedDocument?.addChapter(startTime: startTime, title: title)
    }

    func updateChapter(_ chapter: Chapter) {
        selectedDocument?.updateChapter(chapter)
    }

    func updateChapter(id: UUID, _ edit: (inout Chapter) -> Void) {
        selectedDocument?.updateChapter(id: id, edit)
    }

    func deleteChapter(_ chapter: Chapter) {
        selectedDocument?.deleteChapter(chapter)
    }

    func deleteChapters(at offsets: IndexSet) {
        selectedDocument?.deleteChapters(at: offsets)
    }

    func setChapterImage(_ chapter: Chapter, imageData: Data?) {
        selectedDocument?.setChapterImage(chapter, imageData: imageData)
    }

    func setEpisodeArtwork(_ imageData: Data?) {
        selectedDocument?.setEpisodeArtwork(imageData)
    }

    func importChaptersFromText(_ text: String) {
        selectedDocument?.importChaptersFromText(text)
    }

    func importChaptersFromJSON(url: URL) async {
        await selectedDocument?.importChaptersFromJSON(url: url)
    }

    func importSRTFile(from url: URL) {
        selectedDocument?.importSRTFile(from: url)
    }

    func savePlaybackPosition(_ position: TimeInterval) {
        selectedDocument?.savePlaybackPosition(position)
    }

    func startBackgroundTranscription() {
        selectedDocument?.startBackgroundTranscription()
    }

    func cancelTranscription() {
        selectedDocument?.cancelTranscription()
    }

    func resetTranscription() {
        selectedDocument?.resetTranscription()
    }

    func startClipExport(subtitles: [Subtitle], config: VideoConfiguration) {
        selectedDocument?.startClipExport(subtitles: subtitles, config: config)
    }

    func cancelClipExport() {
        selectedDocument?.cancelClipExport()
    }

    func resetClipExport() {
        selectedDocument?.resetClipExport()
    }

    func generateMagicChapters() {
        selectedDocument?.generateMagicChapters()
    }

    func cancelMagicChapters() {
        selectedDocument?.cancelMagicChapters()
    }

    var magicChaptersProgress: Double {
        selectedDocument?.magicChaptersProgress ?? 0
    }

    func resetMagicChaptersState() {
        selectedDocument?.resetMagicChaptersState()
    }
}
