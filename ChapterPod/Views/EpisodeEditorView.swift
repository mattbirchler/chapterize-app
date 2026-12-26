//
//  EpisodeEditorView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import AppIntents
import SwiftUI
import TipKit
import UniformTypeIdentifiers
import Combine

/// The content view mode for the main editor area
enum EditorViewMode: String, CaseIterable {
    case chapters = "Chapters"
    case transcript = "Transcript"
}

struct EpisodeEditorView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var showStore: ShowStore
    @State private var showTextImporter = false
    @State private var showExporter = false
    @State private var showExportSummary = false
    @State private var exportAfterSummary = false
    @State private var showToolbarOnboarding = false
    @State private var showCopiedConfirmation = false
    @State private var showSRTImporter = false
    @State private var isFileDragActive = false
    @State private var viewMode: EditorViewMode = ScreenshotDemo.initialViewMode ?? .chapters
    @State private var editorWidth: CGFloat = 0
    /// Editor height including its safe area insets, so it reads the same with
    /// the keyboard up or the player card mounted.
    @State private var editorFullHeight: CGFloat = 0
    // iPhone only: the mini player hides while the keyboard is up so typing
    // keeps chapters on screen.
    @State private var keyboardVisible = false
    @AppStorage("hasSeenToolbarOnboarding") private var hasSeenToolbarOnboarding = false
    #if os(macOS)
    @AppStorage("hasSeenEnhanceAudioIntro") private var hasSeenEnhanceAudioIntro = false
    @State private var showEnhanceIntro = false
    #endif

    @Environment(\.colorScheme) private var colorScheme

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    // Timer for periodic playback position saving (every 5 seconds)
    private let playbackSaveTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()



    /// This document's tint, resolved for the current appearance. A show the
    /// document is associated with can override the artwork-derived tint.
    private var documentTint: Color {
        let showTint = appState.selectedDocument?.showID
            .flatMap { showStore.show(id: $0) }?
            .customAccentTint
        return (showTint ?? appState.artworkTint)?.resolved(for: colorScheme) ?? .accentColor
    }

    /// Faint full-editor wash; the "full ambient" treatment from the spec.
    private var ambientGradient: LinearGradient {
        LinearGradient(
            colors: [
                documentTint.opacity(colorScheme == .dark ? 0.16 : 0.10),
                documentTint.opacity(colorScheme == .dark ? 0.05 : 0.03),
                .clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Which background audio task the floating progress chip reflects.
    /// Identity only; the chip reads live progress straight off `appState`
    /// so a ticking percentage never re-triggers the show/hide animation.
    private enum BackgroundActivity: Equatable {
        case enhancing
        case downloadingRemoteAudio
        case converting
        case transcribing
        case generatingChapters
    }

    private var backgroundActivity: BackgroundActivity? {
        if appState.isEnhancing { return .enhancing }
        if appState.isAwaitingRemoteAudio { return .downloadingRemoteAudio }
        if appState.isConverting { return .converting }
        // The side-by-side layout already shows transcription progress in the
        // transcript column.
        if isTranscribing && !useSideBySideLayout { return .transcribing }
        if appState.magicChaptersState == .generating { return .generatingChapters }
        return nil
    }

    @ViewBuilder
    private func activityChip(for activity: BackgroundActivity) -> some View {
        switch activity {
        case .enhancing:
            ActivityProgressChip(
                systemImage: "wand.and.stars",
                label: appState.enhancementStepLabel,
                progress: appState.enhancementProgress,
                onCancel: { appState.cancelCurrentEnhancement() }
            )
        case .downloadingRemoteAudio:
            ActivityProgressChip(
                systemImage: "icloud.and.arrow.down",
                label: "Downloading from iCloud",
                progress: nil
            )
        case .converting:
            ActivityProgressChip(
                systemImage: "arrow.triangle.2.circlepath",
                label: appState.isReencoding ? "Converting audio" : "Converting to MP3...",
                progress: appState.conversionProgress,
                onCancel: appState.isReencoding ? { appState.cancelCurrentConversion() } : nil
            )
        case .transcribing:
            ActivityProgressChip(
                systemImage: "captions.bubble",
                label: "Transcribing...",
                progress: appState.transcriptionProgress,
                onCancel: { appState.cancelTranscription() }
            )
        case .generatingChapters:
            ActivityProgressChip(
                systemImage: "sparkles",
                label: "Finding chapters...",
                progress: appState.magicChaptersProgress,
                onCancel: { appState.cancelMagicChapters() }
            )
        }
    }

    // Split out from `body` so the compiler has a type-check checkpoint: the
    // full chain of content plus sheets/alerts in one expression is too much
    // for it to infer in reasonable time.
    private var editorContent: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let episode = appState.currentEpisode {
                    if useControlsColumnLayout {
                        // Short and wide (a landscape iPhone): stacking the
                        // header, add row and player over the list leaves a
                        // single chapter row. Standing them beside it gives the
                        // list the full height instead.
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                contentArea
                            }
                            .frame(maxWidth: .infinity)

                            Divider()

                            VStack(spacing: 0) {
                                headerSection(episode: episode)
                                Spacer(minLength: 0)
                                addChapterSection
                                if !keyboardVisible {
                                    NowPlayingCard(isCondensed: true)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else if useSideBySideLayout && (shouldShowViewModePicker || isTranscribing) {
                        // Wide layout with a transcript (or one in progress): the
                        // normal editor stack keeps the left half and the
                        // transcript gets the right half, so nothing moves when a
                        // transcript arrives. While transcribing, the right half
                        // shows the progress in place of the not-yet-ready
                        // transcript.
                        HStack(spacing: 0) {
                            editorStack(episode: episode) {
                                ChapterListView()
                            }
                            .frame(maxWidth: .infinity)

                            Divider()

                            Group {
                                if isTranscribing {
                                    TranscriptProgressView()
                                } else {
                                    TranscriptChapterView()
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        // Content over controls. An arrangement on iOS 27.1, so
                        // a fold across the editor falls between the two.
                        EditorArrangement {
                            VStack(spacing: 0) {
                                // Hide header on iPhone when viewing transcript to save vertical space
                                if !shouldHideHeaderForTranscript {
                                    headerSection(episode: episode)
                                }
                                contentArea
                            }
                        } controls: {
                            VStack(spacing: 0) {
                                Divider()
                                addChapterSection
                                if !keyboardVisible {
                                    NowPlayingCard(isCondensed: isShortEditor)
                                }
                            }
                        }
                    }
                }
            }
            .background(alignment: .top) {
                ambientGradient
                    .ignoresSafeArea()
            }
            .overlay(alignment: .top) {
                // Floating chip for whichever background audio task is running;
                // overlaid so its arrival never reflows the editor content.
                ZStack {
                    if let activity = backgroundActivity {
                        activityChip(for: activity)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: backgroundActivity)
            }
            .safeAreaInset(edge: .bottom) {
                // Only the side-by-side layout floats the card over both of its
                // columns; the other two arrangements place it themselves.
                if appState.currentEpisode != nil && !keyboardVisible && usesFloatingPlayerCard {
                    NowPlayingCard(isCondensed: isShortEditor)
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(
                    width: proxy.size.width,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                )
            } action: { newSize in
                editorWidth = newSize.width
                editorFullHeight = newSize.height
            }
            .onChange(of: appState.currentEpisode?.sourceURL) { _, newURL in
                if newURL != nil {
                    loadCurrentDocumentAudio()
                } else if case .document = audioPlayer.source {
                    // Only clear the player when it is holding a document; a
                    // feed episode playing in Shows is not ours to stop.
                    audioPlayer.stop()
                }
            }
            .modifier(AudioReplacementHandlers(reload: handleAudioFileWasReplaced))
            .onChange(of: audioPlayer.isPlaying) { _, isPlaying in
                // Save playback position when pausing
                if !isPlaying, isPlayingThisDocument {
                    appState.savePlaybackPosition(audioPlayer.currentTime)
                    // Pausing is when the other device most wants this, so it
                    // skips the periodic push throttle.
                    appState.selectedDocument?.pushPlaybackPositionNow()
                }
            }
            .onChange(of: appState.currentEpisode?.title) { _, newTitle in
                // Update Now Playing info when title changes
                if let title = newTitle, isPlayingThisDocument {
                    audioPlayer.setTrackInfo(
                        title: title,
                        showName: appState.currentEpisode?.showName,
                        artwork: appState.currentEpisode?.artwork,
                        chapters: appState.currentEpisode?.chapters ?? []
                    )
                }
            }
            .onChange(of: appState.currentEpisode?.chapters) { _, newChapters in
                // The Lock Screen's next/previous buttons jump by chapter, so
                // they need to follow edits as they happen.
                if isPlayingThisDocument {
                    audioPlayer.updateChapters(newChapters ?? [])
                }
            }
            .onChange(of: appState.magicChaptersState) { _, newState in
                // Switch to chapters view when magic chapters are generated
                if newState == .completed {
                    withAnimation {
                        viewMode = .chapters
                    }
                }
            }
            .onReceive(playbackSaveTimer) { _ in
                // Periodically save playback position while playing
                if audioPlayer.isPlaying, isPlayingThisDocument {
                    appState.savePlaybackPosition(audioPlayer.currentTime)
                }
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                // "Will show" is not proof of a keyboard: moving between iPhone
                // Duo's displays posts one with a zero-height frame, and a
                // hardware keyboard posts one for its shortcut bar. Either
                // would hide the player for no reason, and the first has no
                // matching "will hide" to bring it back.
                let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                let isOnScreenKeyboard = (endFrame?.height ?? 0) >= Self.minimumKeyboardHeight
                if horizontalSizeClass == .compact && isOnScreenKeyboard {
                    keyboardVisible = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            #endif
            .onAppear {
                loadCurrentDocumentAudio()
                // Show onboarding modal on first launch
                if !hasSeenToolbarOnboarding {
                    showToolbarOnboarding = true
                    hasSeenToolbarOnboarding = true
                }
                if ScreenshotDemo.shouldShowTextImporter {
                    showTextImporter = true
                }
                if ScreenshotDemo.shouldShowExportSummary {
                    showExportSummary = true
                }
            }
            .onDisappear {
                if audioPlayer.isPlaying, isPlayingThisDocument {
                    appState.savePlaybackPosition(audioPlayer.currentTime)
                    appState.selectedDocument?.pushPlaybackPositionNow()
                    audioPlayer.pause()
                }
            }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: .triggerExport)) { _ in
                if appState.isEnhancing {
                    appState.errorMessage = "Please wait for audio enhancement to complete"
                } else if !appState.isConverting && !appState.isAwaitingRemoteAudio {
                    showExportSummary = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .triggerImportChapters)) { _ in
                showTextImporter = true
            }
            .alert("Enhance Audio", isPresented: $showEnhanceIntro) {
                Button("Enhance") {
                    hasSeenEnhanceAudioIntro = true
                    appState.enhanceCurrentAudio()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will normalize your episode's volume and reduce background noise. You can revert to the original audio at any time.")
            }
            #endif
            .navigationTitle(appState.currentEpisode?.title ?? "Chapterize")
            // Tells Siri which episode is on screen, so "add a chapter to
            // this" and "what's this episode" resolve without naming it.
            .userActivity(EpisodeEditorView.viewingEpisodeActivityType, isActive: onScreenEpisode != nil) { activity in
                guard let entity = onScreenEpisode else { return }
                activity.title = entity.title
                activity.appEntityIdentifier = EntityIdentifier(for: entity)
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // The header right below shows the title (and edits it). In the bar
            // it was truncated between the buttons on an iPhone, and on iPhone
            // Duo, where the buttons move to a vertical bar, it held a whole
            // band of the screen to itself. The title still names the screen
            // for the back stack, the app switcher and VoiceOver.
            .toolbar(removing: .title)
            #endif
            .modifier(EditorToolbarModifier(
                showTextImporter: $showTextImporter,
                showSRTImporter: $showSRTImporter,
                requestExport: requestExport,
                copyChaptersAsText: copyChaptersAsText,
                requestEnhanceAudio: requestEnhanceAudio
            ))
        }
    }

    var body: some View {
        editorContent
        .fileExporter(
            isPresented: $showExporter,
            document: MP3Document(episode: appState.currentEpisode),
            contentType: .mp3,
            defaultFilename: exportFilename
        ) { result in
            handleExport(result: result)
        }
        .sheet(isPresented: $showTextImporter) {
            TextChapterImportView()
                .environmentObject(appState)
                .environmentObject(audioPlayer)
        }
        .sheet(isPresented: $showExportSummary, onDismiss: {
            if exportAfterSummary {
                exportAfterSummary = false
                showExporter = true
            }
        }) {
            if let episode = appState.currentEpisode {
                ExportSummaryView(episode: episode) {
                    exportAfterSummary = true
                }
            }
        }
        .sheet(isPresented: $showToolbarOnboarding) {
            ToolbarOnboardingView()
        }
        .overlay(alignment: .bottom) {
            if showCopiedConfirmation {
                Text("Chapters copied to clipboard")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            withAnimation {
                                showCopiedConfirmation = false
                            }
                        }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: showCopiedConfirmation)
        .modifier(SRTDropChipOverlay(
            isEditorTargeted: $isFileDragActive,
            isEnabled: appState.currentEpisode != nil,
            hasExistingTranscript: !appState.generatedSubtitles.isEmpty
        ) { url in
            appState.importSRTFile(from: url)
        })
        .fileImporter(
            isPresented: $showSRTImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "srt") ?? .plainText,
                UTType(filenameExtension: "vtt") ?? .plainText
            ],
            allowsMultipleSelection: false
        ) { result in
            handleSRTFileImport(result: result)
        }
        .onChange(of: appState.generatedSubtitles.isEmpty) { wasEmpty, isEmpty in
            // Auto-switch to transcript view when subtitles first appear
            if wasEmpty && !isEmpty {
                withAnimation {
                    viewMode = .transcript
                }
            }
        }
        .tint(documentTint)
        .environment(\.documentTint, documentTint)
    }

    private var exportFilename: String {
        guard let name = appState.originalFileName else { return "export.mp3" }
        return "\(name).mp3"
    }

    /// Show view mode picker when transcript exists
    private var shouldShowViewModePicker: Bool {
        return !appState.generatedSubtitles.isEmpty
    }

    /// Whether a transcription is currently running for this document.
    private var isTranscribing: Bool {
        if case .transcribing = appState.transcriptionState { return true }
        return false
    }

    /// Minimum editor width for the side-by-side layout; below this the
    /// columns get too cramped, so fall back to tabs even on Mac and iPad.
    /// 600 lets iPhone Duo's open inner display (about 616pt beside the
    /// sidebar in landscape, 669pt in portrait) show chapters and transcript
    /// together; each half is then phone width, which is why the chapter list
    /// picks its row style from its own width.
    private static let sideBySideMinWidth: CGFloat = 600

    /// On wide layouts (Mac, regular-width iPad) show transcript and chapters
    /// side by side instead of switching between them with the picker.
    /// A width of 0 means the first layout pass hasn't measured yet; assume
    /// wide there so a full-size window doesn't flash the tabbed layout.
    private var useSideBySideLayout: Bool {
        #if os(macOS)
        return editorWidth == 0 || editorWidth >= Self.sideBySideMinWidth
        #else
        guard horizontalSizeClass == .regular else { return false }
        return editorWidth == 0 || editorWidth >= Self.sideBySideMinWidth
        #endif
    }

    #if os(iOS)
    /// Shorter than any software keyboard, taller than a hardware keyboard's
    /// shortcut bar.
    private static let minimumKeyboardHeight: CGFloat = 120
    #endif

    /// Below this the fixed parts of the editor (header, add row, player card)
    /// leave only a few chapter rows, so they tighten up. Every iPad and every
    /// current iPhone in portrait is taller; both iPhone Duo displays in
    /// landscape-shaped poses and any iPhone held sideways are shorter.
    private static let shortEditorMaxHeight: CGFloat = 700

    private var isShortEditor: Bool {
        #if os(iOS)
        return editorFullHeight > 0 && editorFullHeight < Self.shortEditorMaxHeight
        #else
        return false
        #endif
    }

    /// Short enough that the stacked editor shows a chapter or two, and wide
    /// enough for two usable columns: a landscape iPhone, or iPhone Duo's
    /// closed display held sideways (about 590pt beside its vertical bar).
    private var useControlsColumnLayout: Bool {
        #if os(iOS)
        return editorFullHeight > 0
            && editorFullHeight < Self.controlsColumnMaxHeight
            && editorWidth >= Self.controlsColumnMinWidth
        #else
        return false
        #endif
    }

    private var usesFloatingPlayerCard: Bool {
        !useControlsColumnLayout && useSideBySideLayout && (shouldShowViewModePicker || isTranscribing)
    }

    private static let controlsColumnMaxHeight: CGFloat = 500
    private static let controlsColumnMinWidth: CGFloat = 560

    /// Hide the header section on iPhone when viewing transcript to save vertical space
    private var shouldHideHeaderForTranscript: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact && viewMode == .transcript && shouldShowViewModePicker
        #else
        return false
        #endif
    }

    /// The left column of the side-by-side layout: header on top, scrolling
    /// chapter list in the middle, add-chapter row pinned at the bottom. The
    /// single-column editor has the same order, arranged by
    /// `EditorArrangement` so a fold can fall between content and controls.
    @ViewBuilder
    private func editorStack(episode: Episode, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            // Hide header on iPhone when viewing transcript to save vertical space
            if !shouldHideHeaderForTranscript {
                headerSection(episode: episode)
            }

            content()

            Divider()

            addChapterSection
        }
    }

    private func headerSection(episode: Episode) -> some View {
        EpisodeHeaderView(episode: episode, isCondensed: isShortEditor)
            #if os(iOS)
            .padding(.horizontal)
            .padding(.vertical, usesTightPadding ? 8 : 16)
            #else
            .padding()
            #endif
            .background {
                LinearGradient(
                    colors: [
                        documentTint.opacity(colorScheme == .dark ? 0.30 : 0.18),
                        documentTint.opacity(colorScheme == .dark ? 0.12 : 0.06),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                // Under iPhone Duo's vertical bar too, rather than stopping
                // at it while the ambient wash behind carries on.
                .ignoresSafeArea(edges: .horizontal)
            }
    }

    private var addChapterSection: some View {
        AddChapterView()
            #if os(iOS)
            .padding(.horizontal)
            .padding(.vertical, usesTightPadding ? 8 : 16)
            #else
            .padding()
            #endif
    }

    #if os(iOS)
    private var usesTightPadding: Bool {
        isShortEditor || horizontalSizeClass == .compact
    }
    #endif

    /// Compact content area: a segmented Chapters/Transcript picker over a
    /// single view when a transcript exists (wide layouts with a transcript
    /// use the side-by-side arrangement in `body` instead)
    @ViewBuilder
    private var contentArea: some View {
        if shouldShowViewModePicker {
            viewModePicker
                .padding(.horizontal)
                .padding(.vertical, 8)

            if viewMode == .chapters {
                ChapterListView()
            } else {
                TranscriptChapterView()
            }
        } else {
            ChapterListView()
        }
    }

    @ViewBuilder
    private var viewModePicker: some View {
        Picker("View Mode", selection: $viewMode) {
            ForEach(EditorViewMode.allCases, id: \.self) { mode in
                Text(mode.rawValue)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    /// True when the shared player is holding this document rather than an
    /// episode being streamed in Shows. Playback position writes and Now
    /// Playing updates are only ours to make when this is true.
    private var isPlayingThisDocument: Bool {
        guard let documentID = appState.selectedDocumentID else { return false }
        return audioPlayer.source == .document(documentID)
    }

    /// Hand the shared player this document's audio, unless it already has it.
    /// The player is shared with Dashboard playback, so reloading blindly would
    /// interrupt an episode the user started over in Shows.
    /// The player was stopped by `.audioFileWillBeReplaced` (if it held this
    /// document at all) and nothing else reloads it: sourceURL is the same
    /// current.mp3 path before and after the swap, so `onChange(of:
    /// sourceURL)` never fires. Reload here, but only when the replaced
    /// document is the one on screen, and never autoplay.
    private func handleAudioFileWasReplaced(_ note: Notification) {
        guard let docID = note.object as? UUID,
              docID == appState.selectedDocumentID else { return }
        loadCurrentDocumentAudio()
    }

    static let viewingEpisodeActivityType = "birchtree.ChapterPod.viewingEpisode"

    private var onScreenEpisode: EpisodeEntity? {
        appState.selectedDocument.flatMap(EpisodeEntity.init(document:))
    }

    private func loadCurrentDocumentAudio() {
        guard let documentID = appState.selectedDocumentID,
              let episode = appState.currentEpisode,
              let url = episode.sourceURL else { return }

        guard audioPlayer.loadIfNeeded(from: url, source: .document(documentID)) else { return }

        audioPlayer.setTrackInfo(
            title: episode.title,
            showName: episode.showName,
            artwork: episode.artwork,
            chapters: episode.chapters
        )
        // Restore saved playback position
        if appState.savedPlaybackPosition > 0 {
            audioPlayer.seek(to: appState.savedPlaybackPosition)
        }
    }

    /// First use shows a one-time explainer; after that the menu item
    /// enhances immediately. Cancelling leaves the flag unset so the explainer
    /// returns next time. Enhancement is Mac only; the Audio menu that calls
    /// this does not exist on iOS.
    private func requestEnhanceAudio() {
        #if os(macOS)
        if hasSeenEnhanceAudioIntro {
            appState.enhanceCurrentAudio()
        } else {
            showEnhanceIntro = true
        }
        #endif
    }

    /// Export is blocked while the audio file is still changing underneath it.
    private func requestExport() {
        if appState.isConverting {
            appState.errorMessage = "Please wait for audio conversion to complete"
        } else if appState.isAwaitingRemoteAudio {
            appState.errorMessage = "Please wait for the audio to finish downloading from iCloud"
        } else if appState.isEnhancing {
            appState.errorMessage = "Please wait for audio enhancement to complete"
        } else {
            showExportSummary = true
        }
    }

    private func handleExport(result: Result<URL, Error>) {
        switch result {
        case .success:
            appState.hasUnsavedChanges = false
        case .failure(let error):
            appState.errorMessage = error.localizedDescription
        }
    }

    private func handleSRTFileImport(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            appState.importSRTFile(from: url)
        case .failure(let error):
            appState.errorMessage = "Failed to import SRT: \(error.localizedDescription)"
        }
    }

    private func copyChaptersAsText() {
        guard let chapters = appState.currentEpisode?.chapters, !chapters.isEmpty else { return }

        let text = chapters.map { chapter in
            "\(TimeFormatter.string(from: chapter.startTime)) - \(chapter.title)"
        }.joined(separator: "\n")

        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif

        withAnimation {
            showCopiedConfirmation = true
        }
    }
}

/// Both audio-replacement notification handlers, bundled into a single
/// `ViewModifier` so `editorContent`'s already-tight modifier chain only has
/// to type-check one term here instead of two separate `.onReceive` calls
/// inline (that chain is deliberately split from `body` elsewhere in this
/// file for the same reason: too many chained modifiers blow the compiler's
/// type-check budget).
private struct AudioReplacementHandlers: ViewModifier {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    let reload: (Notification) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .audioFileWillBeReplaced)) { note in
                guard let docID = note.object as? UUID,
                      case .document(let loadedID) = audioPlayer.source,
                      loadedID == docID else { return }
                audioPlayer.stop()
            }
            .onReceive(NotificationCenter.default.publisher(for: .audioFileWasReplaced)) { note in
                reload(note)
            }
    }
}

// MARK: - MP3 Document for Export

struct MP3Document: FileDocument {
    static var readableContentTypes: [UTType] { [.mp3] }

    let episode: Episode?

    init(episode: Episode?) {
        self.episode = episode
    }

    init(configuration: ReadConfiguration) throws {
        self.episode = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let episode = episode,
              let sourceURL = episode.sourceURL
        else {
            throw CocoaError(.fileWriteUnknown)
        }

        // Create a temporary file with chapters
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp3")

        let id3Service = ID3Service()
        try id3Service.writeEpisode(episode, to: tempURL)

        let data = try Data(contentsOf: tempURL)
        try? FileManager.default.removeItem(at: tempURL)

        return FileWrapper(regularFileWithContents: data)
    }
}

#Preview {
    EpisodeEditorView()
        .environmentObject({
            let state = AppState()
            state.currentEpisode = Episode(
                title: "Test Episode",
                showName: "Test Show",
                chapters: [
                    Chapter(startTime: 0, title: "Introduction"),
                    Chapter(startTime: 120, title: "Main Topic"),
                    Chapter(startTime: 600, title: "Conclusion")
                ]
            )
            return state
        }())
        .environmentObject(AudioPlayerService())
        .environmentObject(ShowStore())
}
