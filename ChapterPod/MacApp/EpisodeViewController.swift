//
//  EpisodeViewController.swift
//  ChapterPod
//
//  One episode in the main window. The episode header across the top,
//  chapters on the left, the transcript in the middle, a chapter inspector
//  on the right, and the timeline along the bottom. The main window routes the menu bar and toolbar here while this
//  episode is selected, and items are enabled through validateMenuItem.
//

#if os(macOS)
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EpisodeViewController: NSViewController, NSMenuItemValidation,
    ChaptersViewControllerDelegate, TranscriptViewControllerDelegate, TransportBarDelegate {

    let doc: DocumentState
    let editor: EpisodeEditor
    private unowned let app: MacApp
    private var player: AudioPlayerService { app.player }

    private let splitViewController = NSSplitViewController()
    private let chaptersVC: ChaptersViewController
    private let transcriptVC: TranscriptViewController
    private var inspectorItem: NSSplitViewItem!
    private let transportBar = TransportBar()
    private let toast = ToastView()
    /// The main window's toolbar activity item, while this episode is shown.
    weak var activity: ActivityToolbarView? {
        didSet { updateActivity() }
    }
    /// True while this episode is the one shown in the main window.
    var isCurrent = false
    private var cancellables = Set<AnyCancellable>()
    private var positionTimer: Timer?
    /// Shown in the subtitle until the next edit.
    private var lastExportName: String?

    private static let chapterOffsetKey = "chapterOffset"

    init(document doc: DocumentState, app: MacApp) {
        self.doc = doc
        self.editor = EpisodeEditor(document: doc)
        self.app = app
        self.chaptersVC = ChaptersViewController(editor: editor)
        self.transcriptVC = TranscriptViewController(document: doc)

        super.init(nibName: nil, bundle: nil)

        chaptersVC.delegate = self
        chaptersVC.onCopied = { [weak self] count in self?.showCopiedConfirmation(count) }
        chaptersVC.onFileDrop = { [weak self] urls in self?.handleDrop(urls) ?? false }
        transcriptVC.delegate = self
        transportBar.delegate = self
        buildContent()
        bind()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    private func buildContent() {
        let chaptersItem = NSSplitViewItem(viewController: chaptersVC)
        chaptersItem.minimumThickness = 260
        chaptersItem.preferredThicknessFraction = 0.32
        chaptersItem.canCollapse = false
        chaptersItem.holdingPriority = .init(260)

        let transcriptItem = NSSplitViewItem(viewController: transcriptVC)
        transcriptItem.minimumThickness = 320
        transcriptItem.canCollapse = false
        transcriptItem.holdingPriority = .init(250)

        let inspectorHost = NSHostingController(rootView: InspectorView(editor: editor, document: doc) { [weak self] time in
            self?.playFrom(time)
        }
        .environmentObject(app.appState)
        .environmentObject(app.appState.showStore))
        inspectorHost.sizingOptions = []
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorHost)
        inspectorItem.minimumThickness = 240
        inspectorItem.maximumThickness = 360
        inspectorItem.canCollapse = true

        splitViewController.splitView.isVertical = true
        splitViewController.splitView.dividerStyle = .thin
        splitViewController.splitView.autosaveName = "ChapterizeEpisodeSplit"
        splitViewController.addSplitViewItem(chaptersItem)
        splitViewController.addSplitViewItem(transcriptItem)
        splitViewController.addSplitViewItem(inspectorItem)

        // Drop audio anywhere to import it; drop subtitles to load a transcript.
        let container = DropTargetView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
        container.onDrop = { [weak self] urls in self?.handleDrop(urls) ?? false }
        view = container
        // The episode's own details run across the top, over all three panes.
        let headerHost = NSHostingController(rootView: EpisodeInfoHeader(editor: editor, document: doc)
            .environmentObject(app.appState)
            .environmentObject(app.appState.showStore))
        headerHost.sizingOptions = [.intrinsicContentSize]
        addChild(headerHost)
        let header = headerHost.view
        header.translatesAutoresizingMaskIntoConstraints = false
        // Exactly as tall as its content. Without this the panes and the
        // header split any spare height between them on re-layout.
        header.setContentHuggingPriority(.required, for: .vertical)
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        container.addSubview(header)

        addChild(splitViewController)
        let split = splitViewController.view
        split.translatesAutoresizingMaskIntoConstraints = false
        transportBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(split)
        container.addSubview(transportBar)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            split.topAnchor.constraint(equalTo: header.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: transportBar.topAnchor),
            transportBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            transportBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            transportBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])


    }

    // MARK: - Bindings

    private func bind() {
        // @Published fires before the new value is stored, and these read
        // the document back, so they run on the next turn of the main loop.
        doc.$episode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] episode in self?.episodeChanged(episode) }
            .store(in: &cancellables)
        doc.$hasUnsavedChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateSubtitle() }
            .store(in: &cancellables)
        doc.$waveformLevels
            .sink { [weak self] levels in self?.transportBar.timeline.levels = levels }
            .store(in: &cancellables)
        editor.$selectedChapterIDs
            .sink { [weak self] ids in self?.transportBar.timeline.selectedChapterIDs = ids }
            .store(in: &cancellables)

        // Playback: only the clock, the playhead, and (when they change) the
        // playing transcript line and chapter. Nothing else hears the tick.
        player.clock.$time
            .sink { [weak self] time in self?.playbackTick(time) }
            .store(in: &cancellables)
        player.$isPlaying
            .sink { [weak self] playing in self?.playStateChanged(playing) }
            .store(in: &cancellables)
        player.$source
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTransport() }
            .store(in: &cancellables)
        player.$playbackRate
            .sink { [weak self] rate in self?.transportBar.setRate(rate) }
            .store(in: &cancellables)

        // Long jobs show in the toolbar, throttled to a few updates a second.
        let jobs = Publishers.CombineLatest4(
            Publishers.CombineLatest4(doc.$isConverting, doc.$conversionProgress, doc.$isAwaitingRemoteAudio, doc.$isReencoding),
            Publishers.CombineLatest(doc.$transcriptionState, doc.$transcriptionProgress),
            Publishers.CombineLatest(doc.$magicChaptersState, doc.$magicChaptersProgress),
            Publishers.CombineLatest3(doc.$isEnhancing, doc.$enhancementProgress, doc.$enhancementStepLabel))
        jobs.throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.updateActivity() }
            .store(in: &cancellables)

        // A send to Birchcast shows in the same capsule.
        let documentID = doc.id
        BirchcastPublisher.shared.$jobs
            .map { $0[documentID] }
            .removeDuplicates()
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.updateActivity() }
            .store(in: &cancellables)

        doc.$magicChaptersState
            .removeDuplicates()
            .sink { [weak self] state in self?.magicStateChanged(state) }
            .store(in: &cancellables)
        doc.$transcriptionState
            .removeDuplicates()
            .sink { [weak self] state in self?.transcriptionStateChanged(state) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .audioFileWillBeReplaced)
            .sink { [weak self] note in
                guard let self, note.object as? UUID == self.doc.id, self.isPlayerOnThisEpisode else { return }
                self.player.stop()
            }
            .store(in: &cancellables)
    }

    private var window: NSWindow? { isViewLoaded ? view.window : nil }

    /// Called by the main window each time this episode is selected.
    func becameCurrent() {
        // Siri, Spotlight and the inbox follow the selected episode.
        app.appState.selectDocument(id: doc.id)
        updateSubtitle()
        updateActivity()
        refreshTransport()
    }

    /// The main window closed, or another episode took this one's place.
    func suspend() {
        guard isPlayerOnThisEpisode else { return }
        savePlaybackPosition()
        doc.pushPlaybackPositionNow()
    }

    /// The episode is leaving the library.
    func tearDown() {
        positionTimer?.invalidate()
        positionTimer = nil
        cancellables.removeAll()
    }

    private func episodeChanged(_ episode: Episode?) {
        updateSubtitle()
        transportBar.timeline.duration = episode?.duration ?? 0
        transportBar.timeline.chapters = episode?.chapters ?? []
        if isPlayerOnThisEpisode, let episode {
            player.updateChapters(episode.chapters)
        }
        refreshTransport()
    }

    private var windowTitle: String {
        if let title = doc.episode?.title, !title.isEmpty { return title }
        return doc.isConverting ? "Converting\u{2026}" : "Untitled Episode"
    }

    /// Title, subtitle and the edited dot belong to whichever episode is shown.
    private func updateSubtitle() {
        guard isCurrent, let window else { return }
        window.title = windowTitle
        window.representedURL = nil
        window.isDocumentEdited = doc.hasUnsavedChanges
        var parts: [String] = []
        if let show = doc.episode?.showName, !show.isEmpty { parts.append(show) }
        if doc.hasUnsavedChanges {
            parts.append("Edited")
        } else if let lastExportName {
            parts.append("Exported \(lastExportName)")
        }
        window.subtitle = parts.joined(separator: " \u{00B7} ")
    }

    // MARK: - Player

    var isPlayerOnThisEpisode: Bool {
        player.source == .document(doc.id)
    }

    private var currentTime: TimeInterval {
        isPlayerOnThisEpisode ? player.currentTime : doc.savedPlaybackPosition
    }

    /// Hands the shared player this episode's audio if it has something else.
    /// Opening a window never does this; pressing play or seeking does.
    @discardableResult
    private func claimPlayer() -> Bool {
        guard let episode = doc.episode, let url = episode.sourceURL,
              !doc.isConverting, !doc.isAwaitingRemoteAudio else { return false }
        if isPlayerOnThisEpisode { return true }
        app.feedPlayback.stop(using: player)
        // Another episode window loses the player: keep its place.
        if case .document(let otherID) = player.source, let other = app.episodeControllers[otherID] {
            other.savePlaybackPosition()
        }
        player.loadAudio(from: url, source: .document(doc.id))
        player.setTrackInfo(title: episode.title, showName: episode.showName, artwork: episode.artwork, chapters: episode.chapters)
        if doc.savedPlaybackPosition > 0 { player.seek(to: doc.savedPlaybackPosition) }
        return true
    }

    private func playbackTick(_ time: TimeInterval) {
        guard isPlayerOnThisEpisode else { return }
        transportBar.update(time: time, duration: max(player.duration, doc.episode?.duration ?? 0))
        transcriptVC.setPlayhead(time, isPlaying: player.isPlaying)
        chaptersVC.setPlayingChapter(chapter(at: time)?.id)
    }

    private func refreshTransport() {
        let time = currentTime
        transportBar.update(time: time, duration: doc.episode?.duration ?? 0)
        transportBar.setPlaying(isPlayerOnThisEpisode && player.isPlaying)
        transcriptVC.setPlayhead(time, isPlaying: false)
        chaptersVC.setPlayingChapter(isPlayerOnThisEpisode ? chapter(at: time)?.id : nil)
    }

    private func playStateChanged(_ playing: Bool) {
        transportBar.setPlaying(isPlayerOnThisEpisode && playing)
        positionTimer?.invalidate()
        positionTimer = nil
        guard isPlayerOnThisEpisode else { return }
        if playing {
            positionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.savePlaybackPosition() }
            }
        } else {
            savePlaybackPosition()
            doc.pushPlaybackPositionNow()
        }
    }

    func savePlaybackPosition() {
        guard isPlayerOnThisEpisode else { return }
        doc.savePlaybackPosition(player.currentTime)
    }

    private func chapter(at time: TimeInterval) -> Chapter? {
        editor.chapters.last { $0.startTime <= time + 0.05 }
    }

    func playFrom(_ time: TimeInterval) {
        guard claimPlayer() else { NSSound.beep(); return }
        player.seekAndPlay(to: time)
    }

    private func seek(to time: TimeInterval) {
        guard claimPlayer() else { return }
        player.seek(to: time)
        playbackTick(time)
    }

    /// The playhead minus the reaction-time offset from Settings, the same
    /// rule the classic editor and the Add Chapter shortcut use.
    private var timeForNewChapter: TimeInterval {
        let offset = TimeInterval(UserDefaults.standard.integer(forKey: Self.chapterOffsetKey))
        let playing = isPlayerOnThisEpisode && player.isPlaying
        return max(0, currentTime - (playing ? offset : 0))
    }

    // MARK: - Bare keys

    func handleBareKey(_ event: NSEvent) -> Bool {
        guard doc.hasEpisode, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let shift = event.modifierFlags.contains(.shift)
        let handled: Set<String> = [" ", "m", "j", "k", "l"]
        // A held key would add a stack of chapters or flicker playback.
        if event.isARepeat { return handled.contains(key) && (key == " " || !shift) }
        switch key {
        case " ": togglePlayback(nil)
        case "m" where !shift: addChapterAtPlayhead(nil)
        case "j" where !shift: shuttleBack(nil)
        case "k" where !shift: shuttlePause(nil)
        case "l" where !shift: shuttleForward(nil)
        default: return false
        }
        return true
    }

    // MARK: - TransportBarDelegate / TimelineDelegate

    func transportTogglePlay() { togglePlayback(nil) }
    func transportSkip(by seconds: TimeInterval) { seek(to: max(0, currentTime + seconds)) }
    func transportPreviousChapter() { previousChapter(nil) }
    func transportNextChapter() { nextChapter(nil) }
    func transportAddChapter() { addChapterAtPlayhead(nil) }
    func transportSetRate(_ rate: Float) { player.playbackRate = rate }
    func timelineSeek(to time: TimeInterval) { seek(to: time) }
    func timelineMoveChapter(_ id: UUID, to time: TimeInterval) { editor.setStart(id, time) }
    func timelineSelectChapter(_ id: UUID) { editor.selectedChapterIDs = [id] }

    // MARK: - ChaptersViewControllerDelegate

    func chaptersPlay(from time: TimeInterval) { playFrom(time) }
    func chaptersSetStartToPlayhead() { setChapterStartToPlayhead(nil) }
    var chaptersPlayheadTime: TimeInterval { currentTime }

    // MARK: - TranscriptViewControllerDelegate

    func transcriptPlay(from time: TimeInterval) { playFrom(time) }
    func transcriptAddChapter(at time: TimeInterval) {
        let id = editor.addChapter(at: time)
        editor.renameRequests.send(id)
    }
    func transcriptMoveSelectedChapter(to time: TimeInterval) {
        guard let chapter = editor.singleSelectedChapter else { return }
        editor.setStart(chapter.id, time)
    }
    func transcriptMoveChapter(_ id: UUID, to time: TimeInterval) {
        editor.setStart(id, time)
    }
    var transcriptCanMoveSelectedChapter: Bool { editor.singleSelectedChapter != nil }
    func transcriptGenerate() { generateTranscript(nil) }
    func transcriptImport() { importTranscript(nil) }
    func transcriptCancel() { cancelTranscription(nil) }

    // MARK: - Toolbar activity

    /// Jobs with no other place to show progress. Transcription shows its
    /// progress and Cancel in the transcript pane instead.
    private func updateActivity() {
        let d = doc
        if d.isConverting {
            // Only a re-encode can be cancelled: it still has the audio it
            // started with. A first conversion has nothing to fall back to.
            activity?.show(d.isReencoding ? "Converting audio" : "Converting to MP3",
                           progress: d.conversionProgress, cancellable: d.isReencoding)
        } else if d.isAwaitingRemoteAudio {
            activity?.show("Downloading from iCloud", progress: nil, cancellable: false)
        } else if d.isEnhancing {
            activity?.show(d.enhancementStepLabel.isEmpty ? "Enhancing audio" : d.enhancementStepLabel,
                          progress: d.enhancementProgress, cancellable: true)
        } else if d.magicChaptersState == .generating {
            activity?.show("Generating chapters", progress: d.magicChaptersProgress, cancellable: true)
        } else if isExporting {
            activity?.show("Exporting MP3", progress: nil, cancellable: false)
        } else if let job = BirchcastPublisher.shared.jobs[d.id] {
            activity?.show(job.label, progress: job.progress, cancellable: true)
        } else {
            activity?.hide()
        }
    }

    func cancelCurrentJob() {
        if doc.isReencoding { doc.cancelConversion() }
        else if doc.isEnhancing { doc.cancelEnhancement() }
        else if doc.magicChaptersState == .generating { doc.cancelMagicChapters() }
        else if BirchcastPublisher.shared.isSending(doc.id) { BirchcastPublisher.shared.cancel(doc.id) }
    }

    // MARK: - Jobs: state changes

    private func magicStateChanged(_ state: MagicChaptersState) {
        switch state {
        case .completed:
            // The editor records the undo step itself, window or no window.
            break
        case .failed(let message):
            let alert = NSAlert()
            alert.messageText = "Couldn\u{2019}t generate chapters"
            alert.informativeText = message
            presentAlert(alert) { _ in self.doc.resetMagicChaptersState() }
        case .idle, .generating:
            break
        }
    }

    private func transcriptionStateChanged(_ state: TranscriptionState) {
        guard case .failed(let message) = state else { return }
        let alert = NSAlert()
        alert.messageText = "Transcription failed"
        alert.informativeText = message
        presentAlert(alert) { [weak self] _ in
            guard let self else { return }
            self.doc.transcriptionState = self.doc.generatedSubtitles.isEmpty ? .idle : .completed
        }
    }

    private func presentAlert(_ alert: NSAlert, completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { completion?($0) }
        } else {
            completion?(alert.runModal())
        }
    }

    private func confirm(_ title: String, _ detail: String, button: String, destructive: Bool = false, then action: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        if destructive { alert.buttons.first?.hasDestructiveAction = true }
        presentAlert(alert) { if $0 == .alertFirstButtonReturn { action() } }
    }

    private var audioIsReady: Bool {
        doc.episode?.sourceURL != nil && !doc.isConverting && !doc.isAwaitingRemoteAudio
    }

    private var hasTranscript: Bool { !doc.generatedSubtitles.isEmpty }
    private var isTranscribing: Bool { doc.transcriptionState == .transcribing }
    private var isExporting = false

    // MARK: - Menu validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let hasEpisode = doc.hasEpisode
        let hasSelection = !editor.selectedChapterIDs.isEmpty
        let single = editor.singleSelectedChapter != nil
        switch item.action {
        case #selector(exportMP3(_:)):
            return hasEpisode && audioIsReady && !doc.isEnhancing && !isExporting
        case #selector(sendToBirchcast(_:)):
            item.title = BirchcastPublisher.shared.sendTitle(for: doc) + "\u{2026}"
            return BirchcastAccount.shared.isConnected && hasEpisode && audioIsReady
                && !doc.isEnhancing && !isExporting && !BirchcastPublisher.shared.isSending(doc.id)
        case #selector(openBirchcastDraft(_:)):
            return BirchcastPublisher.shared.draftURL(for: doc) != nil
        case #selector(removeEpisodeFromLibrary(_:)):
            return hasEpisode
        case #selector(copyChaptersAsText(_:)):
            return !editor.chapters.isEmpty
        case #selector(findInTranscript(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)):
            return hasTranscript
        case #selector(addChapterAtPlayhead(_:)), #selector(addChapterWithPrompt(_:)):
            return hasEpisode && !editor.isLocked
        case #selector(playSelectedChapter(_:)):
            return single
        case #selector(renameChapter(_:)), #selector(editChapterLink(_:)), #selector(setChapterStartToPlayhead(_:)):
            return single && !editor.isLocked
        case #selector(nudgeEarlier(_:)), #selector(nudgeLater(_:)), #selector(nudgeEarlierFine(_:)), #selector(nudgeLaterFine(_:)),
             #selector(deleteSelectedChapters(_:)):
            return hasSelection && !editor.isLocked
        case #selector(generateChaptersWithAI(_:)):
            if !hasTranscript { item.toolTip = "Needs a transcript first" }
            else if let reason = MagicChapterService.isAvailable ? nil : MagicChapterService.unavailableReason { item.toolTip = reason }
            else { item.toolTip = "Builds chapters from the transcript" }
            return hasTranscript && !isTranscribing && doc.magicChaptersState != .generating && MagicChapterService.isAvailable
        case #selector(importChaptersFromText(_:)):
            return hasEpisode && !editor.isLocked
        case #selector(generateTranscript(_:)):
            item.title = hasTranscript ? "Regenerate Transcript\u{2026}" : "Generate Transcript"
            // Command+Shift+S makes a transcript when there is none and saves
            // it as SRT once there is, as it always has.
            item.keyEquivalent = hasTranscript ? "t" : "s"
            item.keyEquivalentModifierMask = hasTranscript ? [.command, .option] : [.command, .shift]
            return audioIsReady && !isTranscribing
        case #selector(cancelTranscription(_:)):
            return isTranscribing
        case #selector(importTranscript(_:)):
            return hasEpisode && !isTranscribing
        case #selector(saveTranscriptSRT(_:)):
            item.keyEquivalent = hasTranscript ? "s" : ""
            item.keyEquivalentModifierMask = hasTranscript ? [.command, .shift] : []
            return hasTranscript && !isTranscribing
        case #selector(saveTranscriptVTT(_:)):
            return hasTranscript && !isTranscribing
        case #selector(enhanceAudio(_:)):
            return audioIsReady && !doc.isEnhancing && AudioEnhancementService.isAvailable
        case #selector(cancelEnhancement(_:)):
            return doc.isEnhancing
        case #selector(convertAudio(_:)):
            return audioIsReady && !doc.isEnhancing
        case #selector(cancelConversion(_:)):
            return doc.isReencoding
        case #selector(revertAudio(_:)):
            return doc.canRevertEnhancement && !doc.isEnhancing && audioIsReady
        case #selector(togglePlayback(_:)):
            item.title = isPlayerOnThisEpisode && player.isPlaying ? "Pause" : "Play"
            return audioIsReady
        case #selector(shuttleBack(_:)), #selector(shuttlePause(_:)), #selector(shuttleForward(_:)),
             #selector(skipBack(_:)), #selector(skipForward(_:)):
            return audioIsReady
        case #selector(previousChapter(_:)), #selector(nextChapter(_:)):
            return audioIsReady && !editor.chapters.isEmpty
        case #selector(setPlaybackSpeed(_:)):
            item.state = Int(player.playbackRate * 100) == item.tag ? .on : .off
            return true
        case #selector(toggleInspectorPane(_:)):
            item.title = inspectorItem.isCollapsed ? "Show Inspector" : "Hide Inspector"
            return true
        default:
            return true
        }
    }

    // MARK: - File

    /// Saves any text still being typed (a chapter field, the inspector,
    /// the header) into the episode. Fields save when they lose the
    /// keyboard, so this takes it away from them.
    func commitPendingEdits() {
        guard isViewLoaded, let window = view.window else { return }
        chaptersVC.commitPendingEdit()
        if window.firstResponder is NSText { window.makeFirstResponder(nil) }
    }

    @objc func exportMP3(_ sender: Any?) {
        // The export must match the screen: save what is being typed first,
        // and give the fields a turn to hand it over.
        commitPendingEdits()
        DispatchQueue.main.async { [weak self] in self?.beginExport() }
    }

    /// The same review sheet as Export MP3, opened with Birchcast as the
    /// default button.
    @objc func sendToBirchcast(_ sender: Any?) {
        commitPendingEdits()
        DispatchQueue.main.async { [weak self] in self?.beginExport(forBirchcast: true) }
    }

    @objc func openBirchcastDraft(_ sender: Any?) {
        if let url = BirchcastPublisher.shared.draftURL(for: doc) { NSWorkspace.shared.open(url) }
    }

    private func beginExport(forBirchcast: Bool = false) {
        guard let episode = doc.episode, let window else { return }
        if doc.isConverting { return app.showError("Please wait for audio conversion to complete.", in: window) }
        if doc.isAwaitingRemoteAudio { return app.showError("Please wait for the audio to finish downloading from iCloud.", in: window) }
        if doc.isEnhancing { return app.showError("Please wait for audio enhancement to complete.", in: window) }

        // Review what goes into the file first, like the classic export
        // summary: artwork, title, show, every chapter with its image and
        // link, and any problems.
        var hostRef: NSViewController?
        // Offered once an account is connected, and not while a send is
        // already running for this episode.
        var birchcast: ExportReviewSheet.BirchcastOption?
        if BirchcastAccount.shared.isConnected, !BirchcastPublisher.shared.isSending(doc.id) {
            birchcast = .init(title: BirchcastPublisher.shared.sendTitle(for: doc), isDefault: forBirchcast) { [weak self] in
                hostRef?.dismiss(nil)
                hostRef = nil
                // Let the review sheet finish closing before anything else opens.
                DispatchQueue.main.async { self?.startBirchcastSend() }
            }
        }
        let sheet = ExportReviewSheet(episode: episode, birchcast: birchcast) { [weak self] export in
            hostRef?.dismiss(nil)
            hostRef = nil
            guard export, let self, let episode = self.doc.episode else { return }
            // Let the review sheet finish closing before the save panel opens.
            DispatchQueue.main.async { self.chooseExportDestination(for: episode) }
        }
        let host = NSHostingController(rootView: sheet)
        hostRef = host
        presentAsSheet(host)
    }

    private func chooseExportDestination(for episode: Episode) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mp3]
        panel.canCreateDirectories = true
        // Colons and slashes cannot go in a Mac file name (the panel shows a
        // colon as a slash), so "142: Title" is suggested as "142 - Title".
        let base = (doc.originalFileName ?? episode.title)
            .replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespaces)
        panel.nameFieldStringValue = (base.isEmpty ? "Episode" : base) + ".mp3"
        panel.message = "\(episode.chapters.count) chapter\(episode.chapters.count == 1 ? "" : "s") will be written into the MP3."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.writeExport(to: url)
        }
    }

    private func writeExport(to url: URL) {
        guard !isExporting, let episode = doc.episode else { return }
        isExporting = true
        updateActivity()
        // The write copies the whole audio file and reads it back to check
        // it, so it runs off the main thread. It is staged beside the
        // destination and moved into place only once it has verified: a
        // failed export leaves nothing under the name the user chose.
        Task { [weak self] in
            var failure: Error?
            do {
                try await ID3Service.export(episode, replacingItemAt: url)
            } catch {
                failure = error
            }
            guard let self else { return }
            self.isExporting = false
            self.updateActivity()
            if let failure {
                self.app.showError("Failed to export: \(failure.localizedDescription)", in: self.window)
                return
            }
            self.doc.hasUnsavedChanges = false
            self.doc.saveSession()
            self.lastExportName = url.lastPathComponent
            self.updateSubtitle()
            self.toast.show("Exported \(url.lastPathComponent)", over: self.splitViewController.view)
        }
    }

    // MARK: - Birchcast

    private var linkedShow: Show? {
        doc.showID.flatMap { app.appState.showStore.show(id: $0) }
    }

    /// Works out which Birchcast show the draft goes to, asking only when
    /// it cannot tell, then sends.
    private func startBirchcastSend() {
        let publisher = BirchcastPublisher.shared
        guard !publisher.isSending(doc.id) else { return }
        let linkedShow = self.linkedShow
        Task { [weak self] in
            guard let self else { return }
            do {
                switch try await publisher.destination(for: self.doc, linkedShow: linkedShow) {
                case .show(let slug):
                    self.runBirchcastSend(toShow: slug, linkedShow: linkedShow)
                case .choose(let shows):
                    self.chooseBirchcastShow(from: shows, linkedShow: linkedShow)
                }
            } catch {
                self.showBirchcastFailure(error)
            }
        }
    }

    #if DEBUG
    /// Demo mode's way to run a send from a script.
    func sendToBirchcastWithoutReview() { startBirchcastSend() }
    #endif

    private func chooseBirchcastShow(from shows: [BirchcastShow], linkedShow: Show?) {
        var hostRef: NSViewController?
        let picker = BirchcastShowPicker(shows: shows, linkedShowTitle: linkedShow?.title) { [weak self] show in
            hostRef?.dismiss(nil)
            hostRef = nil
            guard let show else { return }
            DispatchQueue.main.async { self?.runBirchcastSend(toShow: show.slug, linkedShow: linkedShow) }
        }
        let host = NSHostingController(rootView: picker)
        hostRef = host
        presentAsSheet(host)
    }

    private func runBirchcastSend(toShow slug: String, linkedShow: Show?) {
        BirchcastPublisher.shared.send(doc, toShow: slug, linkedShow: linkedShow) { [weak self] result in
            guard let self else { return }
            self.updateActivity()
            switch result {
            case .success(let outcome):
                self.doc.hasUnsavedChanges = false
                self.doc.saveSession()
                let alert = NSAlert()
                alert.messageText = outcome.title
                alert.informativeText = outcome.message
                alert.addButton(withTitle: "Open in Birchcast")
                alert.addButton(withTitle: "Done")
                self.presentAlert(alert) { response in
                    if response == .alertFirstButtonReturn { NSWorkspace.shared.open(outcome.episodeURL) }
                }
            case .failure(let error):
                self.showBirchcastFailure(error)
            }
        }
        updateActivity()
    }

    private func showBirchcastFailure(_ error: Error) {
        // Cancelled from the capsule: nothing to report.
        if error is CancellationError { return }
        let alert = NSAlert()
        alert.messageText = "Couldn't send to Birchcast"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        presentAlert(alert)
    }

    @objc func removeEpisodeFromLibrary(_ sender: Any?) {
        // With several episodes highlighted in the sidebar, the menu item
        // removes all of them.
        let selected = app.selectedLibraryDocuments
        if selected.count > 1, selected.contains(where: { $0 === doc }) {
            app.confirmRemoveFromLibrary(selected)
        } else {
            app.confirmRemoveFromLibrary(doc)
        }
    }

    // MARK: - Edit

    @objc func copyChaptersAsText(_ sender: Any?) {
        let chapters = editor.chapters
        guard !chapters.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(EpisodeEditor.chaptersAsText(chapters), forType: .string)
        showCopiedConfirmation(chapters.count)
    }

    private func showCopiedConfirmation(_ count: Int) {
        toast.show("Copied \(count) chapter\(count == 1 ? "" : "s") to the clipboard", over: splitViewController.view)
    }

    @objc func findInTranscript(_ sender: Any?) { transcriptVC.beginFind() }
    @objc func findNext(_ sender: Any?) { transcriptVC.findNext() }
    @objc func findPrevious(_ sender: Any?) { transcriptVC.findPrevious() }

    // MARK: - Chapter

    /// M: with the transcript's cursor on a line, add there; otherwise at the
    /// playhead. The new chapter's title opens for typing straight away.
    @objc func addChapterAtPlayhead(_ sender: Any?) {
        commitPendingEdits()
        let time: TimeInterval
        if transcriptVC.isFocused, let lineTime = transcriptVC.selectedLineTime {
            time = lineTime
        } else {
            time = timeForNewChapter
        }
        let id = editor.addChapter(at: time)
        chaptersVC.focus()
        editor.renameRequests.send(id)
    }

    /// Add Chapter… (Command+Return): a time and a title typed in one step.
    @objc func addChapterWithPrompt(_ sender: Any?) {
        commitPendingEdits()
        var hostRef: NSViewController?
        let sheet = AddChapterSheet(
            initialTime: timeForNewChapter,
            duration: editor.duration,
            onAdd: { [weak self] time, title in
                guard let self, !self.editor.isLocked else { return false }
                self.editor.addChapter(at: time, title: title)
                return true
            },
            onDone: { [weak self] in
                hostRef?.dismiss(nil)
                hostRef = nil
                self?.chaptersVC.focus()
            }
        )
        let host = NSHostingController(rootView: sheet)
        hostRef = host
        presentAsSheet(host)
    }

    @objc func renameChapter(_ sender: Any?) { chaptersVC.renameSelected() }
    @objc func editChapterLink(_ sender: Any?) { chaptersVC.editLinkOfSelected() }

    @objc func playSelectedChapter(_ sender: Any?) {
        if let chapter = editor.singleSelectedChapter { playFrom(chapter.startTime) }
    }

    @objc func setChapterStartToPlayhead(_ sender: Any?) {
        guard let chapter = editor.singleSelectedChapter else { return }
        editor.setStart(chapter.id, currentTime)
    }

    @objc func nudgeEarlier(_ sender: Any?) { nudge(-1) }
    @objc func nudgeLater(_ sender: Any?) { nudge(1) }
    @objc func nudgeEarlierFine(_ sender: Any?) { nudge(-0.1) }
    @objc func nudgeLaterFine(_ sender: Any?) { nudge(0.1) }

    /// Moves the selection and plays a short preview from the new start, so
    /// you hear where the chapter now begins.
    private func nudge(_ delta: TimeInterval) {
        let ids = editor.selectedChapterIDs
        guard !ids.isEmpty else { return }
        editor.nudge(ids, by: delta)
        if ids.count == 1, let chapter = editor.chapters.first(where: { ids.contains($0.id) }) {
            playFrom(chapter.startTime)
        }
    }

    @objc func deleteSelectedChapters(_ sender: Any?) {
        editor.deleteChapters(editor.selectedChapterIDs)
    }

    @objc func generateChaptersWithAI(_ sender: Any?) {
        let start = { [weak self] in
            guard let self else { return }
            self.doc.generateMagicChapters()
        }
        if editor.chapters.isEmpty {
            start()
        } else {
            confirm("Replace your chapters with AI chapters?",
                    "Chapterize will build new chapters from the transcript. You can undo this with \u{2318}Z.",
                    button: "Generate", then: start)
        }
    }

    @objc func importChaptersFromText(_ sender: Any?) {
        let initial = NSPasteboard.general.string(forType: .string).flatMap {
            TextChapterService.previewChapters(from: $0).isEmpty ? nil : $0
        } ?? ""
        var hostRef: NSViewController?
        let sheet = TextImportSheet(initialText: initial, hasChapters: !editor.chapters.isEmpty) { [weak self] chapters, replace in
            if let chapters, let self {
                if replace {
                    self.editor.replaceAll(chapters, action: "Import Chapters")
                } else {
                    self.editor.commit(self.editor.chapters + chapters, action: "Import Chapters")
                }
            }
            hostRef?.dismiss(nil)
            hostRef = nil
        }
        let host = NSHostingController(rootView: sheet)
        hostRef = host
        presentAsSheet(host)
    }

    @objc func deleteChapter(_ sender: Any?) { deleteSelectedChapters(sender) }

    // MARK: - Transcript

    @objc func generateTranscript(_ sender: Any?) {
        if hasTranscript {
            confirm("Replace the transcript?", "Starting over clears the current transcript while the new one is made. This takes a few minutes.",
                    button: "Regenerate") { [weak self] in self?.doc.startBackgroundTranscription() }
        } else {
            doc.startBackgroundTranscription()
        }
    }

    @objc func cancelTranscription(_ sender: Any?) { doc.cancelTranscription() }

    @objc func importTranscript(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt"), UTType(filenameExtension: "vtt")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.message = hasTranscript ? "The imported file replaces the current transcript." : ""
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.importSubtitles(from: url)
        }
    }

    private func importSubtitles(from url: URL) {
        if url.pathExtension.lowercased() == "vtt" {
            // DocumentState imports SRT; convert VTT cue timings first.
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                app.showError("Chapterize could not read \(url.lastPathComponent). Check that it is a plain text VTT file.", in: window)
                return
            }
            let srt = Self.srtFromVTT(text)
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
            try? srt.write(to: temp, atomically: true, encoding: .utf8)
            doc.importSRTFile(from: temp)
            try? FileManager.default.removeItem(at: temp)
        } else {
            doc.importSRTFile(from: url)
        }
    }

    /// WEBVTT cues use "." for milliseconds and allow hour-less times; SRT
    /// wants "HH:MM:SS,mmm". Header and notes are dropped.
    static func srtFromVTT(_ vtt: String) -> String {
        var output: [String] = []
        var index = 1
        let blocks = vtt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timingIndex].components(separatedBy: "-->")
            guard parts.count == 2 else { continue }
            func fix(_ raw: String) -> String {
                var t = raw.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
                if t.split(separator: ":").count == 2 { t = "00:" + t }
                return t.replacingOccurrences(of: ".", with: ",")
            }
            let text = lines[(timingIndex + 1)...].joined(separator: "\n")
            guard !text.isEmpty else { continue }
            output.append("\(index)\n\(fix(parts[0])) --> \(fix(parts[1]))\n\(text)")
            index += 1
        }
        return output.joined(separator: "\n\n") + "\n"
    }

    @objc func saveTranscriptSRT(_ sender: Any?) { saveTranscript(vtt: false) }
    @objc func saveTranscriptVTT(_ sender: Any?) { saveTranscript(vtt: true) }

    private func saveTranscript(vtt: Bool) {
        guard let window, hasTranscript else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: vtt ? "vtt" : "srt") ?? .plainText]
        // Colons and slashes cannot go in a Mac file name, as for the MP3.
        let base = (doc.srtFilename as NSString).deletingPathExtension
            .replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespaces)
        panel.nameFieldStringValue = (base.isEmpty ? "Transcript" : base) + (vtt ? ".vtt" : ".srt")
        let subtitles = doc.generatedSubtitles
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let text = vtt ? subtitles.toVTTString() : subtitles.toSRTString()
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self?.app.showError("Couldn\u{2019}t save the transcript: \(error.localizedDescription)", in: self?.window)
            }
        }
    }

    // MARK: - Audio

    @objc func enhanceAudio(_ sender: Any?) {
        let key = "hasSeenEnhanceAudioIntro"
        if UserDefaults.standard.bool(forKey: key) {
            doc.enhanceAudio()
        } else {
            confirm("Enhance Audio", "This normalizes the episode\u{2019}s volume and reduces background noise. It takes a few minutes, and you can revert to the original audio at any time.",
                    button: "Enhance") { [weak self] in
                UserDefaults.standard.set(true, forKey: key)
                self?.doc.enhanceAudio()
            }
        }
    }

    @objc func cancelEnhancement(_ sender: Any?) { doc.cancelEnhancement() }

    @objc func revertAudio(_ sender: Any?) {
        confirm("Revert to the original audio?", "This puts back the audio from before it was enhanced or converted.",
                button: "Revert") { [weak self] in self?.doc.revertEnhancement() }
    }

    /// Asks for a quality, then encodes the episode's audio again at it.
    @objc func convertAudio(_ sender: Any?) {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for quality in MP3Quality.allCases {
            popup.addItem(withTitle: "\(quality.displayLabel) (\(quality.description))")
            popup.lastItem?.tag = quality.rawValue
        }
        popup.selectItem(withTag: MP3Quality.current.rawValue)
        popup.sizeToFit()

        let alert = NSAlert()
        alert.messageText = "Convert Audio"
        alert.informativeText = "This encodes the episode\u{2019}s audio again at the quality you pick. A lower bitrate makes a smaller file. You can revert to the original audio at any time."
        alert.accessoryView = popup
        alert.addButton(withTitle: "Convert")
        alert.addButton(withTitle: "Cancel")
        presentAlert(alert) { [weak self] response in
            guard response == .alertFirstButtonReturn,
                  let quality = MP3Quality(rawValue: popup.selectedTag()) else { return }
            self?.doc.convertAudio(to: quality)
        }
    }

    @objc func cancelConversion(_ sender: Any?) { doc.cancelConversion() }

    // MARK: - Playback

    @objc func togglePlayback(_ sender: Any?) {
        if isPlayerOnThisEpisode {
            player.togglePlayPause()
        } else if claimPlayer() {
            player.play()
        } else {
            NSSound.beep()
        }
    }

    @objc func shuttleBack(_ sender: Any?) {
        guard claimPlayer() else { return }
        player.seek(to: max(0, player.currentTime - 5))
    }

    @objc func shuttlePause(_ sender: Any?) {
        guard isPlayerOnThisEpisode else { return }
        player.pause()
        player.playbackRate = 1
    }

    /// L plays; pressing it again while playing steps up the speed.
    @objc func shuttleForward(_ sender: Any?) {
        guard claimPlayer() else { return }
        if player.isPlaying {
            let rates = AudioPlayerService.supportedPlaybackRates
            if let next = rates.first(where: { $0 > player.playbackRate }) { player.playbackRate = next }
        } else {
            player.play()
        }
    }

    @objc func skipBack(_ sender: Any?) { seek(to: max(0, currentTime - 15)) }
    @objc func skipForward(_ sender: Any?) { seek(to: currentTime + 30) }

    @objc func previousChapter(_ sender: Any?) {
        guard claimPlayer() else { return }
        player.skipToPreviousChapter(chapters: editor.chapters)
    }

    @objc func nextChapter(_ sender: Any?) {
        guard claimPlayer() else { return }
        player.skipToNextChapter(chapters: editor.chapters)
    }

    @objc func setPlaybackSpeed(_ sender: NSMenuItem) {
        player.playbackRate = Float(sender.tag) / 100
    }

    // MARK: - View

    @objc func toggleInspectorPane(_ sender: Any?) {
        inspectorItem.animator().isCollapsed.toggle()
    }

    // MARK: - Drops

    private func handleDrop(_ urls: [URL]) -> Bool {
        let subtitles = urls.filter { ["srt", "vtt"].contains($0.pathExtension.lowercased()) }
        if let first = subtitles.first, doc.hasEpisode {
            if hasTranscript {
                confirm("Replace the transcript?", "\u{201C}\(first.lastPathComponent)\u{201D} will replace the current transcript.",
                        button: "Replace") { [weak self] in self?.importSubtitles(from: first) }
            } else {
                importSubtitles(from: first)
            }
            return true
        }
        let audio = urls.filter { MacApp.audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else { return false }
        app.importAudio(urls: audio)
        return true
    }
}

// MARK: - Activity toolbar item

/// Progress for the job that is running, with Cancel. Collapses to nothing
/// when idle so the toolbar never changes shape for a finished job.
final class ActivityToolbarView: NSView {
    var onCancel: (() -> Void)?
    /// The toolbar item holding this view. Hidden outright when nothing is
    /// running, so no empty capsule is left in the toolbar.
    weak var toolbarItem: NSToolbarItem? {
        didSet { toolbarItem?.isHidden = isHidden }
    }
    private let indicator = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let cancel = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.minValue = 0
        indicator.maxValue = 1
        // Steady digits, so the capsule does not twitch as the percentage ticks.
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        cancel.contentTintColor = .secondaryLabelColor
        cancel.isBordered = false
        cancel.toolTip = "Cancel"
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        let stack = NSStackView(views: [indicator, label, cancel])
        stack.spacing = 6
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
            widthAnchor.constraint(lessThanOrEqualToConstant: 280),
        ])
        hide()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, progress: Double?, cancellable: Bool) {
        isHidden = false
        toolbarItem?.isHidden = false
        if let progress {
            indicator.isIndeterminate = false
            indicator.doubleValue = max(0.02, progress)
            label.stringValue = "\(text) \(Int(progress * 100))%"
        } else {
            indicator.isIndeterminate = true
            indicator.startAnimation(nil)
            label.stringValue = text + "\u{2026}"
        }
        cancel.isHidden = !cancellable
        setAccessibilityLabel(label.stringValue)
    }

    func hide() {
        indicator.stopAnimation(nil)
        isHidden = true
        toolbarItem?.isHidden = true
    }

    @objc private func cancelPressed() { onCancel?() }
}

// MARK: - Drop target

final class DropTargetView: NSView {
    var onDrop: (([URL]) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return onDrop?(urls) ?? false
    }
}
// MARK: - Confirmation toast

/// A short confirmation that floats over the editor, for actions with no
/// other visible result (copying to the clipboard, a finished export). It
/// lives in a small child window so the editor's panes can never draw on
/// top of it.
final class ToastView {
    private let hud = ToastHUD()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    /// Shows the message centered over `view` for about two seconds.
    /// Showing again restarts the timer.
    func show(_ message: String, over view: NSView) {
        guard let parent = view.window else { return }
        hud.label.stringValue = message
        let panel = self.panel ?? makePanel()
        let size = hud.fittingSize
        let center = parent.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        panel.setFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                              width: size.width, height: size.height), display: true)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        hideWork?.cancel()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
            panel.animator().alphaValue = 1
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        let work = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak panel] in
                guard let panel, panel.alphaValue == 0 else { return }
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        // The system HUD blur behind the dark fill keeps the text readable
        // over anything in the editor.
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.maskImage = Self.roundedMask(radius: 14)
        hud.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(hud)
        NSLayoutConstraint.activate([
            hud.topAnchor.constraint(equalTo: blur.topAnchor),
            hud.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            hud.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            hud.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
        ])
        panel.contentView = blur
        self.panel = panel
        return panel
    }
}

/// The HUD itself: dark in both appearances so it stands out either way.
private final class ToastHUD: NSView {
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
        icon.contentTintColor = .systemGreen
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 20, bottom: 14, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor(white: 0.08, alpha: 0.6).setFill()
        shape.fill()
        NSColor(white: 1, alpha: 0.16).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
#endif
