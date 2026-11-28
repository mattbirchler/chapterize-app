//
//  InspectorView.swift
//  ChapterPod
//
//  The right-hand inspector: the selected chapter's title, start, link and
//  image. (The episode's own details are in EpisodeInfoHeader.) Every change
//  goes through EpisodeEditor, so it is undoable like the rest of the window.
//

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InspectorView: View {
    @ObservedObject var editor: EpisodeEditor
    @ObservedObject var document: DocumentState
    var playFrom: (TimeInterval) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                chapterSection
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 230, idealWidth: 260)
    }

    // MARK: - Chapter

    @ViewBuilder
    private var chapterSection: some View {
        SectionTitle("Chapter")
        let selected = (document.episode?.chapters ?? []).filter { editor.selectedChapterIDs.contains($0.id) }
        if selected.count == 1, let chapter = selected.first {
            // Each field is tied to its chapter with .id, so selecting another
            // chapter mid-edit saves the text to the chapter it was typed for
            // and starts a fresh field, never one field showing two chapters.
            CommitField(label: "Title", value: chapter.title, identity: chapter.id.uuidString) { text in
                editor.setTitle(chapter.id, text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .id("title-\(chapter.id)")
            CommitField(label: "Start", value: MacTime.format(chapter.startTime), identity: chapter.id.uuidString,
                        monospaced: true, validate: { MacTime.parse($0) != nil }) { text in
                if let time = MacTime.parse(text) { editor.setStart(chapter.id, time) }
            }
            .id("start-\(chapter.id)")
            CommitField(label: "Link", value: chapter.linkURL?.absoluteString ?? "", identity: chapter.id.uuidString,
                        prompt: "https://") { text in
                editor.setLink(chapter.id, MacLink.url(from: text))
            }
            .id("link-\(chapter.id)")
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Image")
                ImageWell(data: chapter.imageData, placeholder: "photo.badge.plus", size: 120,
                          help: "Chapter image, shown by podcast apps while this chapter plays") { data in
                    editor.setImage(chapter.id, data)
                }
            }
            Button {
                playFrom(chapter.startTime)
            } label: {
                Label("Play from Chapter Start", systemImage: "play.fill")
            }
        } else if selected.count > 1 {
            Text("\(selected.count) chapters selected")
                .foregroundStyle(.secondary)
            Text("Nudge them together with \u{2325}\u{2190} and \u{2325}\u{2192}, or press Delete to remove them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("Select a chapter to edit its title, start time, link and image.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pieces

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

private struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

/// A text field that edits a local copy and commits on Return or when it
/// loses focus. It picks up outside changes (undo, sync) whenever it is not
/// being edited, and starts fresh when `identity` changes.
struct CommitField: View {
    let label: String
    let value: String
    let identity: String
    var prompt: String = ""
    var monospaced = false
    var validate: (String) -> Bool = { _ in true }
    /// Set for a borderless field with no label above it (the episode header).
    var inlineFont: Font?
    var secondary = false
    let onCommit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    init(label: String, value: String, identity: String, prompt: String = "", monospaced: Bool = false,
         validate: @escaping (String) -> Bool = { _ in true }, inlineFont: Font? = nil, secondary: Bool = false,
         onCommit: @escaping (String) -> Void) {
        self.inlineFont = inlineFont
        self.secondary = secondary
        self.label = label
        self.value = value
        self.identity = identity
        self.prompt = prompt
        self.monospaced = monospaced
        self.validate = validate
        self.onCommit = onCommit
    }

    var body: some View {
        Group {
            if let inlineFont {
                field
                    .textFieldStyle(.plain)
                    .font(inlineFont)
                    .foregroundStyle(secondary ? .secondary : .primary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel(label)
                    field
                        .textFieldStyle(.roundedBorder)
                        .font(monospaced ? .body.monospacedDigit() : .body)
                }
            }
        }
        .onAppear { text = value }
        .onChange(of: identity) { _, _ in text = value }
        .onChange(of: value) { _, newValue in if !focused { text = newValue } }
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        // The field went away with text still in it (another chapter was
        // selected, the inspector closed): save it where it was typed.
        .onDisappear(perform: commit)
    }

    private var field: some View {
        TextField(label, text: $text, prompt: Text(prompt))
            .labelsHidden()
            .focused($focused)
            .onSubmit(commit)
            .onExitCommand {
                text = value
                focused = false
            }
    }

    private func commit() {
        guard text != value else { return }
        if validate(text) {
            onCommit(text)
        } else {
            NSSound.beep()
            text = value
        }
    }
}

/// Shows an image, takes drops and a file chooser, and can clear it.
struct ImageWell: View {
    let data: Data?
    let placeholder: String
    let size: CGFloat
    /// No buttons underneath: click the image for Choose and Remove.
    var compact = false
    let help: String
    let onChange: (Data?) -> Void
    @State private var isTargeted = false
    /// Decoded off the main thread once per image, never in body.
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if compact {
                Menu {
                    Button("Choose Image\u{2026}", action: choose)
                    if data != nil { Button("Remove Image") { onChange(nil) } }
                } label: {
                    well
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                well
                HStack(spacing: 8) {
                    Button("Choose\u{2026}", action: choose)
                    if data != nil { Button("Remove") { onChange(nil) } }
                }
                .controlSize(.small)
            }
        }
    }

    private var well: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.4))
                if data != nil, let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: placeholder)
                        .font(.system(size: size / 5))
                        .foregroundStyle(.secondary)
                }
                if isTargeted {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .frame(width: size, height: size)
            .help(help)
            .task(id: data) {
                guard let data else { image = nil; return }
                image = ArtworkThumbnailStore.cachedThumbnail(for: data)
                if image == nil { image = await ArtworkThumbnailStore.thumbnail(for: data) }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isTargeted) { providers in
                loadDrop(providers)
            }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        onChange(data)
    }

    private func loadDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let raw = item as? Data, let url = URL(dataRepresentation: raw, relativeTo: nil),
                      let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                Task { @MainActor in onChange(data) }
            }
            return true
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            guard let data else { return }
            Task { @MainActor in onChange(data) }
        }
        return true
    }
}
#endif
