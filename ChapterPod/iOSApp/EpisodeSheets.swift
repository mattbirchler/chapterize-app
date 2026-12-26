//
//  EpisodeSheets.swift
//  ChapterPod
//
//  The episode screen's secondary views: importing chapters from text, the
//  episode's own details (title, show, artwork), and the iPad inspector.
//

#if os(iOS)
import Combine
import SwiftUI

// MARK: - Text import

/// Paste "TIME - Title" lines, see what will be imported, then replace the
/// chapters or add to them. Either way the import is one undo step.
struct IOSTextImportSheet: View {
    @ObservedObject var editor: EpisodeEditor
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    let onImported: (Int) -> Void

    init(editor: EpisodeEditor, initialText: String, onImported: @escaping (Int) -> Void) {
        self.editor = editor
        _text = State(initialValue: initialText)
        self.onImported = onImported
    }

    private var preview: [TextChapterService.ParsedChapter] {
        TextChapterService.previewChapters(from: text)
    }

    private var hasChapters: Bool { !editor.chapters.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.body.monospaced())
                        .frame(minHeight: 160)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Text")
                } footer: {
                    Text("One chapter per line, like \u{201C}12:34 - Listener mail\u{201D}. Times can be M:SS or H:MM:SS.")
                }
                Section(preview.isEmpty ? "No chapters found yet" : "\(preview.count) chapter\(preview.count == 1 ? "" : "s") found") {
                    ForEach(Array(preview.enumerated()), id: \.offset) { _, chapter in
                        HStack {
                            Text(TimeFormatter.string(from: chapter.startTime))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(chapter.title).lineLimit(1)
                        }
                    }
                }
                if hasChapters {
                    Section {
                        Button("Add to Current Chapters") { finish(replace: false) }
                            .disabled(preview.isEmpty)
                    } footer: {
                        Text("Replace removes the current \(editor.chapters.count) chapters, including their images and links. Undo brings them back.")
                    }
                }
            }
            .navigationTitle("Import from Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(hasChapters ? "Replace" : "Import") { finish(replace: true) }
                        .disabled(preview.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        if let pasted = UIPasteboard.general.string { text = pasted }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                }
            }
        }
    }

    private func finish(replace: Bool) {
        let imported = preview.map { Chapter(startTime: $0.startTime, title: $0.title) }
        // Only report an import that happened: the editor refuses edits
        // while AI chapters are being generated.
        let done = replace
            ? editor.commit(imported, action: "Import Chapters")
            : editor.commit(editor.chapters + imported, action: "Import Chapters")
        if done {
            if replace { editor.selectedChapterIDs = [] }
            onImported(imported.count)
        }
        dismiss()
    }
}

// MARK: - Episode info

/// The episode's own details. In the sheet, title and show name save when
/// it closes. In the iPad inspector they save when you press Return, move to
/// another field, or the inspector goes away. One undo step each.
struct EpisodeInfoForm: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    /// Sheet (iPhone) or inspector section (iPad).
    var isSheet = true

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var showName = ""
    @State private var loaded = false
    @State private var confirmingRevert = false
    @FocusState private var focus: InfoField?
    @Environment(\.scenePhase) private var scenePhase

    private enum InfoField { case title, showName }

    var body: some View {
        if isSheet {
            NavigationStack {
                Form { fields }
                    .navigationTitle("Episode Info")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
            .onAppear(perform: load)
            .onDisappear(perform: commit)
            .onChange(of: scenePhase) { _, phase in if phase != .active { commit() } }
        } else {
            fields
        }
    }

    /// The inspector has no Done button, so its fields save whenever the
    /// keyboard focus leaves them. These hang off the title section, which
    /// is always on screen when the inspector is.
    private struct InspectorSaving: ViewModifier {
        let isSheet: Bool
        let focus: InfoField?
        let scenePhase: ScenePhase
        let modelTitle: String?
        let modelShowName: String?
        let load: () -> Void
        let commit: () -> Void
        let reload: () -> Void

        func body(content: Content) -> some View {
            if isSheet {
                content
            } else {
                content
                    .onAppear(perform: load)
                    .onDisappear(perform: commit)
                    .onChange(of: focus) { old, _ in if old != nil { commit() } }
                    .onChange(of: scenePhase) { _, phase in if phase != .active { commit() } }
                    .onChange(of: modelTitle) { _, _ in if focus == nil { reload() } }
                    .onChange(of: modelShowName) { _, _ in if focus == nil { reload() } }
            }
        }
    }

    @ViewBuilder
    private var fields: some View {
        Section("Title") {
            TextField("Episode title", text: $title, axis: .vertical)
                .focused($focus, equals: .title)
                .onSubmit(commit)
                .submitLabel(.done)
        }
        .modifier(InspectorSaving(
            isSheet: isSheet, focus: focus, scenePhase: scenePhase,
            modelTitle: document.episode?.title, modelShowName: document.episode?.showName,
            load: load, commit: commit, reload: reload
        ))
        Section {
            TextField("Show name", text: $showName)
                .focused($focus, equals: .showName)
                .onSubmit(commit)
            if !showStore.shows.isEmpty {
                Menu {
                    ForEach(showStore.shows) { show in
                        Button {
                            commit()
                            appState.associate(documentID: document.id, with: show)
                            showName = show.title
                        } label: {
                            if document.showID == show.id {
                                Label(show.title, systemImage: "checkmark")
                            } else {
                                Text(show.title)
                            }
                        }
                    }
                } label: {
                    Label(currentShowTitle.map { "Filed under \($0)" } ?? "File Under a Show\u{2026}",
                          systemImage: "antenna.radiowaves.left.and.right")
                }
            }
        } header: {
            Text("Show")
        } footer: {
            Text("Saved in the MP3 as the album, which is where podcast apps look for the show.")
        }
        Section("Artwork") {
            ImageChooser(data: document.episode?.artwork, size: 96, placeholder: "photo") { data in
                editor.setArtwork(data)
            }
        }
        Section("File") {
            LabeledContent("Length", value: TimeFormatter.durationString(from: document.episode?.duration ?? 0))
            LabeledContent("Chapters", value: "\(document.episode?.chapters.count ?? 0)")
            if let name = document.originalFileName {
                LabeledContent("Original file", value: name)
            }
            if document.audioByteCount > 0 {
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: document.audioByteCount, countStyle: .file))
            }
        }
        Section {
            if document.isReencoding {
                Button("Cancel Conversion", role: .cancel) { document.cancelConversion() }
            } else {
                Menu {
                    ForEach(MP3Quality.allCases) { quality in
                        Button("\(quality.displayLabel) (\(quality.description))") {
                            document.convertAudio(to: quality)
                        }
                    }
                } label: {
                    Label("Convert Audio", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isAudioBusy)
            }
            if document.canRevertEnhancement {
                Button {
                    confirmingRevert = true
                } label: {
                    Label("Revert to Original Audio", systemImage: "arrow.uturn.backward")
                }
                .disabled(isAudioBusy)
                .confirmationDialog("Revert to the original audio?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                    Button("Revert") { document.revertEnhancement() }
                } message: {
                    Text("This puts back the audio from before it was converted.")
                }
            }
        } header: {
            Text("Audio")
        } footer: {
            Text("Convert Audio encodes the episode again at the quality you pick. A lower bitrate makes a smaller file, and you can revert to the original at any time.")
        }
    }

    private var isAudioBusy: Bool {
        document.episode?.sourceURL == nil || document.isConverting
            || document.isAwaitingRemoteAudio || document.isEnhancing
    }

    private var currentShowTitle: String? {
        document.showID.flatMap { showStore.show(id: $0) }?.title
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        title = document.episode?.title ?? ""
        showName = document.episode?.showName ?? ""
    }

    private func reload() {
        title = document.episode?.title ?? ""
        showName = document.episode?.showName ?? ""
    }

    private func commit() {
        guard loaded else { return }
        // The title field grows to several lines, where Return can add a
        // line break; a title is one line.
        let newTitle = title.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !newTitle.isEmpty { editor.setEpisodeTitle(newTitle) }
        editor.setShowName(showName.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - iPad inspector

/// The selected chapter's fields, edited in place, with the episode's
/// details below. Text fields save when you press Return or move on.
struct EpisodeInspector: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor

    var body: some View {
        Form {
            if let chapter = editor.singleSelectedChapter {
                ChapterInspectorFields(chapter: chapter, document: document, editor: editor)
                    .id(chapter.id)
            } else {
                Section("Chapter") {
                    Text(editor.selectedChapterIDs.count > 1
                         ? "\(editor.selectedChapterIDs.count) chapters selected"
                         : "Select a chapter to edit its title, time, link and image.")
                        .foregroundStyle(.secondary)
                }
            }
            EpisodeInfoForm(document: document, editor: editor, isSheet: false)
        }
    }
}

private struct ChapterInspectorFields: View {
    let chapter: Chapter
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @State private var title = ""
    @State private var start = ""
    @State private var link = ""
    @FocusState private var focus: Field?

    private enum Field { case title, start, link }

    var body: some View {
        Section("Chapter") {
            TextField("Untitled", text: $title)
                .focused($focus, equals: .title)
                .onSubmit { commitTitle() }
            HStack {
                TextField("0:00", text: $start)
                    .font(.body.monospacedDigit())
                    .keyboardType(.numbersAndPunctuation)
                    .focused($focus, equals: .start)
                    .onSubmit { commitStart() }
                Spacer()
                Button {
                    editor.nudge([chapter.id], by: -1)
                } label: { Image(systemName: "minus") }
                    .accessibilityLabel("One second earlier")
                Button {
                    editor.nudge([chapter.id], by: 1)
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("One second later")
            }
            .buttonStyle(.bordered)
            Button {
                editor.setStart(chapter.id, audioPlayer.currentTime)
            } label: {
                Label("Set Start to Playhead", systemImage: "arrow.right.to.line")
            }
            .disabled(audioPlayer.source != .document(document.id))
            TextField("Link", text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .link)
                .onSubmit { commitLink() }
        }
        // On the first section, which is on screen whenever the inspector
        // is. They used to hang off the Delete row at the bottom, which a
        // short window or large text scrolls out of the form, taking the
        // loading and saving with it.
        .onAppear(perform: load)
        .onChange(of: chapter) { _, _ in if focus == nil { load() } }
        .onChange(of: focus) { old, _ in
            switch old {
            case .title: commitTitle()
            case .start: commitStart()
            case .link: commitLink()
            case nil: break
            }
        }
        .onDisappear {
            commitTitle(); commitStart(); commitLink()
        }
        Section("Chapter Image") {
            ImageChooser(data: chapter.imageData, size: 72, placeholder: "photo.badge.plus") { data in
                editor.setImage(chapter.id, data)
            }
        }
        Section {
            Button(role: .destructive) {
                editor.deleteChapters([chapter.id])
            } label: {
                Label("Delete Chapter", systemImage: "trash")
            }
        }
    }

    private func load() {
        title = chapter.title
        start = MacTime.format(chapter.startTime)
        link = chapter.linkURL?.absoluteString ?? ""
    }

    private func current() -> Chapter? { editor.chapters.first { $0.id == chapter.id } }

    private func commitTitle() {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = current(), current.title != value else { return }
        editor.setTitle(chapter.id, value)
    }

    private func commitStart() {
        guard let current = current() else { return }
        guard let time = MacTime.parse(start) else {
            start = MacTime.format(current.startTime)
            return
        }
        if abs(current.startTime - time) > 0.01 { editor.setStart(chapter.id, time) }
    }

    private func commitLink() {
        let url = MacLink.url(from: link)
        guard let current = current(), current.linkURL != url else { return }
        editor.setLink(chapter.id, url)
    }
}
#endif
