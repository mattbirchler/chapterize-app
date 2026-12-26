//
//  EditorToolbar.swift
//  ChapterPod
//
//  The editor's toolbar: one titled menu per thing you can change (Audio,
//  Transcript, Chapters) plus Export MP3. It replaced a row of icon-only
//  buttons that changed meaning with their state (the transcript button went
//  from Generate to Cancel to a green "Save" arrow) and that started
//  minutes-long jobs on a single click. Every action is now two deliberate
//  clicks away, says what it does and how long it takes, and stays listed,
//  greyed out with a reason, when it cannot run yet.
//
//  Progress and Cancel live on the editor's ActivityProgressChip, so the
//  toolbar never changes shape while a job runs. Each item's label is a real
//  `Label` on a `Menu` or `Button`, which is what lets it sit in iPhone Duo's
//  vertical bar.
//
//  The alerts and exporter these menus open are attached here rather than
//  inside the toolbar items: an item that has moved to the overflow menu is
//  not on screen to present anything.
//

import SwiftUI
import TipKit

struct EditorToolbarModifier: ViewModifier {
    @EnvironmentObject private var appState: AppState

    @Binding var showTextImporter: Bool
    @Binding var showSRTImporter: Bool
    let requestExport: () -> Void
    let copyChaptersAsText: () -> Void
    let requestEnhanceAudio: () -> Void

    @State private var showTranscriptReplaceConfirmation = false
    @State private var showChaptersReplaceConfirmation = false
    @State private var subtitleExportFormat: SRTDocument.ExportFormat = .srt
    @State private var showSubtitleExporter = false

    private let transcriptTip = GenerateSubtitlesTip()
    private let chaptersTip = ImportFromTextTip()
    private let exportTip = ExportTip()

    // MARK: - State

    private var hasTranscript: Bool { !appState.generatedSubtitles.isEmpty }

    private var chapterCount: Int { appState.currentEpisode?.chapters.count ?? 0 }

    private var isTranscribing: Bool {
        if case .transcribing = appState.transcriptionState { return true }
        return false
    }

    private var isGeneratingChapters: Bool {
        appState.magicChaptersState == .generating
    }

    /// The audio file is being replaced or has not arrived yet; anything that
    /// reads it has to wait.
    private var isAudioBusy: Bool {
        appState.isConverting || appState.isAwaitingRemoteAudio || appState.isEnhancing
    }

    func body(content: Content) -> some View {
        content
            .toolbar { toolbarContent }
            // Alerts rather than confirmation dialogs: on iOS a dialog is a
            // popover anchored to the view it is attached to, and attached
            // here that is the whole editor, so its arrow pointed into the
            // chapter list instead of at the menu.
            .alert(
                "Replace the transcript?",
                isPresented: $showTranscriptReplaceConfirmation
            ) {
                Button("Replace Transcript", role: .destructive) {
                    startTranscription()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A new transcript is made from the audio on this device, which takes a few minutes. The current transcript is removed when it starts.")
            }
            .alert(
                chapterCount == 1
                    ? "Replace the existing chapter?"
                    : "Replace the existing \(chapterCount) chapters?",
                isPresented: $showChaptersReplaceConfirmation
            ) {
                Button("Replace Chapters", role: .destructive) {
                    appState.generateMagicChapters()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A new chapter list is built from the transcript. The current chapters, including any artwork and links, will be removed.")
            }
            .fileExporter(
                isPresented: $showSubtitleExporter,
                document: SRTDocument(
                    subtitles: appState.generatedSubtitles,
                    format: subtitleExportFormat
                ),
                contentType: subtitleExportFormat.contentType,
                defaultFilename: subtitleFilename
            ) { result in
                switch result {
                case .success:
                    break
                case .failure(let error):
                    appState.errorMessage = "Could not save the transcript: \(error.localizedDescription)"
                }
            }
            .alert("Transcription Failed", isPresented: transcriptionFailedBinding) {
                Button("Try Again") {
                    requestTranscription(confirmingReplace: false)
                }
                Button("OK", role: .cancel) {
                    clearTranscriptionFailure()
                }
            } message: {
                if case .failed(let message) = appState.transcriptionState {
                    Text(message)
                }
            }
            .alert("Couldn't Generate Chapters", isPresented: chaptersFailedBinding) {
                Button("Try Again") {
                    appState.generateMagicChapters()
                }
                Button("OK", role: .cancel) {
                    appState.resetMagicChaptersState()
                }
            } message: {
                if case .failed(let message) = appState.magicChaptersState {
                    Text(message)
                }
            }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .primaryAction) {
            audioMenu
        }
        #endif

        ToolbarItem(placement: .primaryAction) {
            transcriptMenu
                .popoverTip(transcriptTip)
        }

        ToolbarItem(placement: .primaryAction) {
            chaptersMenu
                .popoverTip(chaptersTip)
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                requestExport()
            } label: {
                if appState.isConverting {
                    Label("Converting...", systemImage: "arrow.triangle.2.circlepath")
                } else if appState.isAwaitingRemoteAudio {
                    Label("Downloading...", systemImage: "icloud.and.arrow.down")
                } else {
                    Label("Export MP3", systemImage: "square.and.arrow.up")
                }
            }
            .keyboardShortcut("e", modifiers: .command)
            .help("Save the MP3 with its chapters embedded")
            .popoverTip(exportTip)
            .disabled(isAudioBusy)
            .editorToolbarLabelStyle()
        }
        .overflowPriority(.high)
    }

    // MARK: - Audio

    #if os(macOS)
    private var audioMenu: some View {
        Menu {
            if appState.isEnhancing {
                Button {
                    appState.cancelCurrentEnhancement()
                } label: {
                    Label("Cancel Enhancement", systemImage: "stop.circle")
                }
            } else if AudioEnhancementService.isAvailable {
                Button {
                    requestEnhanceAudio()
                } label: {
                    MenuItemLabel(
                        "Enhance Audio",
                        detail: appState.isConverting || appState.isAwaitingRemoteAudio
                            ? "Available once the audio is ready"
                            : "Reduces noise and levels the volume. Takes a few minutes.",
                        systemImage: "wand.and.stars"
                    )
                }
                .disabled(appState.isConverting || appState.isAwaitingRemoteAudio)
            }

            if appState.isReencoding {
                Button {
                    appState.cancelCurrentConversion()
                } label: {
                    Label("Cancel Conversion", systemImage: "stop.circle")
                }
            } else {
                Menu {
                    ForEach(MP3Quality.allCases) { quality in
                        Button("\(quality.displayLabel) (\(quality.description))") {
                            appState.convertCurrentAudio(to: quality)
                        }
                    }
                } label: {
                    MenuItemLabel(
                        "Convert Audio",
                        detail: isAudioBusy
                            ? "Available once the audio is ready"
                            : "Encodes the audio again at another quality.",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(isAudioBusy)
            }

            Button {
                appState.revertCurrentEnhancement()
            } label: {
                MenuItemLabel(
                    "Revert to Original Audio",
                    detail: appState.canRevertEnhancement ? nil : "The audio has not been changed",
                    systemImage: "arrow.uturn.backward"
                )
            }
            .disabled(!appState.canRevertEnhancement || isAudioBusy)
        } label: {
            Label("Audio", systemImage: "waveform")
        }
        .help("Enhance, convert or revert the episode audio")
        .editorToolbarLabelStyle()
    }
    #endif

    // MARK: - Transcript

    private var transcriptMenu: some View {
        Menu {
            if isTranscribing {
                Button {
                    appState.cancelTranscription()
                } label: {
                    Label("Cancel Transcription", systemImage: "stop.circle")
                }
            } else {
                generateTranscriptButton
            }

            Button {
                showSRTImporter = true
            } label: {
                MenuItemLabel(
                    "Import SRT or VTT...",
                    detail: hasTranscript ? "Replaces the current transcript" : nil,
                    systemImage: "square.and.arrow.down"
                )
            }
            .disabled(isTranscribing)

            Divider()

            saveSubtitlesButton(format: .srt, title: "Save as SRT...")
            saveSubtitlesButton(format: .vtt, title: "Save as VTT...")
        } label: {
            Label("Transcript", systemImage: "captions.bubble")
        }
        .help("Make, import or save the transcript")
        .editorToolbarLabelStyle()
    }

    @ViewBuilder
    private var generateTranscriptButton: some View {
        let isAudioReady = !appState.isConverting && !appState.isAwaitingRemoteAudio
        let button = Button {
            requestTranscription(confirmingReplace: true)
        } label: {
            MenuItemLabel(
                hasTranscript ? "Regenerate Transcript..." : "Generate Transcript",
                detail: isAudioReady
                    ? "Transcribes on this device. Takes a few minutes."
                    : "Available once the audio is ready",
                systemImage: "waveform.badge.mic"
            )
        }
        .disabled(!isAudioReady)

        // Command-Shift-S has always meant "the next transcript step": make
        // one when there is none, save it once there is.
        if hasTranscript {
            button
        } else {
            button.keyboardShortcut("s", modifiers: [.command, .shift])
        }
    }

    @ViewBuilder
    private func saveSubtitlesButton(format: SRTDocument.ExportFormat, title: String) -> some View {
        let button = Button {
            subtitleExportFormat = format
            showSubtitleExporter = true
        } label: {
            Label(title, systemImage: format == .srt ? "square.and.arrow.up" : "square.and.arrow.up.on.square")
        }
        .disabled(!hasTranscript || isTranscribing)

        if hasTranscript && format == .srt {
            button.keyboardShortcut("s", modifiers: [.command, .shift])
        } else {
            button
        }
    }

    private func requestTranscription(confirmingReplace: Bool) {
        if confirmingReplace && hasTranscript {
            showTranscriptReplaceConfirmation = true
        } else {
            startTranscription()
        }
    }

    private func startTranscription() {
        appState.startBackgroundTranscription()
    }

    /// Dismissing a failure must not touch the transcript itself: a failed
    /// run has already cleared it, and there is nothing else to undo.
    private func clearTranscriptionFailure() {
        appState.transcriptionState = hasTranscript ? .completed : .idle
    }

    private var transcriptionFailedBinding: Binding<Bool> {
        Binding(
            get: {
                if case .failed = appState.transcriptionState { return true }
                return false
            },
            // The buttons move the state on; a dismissal by any other route
            // (Escape on the Mac) lands here.
            set: { isPresented in
                if !isPresented, case .failed = appState.transcriptionState {
                    clearTranscriptionFailure()
                }
            }
        )
    }

    private var subtitleFilename: String {
        let baseName = appState.currentEpisode?.title ?? "subtitles"
        return "\(baseName).\(subtitleExportFormat.fileExtension)"
    }

    // MARK: - Chapters

    private var chaptersMenu: some View {
        Menu {
            if isGeneratingChapters {
                Button {
                    appState.cancelMagicChapters()
                } label: {
                    Label("Cancel Generating Chapters", systemImage: "stop.circle")
                }
            } else {
                generateChaptersButton
            }

            Divider()

            Button {
                showTextImporter = true
            } label: {
                MenuItemLabel(
                    "Import from Text...",
                    detail: "Paste timestamps from show notes or YouTube",
                    systemImage: "text.alignleft"
                )
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(isGeneratingChapters)

            Button {
                copyChaptersAsText()
            } label: {
                Label("Copy as Text", systemImage: "doc.on.doc")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(chapterCount == 0)
        } label: {
            Label("Chapters", systemImage: "list.bullet")
        }
        .help("Generate, import or copy chapters")
        .editorToolbarLabelStyle()
    }

    private var generateChaptersButton: some View {
        // Asked once per render: availability reads the model state.
        let unavailableReason = MagicChapterService.isAvailable ? nil : MagicChapterService.unavailableReason
        let detail: String
        if !hasTranscript {
            detail = "Needs a transcript first"
        } else if let unavailableReason {
            detail = unavailableReason
        } else if chapterCount > 0 {
            detail = "Builds chapters from the transcript, replacing the current ones"
        } else {
            detail = "Builds chapters from the transcript"
        }

        return Button {
            if chapterCount > 0 {
                showChaptersReplaceConfirmation = true
            } else {
                appState.generateMagicChapters()
            }
        } label: {
            MenuItemLabel(
                chapterCount > 0 ? "Generate with AI..." : "Generate with AI",
                detail: detail,
                systemImage: "sparkles"
            )
        }
        .disabled(!hasTranscript || unavailableReason != nil || isTranscribing)
    }

    private var chaptersFailedBinding: Binding<Bool> {
        Binding(
            get: {
                if case .failed = appState.magicChaptersState { return true }
                return false
            },
            set: { isPresented in
                if !isPresented, case .failed = appState.magicChaptersState {
                    appState.resetMagicChaptersState()
                }
            }
        )
    }
}

/// A menu item with a second line explaining what it does or why it is
/// unavailable. A menu renders a `Text` that follows the item's `Label` as
/// its subtitle; a second `Text` inside the `Label`'s title is dropped.
private struct MenuItemLabel: View {
    let title: String
    let detail: String?
    let systemImage: String

    init(_ title: String, detail: String?, systemImage: String) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
        if let detail {
            Text(detail)
        }
    }
}

private extension View {
    /// The Mac toolbar has the room to name each menu, and naming them is the
    /// point. iOS keeps icons: an iPhone bar has no room, and on iPhone Duo the
    /// items move to a vertical bar that only ever shows the symbol.
    @ViewBuilder
    func editorToolbarLabelStyle() -> some View {
        #if os(macOS)
        self.labelStyle(.titleAndIcon)
        #else
        self
        #endif
    }
}
