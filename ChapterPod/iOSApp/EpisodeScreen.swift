//
//  EpisodeScreen.swift
//  ChapterPod
//
//  One episode on iPhone and iPad.
//
//  iPhone (and any narrow window): a header, a Chapters / Transcript
//  switch, and the mini player pinned along the bottom. Chapters are added
//  from the player with one tap, then named from the toast or the row.
//
//  iPad with room: chapters and transcript side by side, an inspector for
//  the selected chapter, and a timeline with draggable chapter markers
//  along the bottom, like the Mac.
//
//  Every edit goes through EpisodeEditor, so the Undo button (and Command-Z
//  on a keyboard) can take it back.
//

#if os(iOS)
import AppIntents
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// A chapter the edit sheet is open for.
struct ChapterEditTarget: Identifiable {
    let id: UUID
    var focusLink = false
}

struct EpisodeScreen: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var toast = ToastCenter()
    @StateObject private var birchcastFlow = BirchcastSendFlow()
    @ObservedObject private var birchcast = BirchcastPublisher.shared
    @ObservedObject private var birchcastAccount = BirchcastAccount.shared
    @State private var mode: EditorViewMode = ScreenshotDemo.initialViewMode ?? .chapters
    @State private var width: CGFloat = 0
    @State private var editing: ChapterEditTarget?
    /// The user's own choice; until they make one the inspector shows
    /// only where it leaves room for both panes.
    @State private var inspectorChoice: Bool?
    /// Shown when a free limit stops an export or a transcript, so the
    /// reason is said before Settings opens.

    @State private var showingFullPlayer = false
    @State private var showingTextImport = false
    @State private var showingInfo = false
    @State private var showingClipExport = false
    @State private var showingExportReview = false
    @State private var showingSRTImporter = false
    @State private var showingSubtitleExporter = false
    @State private var subtitleFormat: SRTDocument.ExportFormat = .srt
    @State private var exportedFile: URL?
    @State private var showingMover = false
    @State private var confirmTranscriptReplace = false
    @State private var confirmChaptersReplace = false
    @State private var isWritingExport = false
    /// The list before AI chapters replaced it, so Undo can restore it.

    private let saveTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    /// Side by side needs a regular-width window and the room to use it. The
    /// size class alone is not enough (a split view's detail column can be
    /// narrower than a phone), so the measured width decides once known.
    static let wideMinWidth: CGFloat = 700

    private var isWide: Bool {
        horizontalSizeClass == .regular && (width == 0 || width >= Self.wideMinWidth)
    }

    private var isThisDocumentLoaded: Bool { audioPlayer.source == .document(document.id) }
    private var hasTranscript: Bool { !document.generatedSubtitles.isEmpty }
    private var chapterCount: Int { document.episode?.chapters.count ?? 0 }

    private var isTranscribing: Bool {
        if case .transcribing = document.transcriptionState { return true }
        return false
    }

    private var isGeneratingChapters: Bool { document.magicChaptersState == .generating }

    /// The transcript pane shows transcription progress and Cancel itself,
    /// so the chip only stands in when that pane is not on screen.
    private var isTranscriptOnScreen: Bool {
        isWide ? (showsBothPanes || mode == .transcript) : mode == .transcript
    }

    private var isAudioBusy: Bool {
        document.isConverting || document.isAwaitingRemoteAudio || document.isEnhancing
    }

    var body: some View {
        // The chip gets a row of its own above the editor: as an overlay it
        // sat on top of the episode title and the pane headers while a job
        // ran, and lists scroll under a safe area inset.
        VStack(spacing: 0) {
            activityChip
            content
        }
            .animation(.snappy, value: isShowingActivityChip)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(document.episode?.title ?? "Episode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .background { keyboardShortcuts }
            .modifier(lifecycle)
            .modifier(presentations)
            .modifier(BirchcastSendPresentations(flow: birchcastFlow))
            .userActivity(EpisodeEditorView.viewingEpisodeActivityType) { activity in
                guard let entity = EpisodeEntity(document: document) else { return }
                activity.title = entity.title
                activity.appEntityIdentifier = EntityIdentifier(for: entity)
            }
    }

    // MARK: - Layouts

    @ViewBuilder
    private var content: some View {
        if document.episode == nil {
            ProgressView(document.isConverting ? "Converting to MP3\u{2026}" : "Opening\u{2026}")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isWide {
            wideLayout
        } else {
            compactLayout
        }
    }

    private var compactLayout: some View {
        VStack(spacing: 0) {
            header
            Picker("Show", selection: $mode) {
                Text("Chapters").tag(EditorViewMode.chapters)
                Text("Transcript").tag(EditorViewMode.transcript)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            Group {
                switch mode {
                case .chapters: chapterPane(selectsOnTap: false)
                case .transcript: transcriptPane
                }
            }
            .frame(maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                ToastView(center: toast)
                MiniPlayerBar(
                    document: document,
                    onPlayPause: playPause,
                    onAddChapter: addAtPlayhead,
                    onExpand: { showingFullPlayer = true }
                )
            }
        }
    }

    /// Room for chapters and transcript side by side once the inspector
    /// has taken its column.
    private var showsBothPanes: Bool {
        width == 0 || width - (showingInspector ? Self.inspectorWidth : 0) >= Self.bothPanesMinWidth
    }

    private var showingInspector: Bool {
        inspectorChoice ?? (width >= Self.bothPanesMinWidth + Self.inspectorWidth)
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(get: { showingInspector }, set: { inspectorChoice = $0 })
    }

    static let inspectorWidth: CGFloat = 330
    static let bothPanesMinWidth: CGFloat = 660

    private var wideLayout: some View {
        VStack(spacing: 0) {
            Group {
                if showsBothPanes {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            paneTitle("Chapters", count: chapterCount)
                            chapterPane(selectsOnTap: showingInspector)
                        }
                        .frame(maxWidth: .infinity)
                        Divider()
                        VStack(spacing: 0) {
                            paneTitle("Transcript", count: nil)
                            transcriptPane
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        Picker("Show", selection: $mode) {
                            Text("Chapters").tag(EditorViewMode.chapters)
                            Text("Transcript").tag(EditorViewMode.transcript)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        switch mode {
                        case .chapters: chapterPane(selectsOnTap: showingInspector)
                        case .transcript: transcriptPane
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                ToastView(center: toast).padding(.bottom, 12)
            }
            Divider()
            TimelineBar(document: document, editor: editor, onPlayPause: playPause, onAddChapter: addAtPlayhead)
        }
        .inspector(isPresented: inspectorBinding) {
            EpisodeInspector(document: document, editor: editor)
                .inspectorColumnWidth(min: 280, ideal: Self.inspectorWidth, max: 420)
        }
    }

    private func paneTitle(_ title: String, count: Int?) -> some View {
        HStack {
            Text(title).font(.headline)
            if let count { Text("\(count)").foregroundStyle(.secondary) }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var header: some View {
        Button {
            showingInfo = true
        } label: {
            HStack(spacing: 12) {
                ArtworkSquare(data: document.episode?.artwork, size: 52, radius: 9, placeholder: "waveform")
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.episode?.title ?? "")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(headerDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityHint("Shows the episode's title, show and artwork")
    }

    private var headerDetail: String {
        var parts: [String] = []
        if let show = document.episode?.showName, !show.isEmpty { parts.append(show) }
        parts.append("\(chapterCount) chapter\(chapterCount == 1 ? "" : "s")")
        if let duration = document.episode?.duration, duration > 0 {
            parts.append(TimeFormatter.durationString(from: duration))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// With the inspector open a tap selects the chapter for it. Without it
    /// (iPhone, or an iPad column too narrow to open it by default) a tap
    /// opens the chapter's sheet, so a tap always leads to editing.
    private func chapterPane(selectsOnTap: Bool) -> some View {
        ChapterListPane(
            document: document,
            editor: editor,
            selectsOnTap: selectsOnTap,
            onEdit: { editing = ChapterEditTarget(id: $0) },
            onAddAtPlayhead: addAtPlayhead
        )
        // The editor refuses edits while AI chapters are being generated.
        .disabled(isGeneratingChapters)
    }

    private var transcriptPane: some View {
        TranscriptPane(
            document: document,
            editor: editor,
            onAddChapter: { time in addChapter(at: time, announce: true) },
            onGenerate: { requestTranscription(confirmingReplace: true) },
            onImport: { showingSRTImporter = true },
            onExportClip: { showingClipExport = true }
        )
    }

    // MARK: - Activity chip

    private var isShowingActivityChip: Bool {
        document.isAwaitingRemoteAudio || document.isConverting || (isTranscribing && !isTranscriptOnScreen)
            || isGeneratingChapters || isWritingExport || birchcast.isSending(document.id)
    }

    @ViewBuilder
    private var activityChip: some View {
        Group {
            if document.isAwaitingRemoteAudio {
                ActivityProgressChip(systemImage: "icloud.and.arrow.down", label: "Downloading from iCloud", progress: nil)
            } else if document.isConverting {
                ActivityProgressChip(systemImage: "arrow.triangle.2.circlepath",
                                     label: document.isReencoding ? "Converting audio" : "Converting to MP3",
                                     progress: document.conversionProgress,
                                     onCancel: document.isReencoding ? { document.cancelConversion() } : nil)
            } else if isTranscribing && !isTranscriptOnScreen {
                ActivityProgressChip(systemImage: "waveform.badge.mic", label: "Transcribing",
                                     progress: document.transcriptionProgress,
                                     onCancel: { document.cancelTranscription() })
            } else if isGeneratingChapters {
                ActivityProgressChip(systemImage: "sparkles", label: "Generating chapters",
                                     progress: document.magicChaptersProgress,
                                     onCancel: { document.cancelMagicChapters() })
            } else if isWritingExport {
                ActivityProgressChip(systemImage: "square.and.arrow.up", label: "Preparing MP3", progress: nil)
            } else if let job = birchcast.jobs[document.id] {
                ActivityProgressChip(systemImage: "antenna.radiowaves.left.and.right", label: job.label,
                                     progress: job.progress,
                                     onCancel: { birchcast.cancel(document.id) })
            }
        }
        .padding(.vertical, 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            UndoButton(editor: editor, showsRedo: isWide)
        }
        ToolbarItem(placement: .primaryAction) {
            chaptersMenu
        }
        ToolbarItem(placement: .primaryAction) {
            transcriptMenu
        }
        if isWide {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    inspectorChoice = !showingInspector
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button(action: requestExport) {
                Label("Export MP3", systemImage: "square.and.arrow.up")
            }
            .disabled(isAudioBusy || isWritingExport)
        }
    }

    private var chaptersMenu: some View {
        Menu {
            Button {
                let id = addChapter(at: playheadTime, announce: false)
                if let id { editing = ChapterEditTarget(id: id) }
            } label: {
                Label("New Chapter at Playhead\u{2026}", systemImage: "plus")
            }
            .disabled(isGeneratingChapters)
            Divider()
            if isGeneratingChapters {
                Button {
                    document.cancelMagicChapters()
                } label: {
                    Label("Cancel Generating Chapters", systemImage: "stop.circle")
                }
            } else {
                generateChaptersButton
            }
            Button {
                showingTextImport = true
            } label: {
                Label("Import from Text\u{2026}", systemImage: "text.alignleft")
                Text("Paste timestamps from show notes or YouTube")
            }
            .disabled(isGeneratingChapters)
            Button(action: copyChapters) {
                Label("Copy as Text", systemImage: "doc.on.doc")
            }
            .disabled(chapterCount == 0)
            if !isWide {
                Divider()
                Button {
                    showingInfo = true
                } label: {
                    Label("Episode Info\u{2026}", systemImage: "info.circle")
                }
            }
        } label: {
            Label("Chapters", systemImage: "list.bullet")
        }
    }

    private var generateChaptersButton: some View {
        let unavailable = MagicChapterService.isAvailable ? nil : MagicChapterService.unavailableReason
        let detail: String
        if !hasTranscript {
            detail = "Needs a transcript first"
        } else if let unavailable {
            detail = unavailable
        } else if chapterCount > 0 {
            detail = "Builds chapters from the transcript, replacing the current ones"
        } else {
            detail = "Builds chapters from the transcript"
        }
        return Button {
            if chapterCount > 0 { confirmChaptersReplace = true } else { startMagicChapters() }
        } label: {
            Label(chapterCount > 0 ? "Generate with AI\u{2026}" : "Generate with AI", systemImage: "sparkles")
            Text(detail)
        }
        .disabled(!hasTranscript || unavailable != nil || isTranscribing)
    }

    private var transcriptMenu: some View {
        Menu {
            if isTranscribing {
                Button {
                    document.cancelTranscription()
                } label: {
                    Label("Cancel Transcription", systemImage: "stop.circle")
                }
            } else {
                Button {
                    requestTranscription(confirmingReplace: true)
                } label: {
                    Label(hasTranscript ? "Regenerate Transcript\u{2026}" : "Generate Transcript", systemImage: "waveform.badge.mic")
                    Text(isAudioBusy ? "Available once the audio is ready" : "Transcribes on this device. Takes a few minutes.")
                }
                .disabled(isAudioBusy)
            }
            Button {
                showingSRTImporter = true
            } label: {
                Label("Import SRT or VTT\u{2026}", systemImage: "square.and.arrow.down")
                if hasTranscript { Text("Replaces the current transcript") }
            }
            .disabled(isTranscribing)
            Divider()
            Button {
                subtitleFormat = .srt
                showingSubtitleExporter = true
            } label: {
                Label("Save as SRT\u{2026}", systemImage: "square.and.arrow.up")
            }
            .disabled(!hasTranscript || isTranscribing)
            Button {
                subtitleFormat = .vtt
                showingSubtitleExporter = true
            } label: {
                Label("Save as VTT\u{2026}", systemImage: "square.and.arrow.up.on.square")
            }
            .disabled(!hasTranscript || isTranscribing)
            Button {
                showingClipExport = true
            } label: {
                Label("Export Clip\u{2026}", systemImage: "film")
                Text("A short video of a few transcript lines")
            }
            .disabled(!hasTranscript || isAudioBusy)
        } label: {
            Label("Transcript", systemImage: "captions.bubble")
        }
    }

    // MARK: - Keyboard

    /// Hardware keyboard shortcuts. Plain keys (Space, Delete, Return) only
    /// reach these when no text field is taking typing.
    private var keyboardShortcuts: some View {
        Group {
            Button("Play or Pause", action: playPause)
                .keyboardShortcut(.space, modifiers: [])
            Button("Add Chapter at Playhead", action: addAtPlayhead)
                .keyboardShortcut("m", modifiers: .command)
                .disabled(isGeneratingChapters)
            Button("Export", action: requestExport)
                .keyboardShortcut("e", modifiers: .command)
            Button("Import from Text") { showingTextImport = true }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(isGeneratingChapters)
            Button("Copy Chapters", action: copyChapters)
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Back 15 Seconds") { ensureLoaded(); audioPlayer.skipBackward(15) }
                .keyboardShortcut("[", modifiers: .command)
            Button("Forward 30 Seconds") { ensureLoaded(); audioPlayer.skipForward(30) }
                .keyboardShortcut("]", modifiers: .command)
            Button("Previous Chapter") { ensureLoaded(); audioPlayer.skipToPreviousChapter(chapters: editor.chapters) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Next Chapter") { ensureLoaded(); audioPlayer.skipToNextChapter(chapters: editor.chapters) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            if isWide {
                Button("Select Previous Chapter") { moveSelection(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("Select Next Chapter") { moveSelection(1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button("Delete Chapter") { editor.deleteChapters(editor.selectedChapterIDs) }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(editor.selectedChapterIDs.isEmpty || isGeneratingChapters)
                Button("Edit Chapter") {
                    if let id = editor.singleSelectedChapter?.id { editing = ChapterEditTarget(id: id) }
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(editor.singleSelectedChapter == nil || isGeneratingChapters)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func moveSelection(_ delta: Int) {
        let chapters = editor.chapters
        guard !chapters.isEmpty else { return }
        let current = chapters.firstIndex { editor.selectedChapterIDs.contains($0.id) }
        let next = current.map { min(max(0, $0 + delta), chapters.count - 1) } ?? (delta > 0 ? 0 : chapters.count - 1)
        editor.selectedChapterIDs = [chapters[next].id]
    }

    // MARK: - Lifecycle

    private var lifecycle: EpisodeLifecycle {
        EpisodeLifecycle(
            document: document,
            saveTimer: saveTimer,
            onAppear: {
                loadAudio()
                if ScreenshotDemo.shouldShowTextImporter { showingTextImport = true }
                if ScreenshotDemo.shouldShowExportSummary { showingExportReview = true }
            },
            onMagicStateChange: magicStateChanged,
            onSourceChange: loadAudio,
            onAudioReplaced: loadAudio,
            onTranscriptAppeared: {
                if !isWide { withAnimation { mode = .transcript } }
            }
        )
    }

    // MARK: - Presentations

    private var presentations: EpisodePresentations {
        EpisodePresentations(
            document: document,
            editor: editor,
            toast: toast,
            editing: $editing,
            showingFullPlayer: $showingFullPlayer,
            showingTextImport: $showingTextImport,
            showingInfo: $showingInfo,
            showingClipExport: $showingClipExport,
            showingExportReview: $showingExportReview,
            showingSRTImporter: $showingSRTImporter,
            showingSubtitleExporter: $showingSubtitleExporter,
            subtitleFormat: subtitleFormat,
            showingMover: $showingMover,
            exportedFile: exportedFile,
            confirmTranscriptReplace: $confirmTranscriptReplace,
            confirmChaptersReplace: $confirmChaptersReplace,
            onPlayPause: playPause,
            onAddChapter: addAtPlayhead,
            onExportReviewed: writeExport,
            birchcastTitle: birchcast.sendTitle(for: document),
            onSendToBirchcast: birchcastAction,
            onMoverFinished: moverFinished,
            onMoverCancelled: moverCancelled,
            onStartTranscription: startTranscription,
            onStartMagicChapters: startMagicChapters
        )
    }

    // MARK: - Playback

    /// Where a new chapter goes: the live playhead while this episode's
    /// audio is loaded, its saved position otherwise.
    private var playheadTime: TimeInterval {
        isThisDocumentLoaded ? audioPlayer.currentTime : document.savedPlaybackPosition
    }

    private func loadAudio() {
        guard let episode = document.episode, let url = episode.sourceURL else { return }
        guard audioPlayer.loadIfNeeded(from: url, source: .document(document.id)) else { return }
        audioPlayer.setTrackInfo(title: episode.title, showName: episode.showName,
                                 artwork: episode.artwork, chapters: episode.chapters)
        if document.savedPlaybackPosition > 0 {
            audioPlayer.seek(to: document.savedPlaybackPosition)
        }
    }

    private func ensureLoaded() {
        if !isThisDocumentLoaded { loadAudio() }
    }

    private func playPause() {
        guard !document.isConverting, !document.isAwaitingRemoteAudio else { return }
        ensureLoaded()
        audioPlayer.togglePlayPause()
    }

    // MARK: - Adding chapters

    /// One tap: a chapter at the playhead (less the reaction-time offset
    /// while playing), named afterwards from the toast or its row.
    private func addAtPlayhead() {
        let offset = audioPlayer.isPlaying && isThisDocumentLoaded
            ? TimeInterval(UserDefaults.standard.integer(forKey: "chapterOffset")) : 0
        addChapter(at: max(0, playheadTime - offset), announce: true)
    }

    @discardableResult
    private func addChapter(at time: TimeInterval, announce: Bool) -> UUID? {
        guard document.episode != nil else { return nil }
        guard !isGeneratingChapters else {
            EpisodeEditor.signalRefused()
            toast.show("Wait for the AI chapters to finish", systemImage: "exclamationmark.circle.fill")
            return nil
        }
        let id = editor.addChapter(at: time)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if announce {
            toast.show("Chapter added at \(MacTime.format(time))", systemImage: "plus.circle.fill",
                       actionTitle: "Name It") {
                editing = ChapterEditTarget(id: id)
            }
        }
        return id
    }

    private func copyChapters() {
        let chapters = editor.chapters
        guard !chapters.isEmpty else { return }
        UIPasteboard.general.string = EpisodeEditor.chaptersAsText(chapters)
        toast.show("Copied \(chapters.count) chapter\(chapters.count == 1 ? "" : "s")", systemImage: "doc.on.doc.fill")
    }

    // MARK: - Jobs

    private func requestTranscription(confirmingReplace: Bool) {
        if confirmingReplace && hasTranscript {
            confirmTranscriptReplace = true
        } else {
            startTranscription()
        }
    }

    private func startTranscription() {
        document.startBackgroundTranscription()
    }

    private func startMagicChapters() {
        document.generateMagicChapters()
    }

    private func magicStateChanged(_ state: MagicChaptersState) {
        switch state {
        case .completed:
            // The editor records the undo step itself, screen or no screen.
            withAnimation { mode = .chapters }
            toast.show("Made \(chapterCount) chapters. Undo puts the old ones back.", systemImage: "sparkles")
        case .failed, .idle, .generating:
            break
        }
    }

    // MARK: - Export

    private func requestExport() {
        if isWritingExport { return }
        if document.isConverting {
            appState.errorMessage = "Please wait for audio conversion to complete"
        } else if document.isAwaitingRemoteAudio {
            appState.errorMessage = "Please wait for the audio to finish downloading from iCloud"
        } else if document.isEnhancing {
            appState.errorMessage = "Please wait for audio enhancement to complete"
        } else {
            showingExportReview = true
        }
    }

    /// Offered once an account is connected, and not while a send is running.
    private var birchcastAction: (() -> Void)? {
        guard birchcastAccount.isConnected, !birchcast.isSending(document.id) else { return nil }
        return { sendToBirchcast() }
    }

    private func sendToBirchcast() {
        let linkedShow = document.showID.flatMap { appState.showStore.show(id: $0) }
        birchcastFlow.start(document, linkedShow: linkedShow)
    }

    /// Writes the tagged MP3 to a temporary folder, then hands it to the
    /// system to move wherever the user picks. Moving means the file is
    /// never read into memory, which a 150 MB episode would need.
    private func writeExport() {
        guard !isWritingExport, let episode = document.episode else { return }
        withAnimation { isWritingExport = true }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent(exportFilename)
        // The write copies the whole audio file and reads it back to check
        // it, so it runs off the main thread and the progress chip keeps moving.
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await ID3Service.export(episode, toFileAt: url)
                exportedFile = url
                showingMover = true
            } catch {
                try? FileManager.default.removeItem(at: folder)
                appState.errorMessage = "Could not export the MP3: \(error.localizedDescription)"
            }
            withAnimation { isWritingExport = false }
        }
    }

    private var exportFilename: String {
        let base = document.originalFileName ?? document.episode?.title ?? "Episode"
        let cleaned = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return (cleaned.isEmpty ? "Episode" : cleaned) + ".mp3"
    }

    private func moverFinished(_ result: Result<URL, Error>) {
        let folder = exportedFile?.deletingLastPathComponent()
        exportedFile = nil
        switch result {
        case .success(let destination):
            document.hasUnsavedChanges = false
            document.saveSession()
            toast.show("Saved \(destination.lastPathComponent)", systemImage: "checkmark.circle.fill")
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                appState.errorMessage = "Could not save the MP3: \(error.localizedDescription)"
            }
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The save dialog was dismissed without saving. The system does not
    /// report that through the completion handler, so the temporary MP3 is
    /// removed here.
    private func moverCancelled() {
        if let folder = exportedFile?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: folder)
        }
        exportedFile = nil
    }
}

// MARK: - Lifecycle modifier

/// Loading audio, saving the playhead, and following job state. Split out
/// so the screen's modifier chain stays quick to type-check.
private struct EpisodeLifecycle: ViewModifier {
    @ObservedObject var document: DocumentState
    let saveTimer: Publishers.Autoconnect<Timer.TimerPublisher>
    let onAppear: () -> Void
    let onMagicStateChange: (MagicChaptersState) -> Void
    let onSourceChange: () -> Void
    let onAudioReplaced: () -> Void
    let onTranscriptAppeared: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService

    private var isThisDocumentLoaded: Bool { audioPlayer.source == .document(document.id) }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: onAppear)
            .onDisappear {
                guard isThisDocumentLoaded else { return }
                document.savePlaybackPosition(audioPlayer.currentTime)
                document.pushPlaybackPositionNow()
                if audioPlayer.isPlaying { audioPlayer.pause() }
            }
            .onReceive(saveTimer) { _ in
                if audioPlayer.isPlaying, isThisDocumentLoaded {
                    document.savePlaybackPosition(audioPlayer.currentTime)
                }
            }
            .onChange(of: audioPlayer.isPlaying) { _, playing in
                if !playing, isThisDocumentLoaded {
                    document.savePlaybackPosition(audioPlayer.currentTime)
                    document.pushPlaybackPositionNow()
                }
            }
            .onChange(of: document.episode?.sourceURL) { _, url in
                if url != nil { onSourceChange() }
            }
            .onChange(of: document.episode?.chapters) { _, chapters in
                if isThisDocumentLoaded { audioPlayer.updateChapters(chapters ?? []) }
            }
            .onChange(of: document.episode?.title) { _, _ in
                guard isThisDocumentLoaded, let episode = document.episode else { return }
                audioPlayer.setTrackInfo(title: episode.title, showName: episode.showName,
                                         artwork: episode.artwork, chapters: episode.chapters)
            }
            .onChange(of: document.magicChaptersState) { _, state in onMagicStateChange(state) }
            .onChange(of: document.generatedSubtitles.isEmpty) { wasEmpty, isEmpty in
                if wasEmpty && !isEmpty { onTranscriptAppeared() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .audioFileWillBeReplaced)) { note in
                guard note.object as? UUID == document.id, isThisDocumentLoaded else { return }
                audioPlayer.stop()
            }
            .onReceive(NotificationCenter.default.publisher(for: .audioFileWasReplaced)) { note in
                guard note.object as? UUID == document.id else { return }
                onAudioReplaced()
            }
    }
}

// MARK: - Presentations modifier

private struct EpisodePresentations: ViewModifier {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    let toast: ToastCenter
    @Binding var editing: ChapterEditTarget?
    @Binding var showingFullPlayer: Bool
    @Binding var showingTextImport: Bool
    @Binding var showingInfo: Bool
    @Binding var showingClipExport: Bool
    @Binding var showingExportReview: Bool
    @Binding var showingSRTImporter: Bool
    @Binding var showingSubtitleExporter: Bool
    let subtitleFormat: SRTDocument.ExportFormat
    @Binding var showingMover: Bool
    let exportedFile: URL?
    @Binding var confirmTranscriptReplace: Bool
    @Binding var confirmChaptersReplace: Bool
    let onPlayPause: () -> Void
    let onAddChapter: () -> Void
    let onExportReviewed: () -> Void
    let birchcastTitle: String
    /// nil when no Birchcast account is connected, or a send is running.
    let onSendToBirchcast: (() -> Void)?
    let onMoverFinished: (Result<URL, Error>) -> Void
    let onMoverCancelled: () -> Void
    let onStartTranscription: () -> Void
    let onStartMagicChapters: () -> Void

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var showStore: ShowStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { target in
                ChapterDetailSheet(chapterID: target.id, document: document, editor: editor, focusLink: target.focusLink)
                    .presentationDetents([.medium, .large])
                    .environmentObject(audioPlayer)
            }
            .sheet(isPresented: $showingFullPlayer) {
                FullPlayerView(document: document, editor: editor, onPlayPause: onPlayPause, onAddChapter: onAddChapter)
                    .environmentObject(audioPlayer)
            }
            .sheet(isPresented: $showingTextImport) {
                IOSTextImportSheet(editor: editor, initialText: initialImportText) { count in
                    toast.show("Imported \(count) chapter\(count == 1 ? "" : "s")", systemImage: "text.alignleft")
                }
            }
            .sheet(isPresented: $showingInfo) {
                EpisodeInfoForm(document: document, editor: editor)
                    .environmentObject(appState)
                    .environmentObject(showStore)
            }
            .sheet(isPresented: $showingClipExport) {
                TranscriptClipExportView(allSubtitles: document.generatedSubtitles)
                    .environmentObject(appState)
            }
            .sheet(isPresented: $showingExportReview) {
                if let episode = document.episode {
                    ExportReviewSheet(episode: episode, birchcast: onSendToBirchcast.map { send in
                        .init(title: birchcastTitle, isDefault: false) {
                            showingExportReview = false
                            // Let the sheet finish closing before anything else opens.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: send)
                        }
                    }) { export in
                        showingExportReview = false
                        if export {
                            // Let the sheet finish closing before the next one opens.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: onExportReviewed)
                        }
                    }
                }
            }
            .fileMover(isPresented: $showingMover, file: exportedFile, onCompletion: onMoverFinished, onCancellation: onMoverCancelled)
            .fileImporter(
                isPresented: $showingSRTImporter,
                allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText,
                                      UTType(filenameExtension: "vtt") ?? .plainText]
            ) { result in
                switch result {
                case .success(let url): document.importSRTFile(from: url)
                case .failure(let error): appState.errorMessage = "Could not import the transcript: \(error.localizedDescription)"
                }
            }
            .fileExporter(
                isPresented: $showingSubtitleExporter,
                document: SRTDocument(subtitles: document.generatedSubtitles, format: subtitleFormat),
                contentType: subtitleFormat.contentType,
                defaultFilename: "\(document.episode?.title ?? "Transcript").\(subtitleFormat.fileExtension)"
            ) { result in
                if case .failure(let error) = result {
                    appState.errorMessage = "Could not save the transcript: \(error.localizedDescription)"
                }
            }
            .alert("Replace the transcript?", isPresented: $confirmTranscriptReplace) {
                Button("Replace Transcript", role: .destructive, action: onStartTranscription)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A new transcript is made from the audio on this device, which takes a few minutes. The current transcript is removed when it starts.")
            }
            .alert(chapterCountTitle, isPresented: $confirmChaptersReplace) {
                Button("Replace Chapters", role: .destructive, action: onStartMagicChapters)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A new chapter list is built from the transcript. Undo puts the current chapters back.")
            }
            .alert("Transcription Failed", isPresented: transcriptionFailed) {
                Button("Try Again", action: onStartTranscription)
                Button("OK", role: .cancel) { clearTranscriptionFailure() }
            } message: {
                if case .failed(let message) = document.transcriptionState { Text(message) }
            }
            .alert("Couldn\u{2019}t Generate Chapters", isPresented: chaptersFailed) {
                Button("Try Again", action: onStartMagicChapters)
                Button("OK", role: .cancel) { document.resetMagicChaptersState() }
            } message: {
                if case .failed(let message) = document.magicChaptersState { Text(message) }
            }
    }

    private var initialImportText: String {
        // Reading the clipboard unasked would show the paste prompt; the
        // sheet has a Paste button instead.
        ScreenshotDemo.shouldShowTextImporter ? ScreenshotDemo.sampleImportText : ""
    }

    private var chapterCountTitle: String {
        let count = document.episode?.chapters.count ?? 0
        return count == 1 ? "Replace the existing chapter?" : "Replace the existing \(count) chapters?"
    }

    private func clearTranscriptionFailure() {
        document.transcriptionState = document.generatedSubtitles.isEmpty ? .idle : .completed
    }

    private var transcriptionFailed: Binding<Bool> {
        Binding(
            get: { if case .failed = document.transcriptionState { return true }; return false },
            set: { shown in
                if !shown, case .failed = document.transcriptionState { clearTranscriptionFailure() }
            }
        )
    }

    private var chaptersFailed: Binding<Bool> {
        Binding(
            get: { if case .failed = document.magicChaptersState { return true }; return false },
            set: { shown in
                if !shown, case .failed = document.magicChaptersState { document.resetMagicChaptersState() }
            }
        )
    }
}
#endif
