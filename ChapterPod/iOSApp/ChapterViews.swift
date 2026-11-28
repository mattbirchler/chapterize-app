//
//  ChapterViews.swift
//  ChapterPod
//
//  The chapter list and the chapter edit sheet. Rows are read-only, so a
//  tap never starts typing by accident: every row shows its time, title,
//  link and image, and a tap opens the sheet (iPhone) or selects the
//  chapter for the inspector (iPad). Every change goes through
//  EpisodeEditor, so it can be undone.
//

#if os(iOS)
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ChapterListPane: View {
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    /// iPad: a tap selects the chapter for the inspector and a double tap
    /// opens the sheet. iPhone: a tap opens the sheet.
    let selectsOnTap: Bool
    let onEdit: (UUID) -> Void
    let onAddAtPlayhead: () -> Void

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @State private var playingChapterID: UUID?

    private var chapters: [Chapter] { document.episode?.chapters ?? [] }
    private var isThisDocumentLoaded: Bool { audioPlayer.source == .document(document.id) }

    var body: some View {
        Group {
            if chapters.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(chapters) { chapter in
                            row(chapter)
                        }
                    }
                    .listStyle(.plain)
                    .onChange(of: editor.selectedChapterIDs) { _, ids in
                        guard selectsOnTap, ids.count == 1, let id = ids.first else { return }
                        withAnimation { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .onReceive(audioPlayer.clock.$time) { time in
            // Only rebuilds when the playing chapter changes, not every tick.
            guard isThisDocumentLoaded else {
                if playingChapterID != nil { playingChapterID = nil }
                return
            }
            let id = chapters.last(where: { $0.startTime <= time + 0.05 })?.id
            if id != playingChapterID { playingChapterID = id }
        }
    }

    private func row(_ chapter: Chapter) -> some View {
        let isSelected = selectsOnTap && editor.selectedChapterIDs.contains(chapter.id)
        return ChapterRow(chapter: chapter, isPlaying: chapter.id == playingChapterID)
            .equatable()
            .contentShape(Rectangle())
            // The double tap is only attached where a single tap selects.
            // Elsewhere both would open the sheet, and every single tap would
            // wait out the double-tap delay first.
            .modifier(RowTaps(selectsOnTap: selectsOnTap,
                              select: { editor.selectedChapterIDs = [chapter.id] },
                              edit: { onEdit(chapter.id) }))
            .listRowBackground(isSelected ? Color.accentColor.opacity(0.16) : nil)
            .id(chapter.id)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    editor.deleteChapters([chapter.id])
                }
                Button("Edit", systemImage: "pencil") { onEdit(chapter.id) }
                    .tint(.blue)
            }
            .swipeActions(edge: .leading) {
                Button("Play", systemImage: "play.fill") { play(from: chapter.startTime) }
                    .tint(.green)
            }
            .contextMenu { menu(for: chapter) }
            .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
                dropImage(providers, on: chapter.id)
            }
            .accessibilityAction(named: "Edit") { onEdit(chapter.id) }
            .accessibilityAction(named: "Play from here") { play(from: chapter.startTime) }
    }

    @ViewBuilder
    private func menu(for chapter: Chapter) -> some View {
        Button("Edit Chapter\u{2026}", systemImage: "pencil") { onEdit(chapter.id) }
        Button("Play from Here", systemImage: "play") { play(from: chapter.startTime) }
        Button("Set Start to Playhead", systemImage: "arrow.right.to.line") {
            editor.setStart(chapter.id, audioPlayer.currentTime)
        }
        .disabled(!isThisDocumentLoaded)
        Divider()
        Button("Delete Chapter", systemImage: "trash", role: .destructive) {
            editor.deleteChapters([chapter.id])
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Chapters Yet", systemImage: "list.bullet.rectangle")
        } description: {
            Text("Play the episode and tap Chapter wherever a new topic starts. You can also generate chapters from the transcript or paste them from show notes in the Chapters menu.")
        } actions: {
            Button {
                onAddAtPlayhead()
            } label: {
                Label("Add Chapter at Playhead", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func play(from time: TimeInterval) {
        guard let url = document.episode?.sourceURL else { return }
        audioPlayer.loadIfNeeded(from: url, source: .document(document.id))
        audioPlayer.seekAndPlay(to: time)
    }

    private func dropImage(_ providers: [NSItemProvider], on id: UUID) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: UIImage.self) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, let prepared = ImportedImage.prepare(data) else { return }
                Task { @MainActor in editor.setImage(id, prepared) }
            }
            return true
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, let data = ImportedImage.load(fileURL: url) else { return }
            Task { @MainActor in editor.setImage(id, data) }
        }
        return true
    }
}

/// One chapter: image, start time, title, and its link (or a quiet
/// "Add link" so you can see at a glance which chapters still need one).
struct ChapterRow: View, Equatable {
    let chapter: Chapter
    let isPlaying: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ArtworkSquare(data: chapter.imageData, size: 40, radius: 7, placeholder: "photo.badge.plus")
                .opacity(chapter.imageData == nil ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(MacTime.format(chapter.startTime))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(isPlaying ? Color.accentColor : .secondary)
                    Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                        .font(.body)
                        .foregroundStyle(chapter.title.isEmpty ? .secondary : .primary)
                        .italic(chapter.title.isEmpty)
                        .lineLimit(2)
                }
                if let url = chapter.linkURL {
                    Text(url.host().map { $0 + url.path() } ?? url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Add link")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Playing")
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct RowTaps: ViewModifier {
    let selectsOnTap: Bool
    let select: () -> Void
    let edit: () -> Void

    func body(content: Content) -> some View {
        if selectsOnTap {
            content
                .onTapGesture(count: 2, perform: edit)
                .onTapGesture(perform: select)
        } else {
            content.onTapGesture(perform: edit)
        }
    }
}

// MARK: - Edit sheet

/// Edits one chapter. Changes are saved however the sheet closes (Done, a
/// swipe down, tapping outside on iPad), as one undo step.
struct ChapterDetailSheet: View {
    let chapterID: UUID
    @ObservedObject var document: DocumentState
    @ObservedObject var editor: EpisodeEditor
    var focusLink = false

    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var start = ""
    @State private var link = ""
    @State private var loaded = false
    @State private var deleted = false
    /// The time as the sheet first showed it. Times are shown to a tenth, so
    /// writing the text back unchanged would round a chapter set at the
    /// playhead and count as an edit.
    @State private var loadedStart = ""
    @FocusState private var focus: Field?
    @Environment(\.scenePhase) private var scenePhase

    private enum Field { case title, start, link }

    private var chapter: Chapter? {
        document.episode?.chapters.first { $0.id == chapterID }
    }

    private var isThisDocumentLoaded: Bool { audioPlayer.source == .document(document.id) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Untitled", text: $title)
                        .focused($focus, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { focus = .link }
                }
                Section {
                    HStack {
                        TextField("0:00", text: $start)
                            .font(.body.monospacedDigit())
                            .keyboardType(.numbersAndPunctuation)
                            .focused($focus, equals: .start)
                        Spacer()
                        nudge(-1, "minus")
                        nudge(1, "plus")
                    }
                    Button {
                        start = MacTime.format(audioPlayer.currentTime)
                    } label: {
                        Label("Set to Playhead", systemImage: "arrow.right.to.line")
                    }
                    .disabled(!isThisDocumentLoaded)
                    Button {
                        guard let url = document.episode?.sourceURL, let time = MacTime.parse(start) else { return }
                        audioPlayer.loadIfNeeded(from: url, source: .document(document.id))
                        audioPlayer.seekAndPlay(to: time)
                    } label: {
                        Label("Play from Here", systemImage: "play")
                    }
                } header: {
                    Text("Start")
                } footer: {
                    if MacTime.parse(start) == nil && !start.isEmpty {
                        Text("Use a time like 12:34, 1:02:03 or 12:34.5.")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    TextField("weeklystack.fm/142", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .link)
                        .submitLabel(.done)
                        .onSubmit { dismiss() }
                } header: {
                    Text("Link")
                } footer: {
                    Text("Podcast apps show this while the chapter plays.")
                }
                Section("Image") {
                    ImageChooser(data: chapter?.imageData, size: 72, placeholder: "photo.badge.plus") { data in
                        editor.setImage(chapterID, data)
                    }
                }
                Section {
                    Button(role: .destructive) {
                        deleted = true
                        editor.deleteChapters([chapterID])
                        dismiss()
                    } label: {
                        Label("Delete Chapter", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("Chapter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: commit)
        // Leaving the app with the sheet open (to copy a link, say) must not
        // lose what was typed if the app is then closed in the background.
        .onChange(of: scenePhase) { _, phase in if phase != .active { commit() } }
    }

    private func nudge(_ seconds: TimeInterval, _ symbol: String) -> some View {
        Button {
            guard let time = MacTime.parse(start) else { return }
            start = MacTime.format(max(0, time + seconds))
        } label: {
            Image(systemName: symbol)
                .frame(width: 34, height: 30)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(seconds < 0 ? "One second earlier" : "One second later")
    }

    private func load() {
        guard !loaded, let chapter else { return }
        loaded = true
        title = chapter.title
        start = MacTime.format(chapter.startTime)
        loadedStart = start
        link = chapter.linkURL?.absoluteString ?? ""
        DispatchQueue.main.async {
            focus = focusLink ? .link : (chapter.title.isEmpty ? .title : nil)
        }
    }

    private func commit() {
        guard loaded, !deleted, let chapter else { return }
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newStart = start == loadedStart ? chapter.startTime : (MacTime.parse(start) ?? chapter.startTime)
        let newLink = MacLink.url(from: link)
        editor.updateChapter(chapterID, action: "Edit Chapter") {
            $0.title = newTitle
            $0.startTime = newStart
            $0.linkURL = newLink
        }
    }
}
#endif
