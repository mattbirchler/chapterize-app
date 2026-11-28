//
//  ChapterRowView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct ChapterRowView: View {
    let chapter: Chapter
    /// Applies a change to the stored chapter by id, so a field commit never
    /// writes back the render-time copy this row holds (which would erase an
    /// image or sync update that landed after the row was built).
    let onEdit: ((inout Chapter) -> Void) -> Void
    let onDelete: () -> Void
    let onImageDrop: (Data?) -> Void
    let onSeek: (TimeInterval) -> Void

    @State private var editedTitle: String
    @State private var editedTime: String
    @State private var editedLink: String
    @State private var isImageTargeted = false
    @State private var showImagePicker = false
    @State private var showImageMenu = false
    @State private var showLinkEditor = false
    @State private var isHovering = false
    @FocusState private var isTimeFocused: Bool
    @FocusState private var isTitleFocused: Bool
    @FocusState private var isLinkFocused: Bool
    @Environment(\.documentTint) private var documentTint

    init(
        chapter: Chapter,
        onEdit: @escaping ((inout Chapter) -> Void) -> Void,
        onDelete: @escaping () -> Void,
        onImageDrop: @escaping (Data?) -> Void,
        onSeek: @escaping (TimeInterval) -> Void
    ) {
        self.chapter = chapter
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onImageDrop = onImageDrop
        self.onSeek = onSeek
        self._editedTitle = State(initialValue: chapter.title)
        self._editedTime = State(initialValue: TimeFormatter.string(from: chapter.startTime))
        self._editedLink = State(initialValue: chapter.linkURL?.absoluteString ?? "")
    }

    /// On macOS the row controls only appear on hover; iOS and iPadOS always show them.
    private var showsRowControls: Bool {
        #if os(macOS)
        return isHovering
        #else
        return true
        #endif
    }

    var body: some View {
        HStack(spacing: 12) {
            // Chapter image thumbnail
            imageView
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .onDrop(of: [.image], isTargeted: $isImageTargeted) { providers in
                    handleImageDrop(providers)
                }
                .overlay {
                    if isImageTargeted {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(documentTint, lineWidth: 2)
                    }
                }
                .onTapGesture {
                    if chapter.imageData != nil {
                        showImageMenu = true
                    } else {
                        showImagePicker = true
                    }
                }
                .confirmationDialog("Chapter Artwork", isPresented: $showImageMenu) {
                    Button("Change Image") {
                        showImagePicker = true
                    }
                    Button("Remove Image", role: .destructive) {
                        onImageDrop(nil)
                    }
                    Button("Cancel", role: .cancel) { }
                }

            // Play from this chapter button
            Button {
                onSeek(chapter.startTime)
            } label: {
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            // Start time
            TextField("0:00", text: $editedTime)
                .font(.system(.body, design: .monospaced))
                .frame(width: 70)
                #if os(macOS)
                .textFieldStyle(.plain)
                #endif
                .focused($isTimeFocused)
                .onSubmit {
                    commitTimeChange()
                }
                .onChange(of: isTimeFocused) { _, focused in
                    if !focused {
                        commitTimeChange()
                    }
                }
                .onChange(of: chapter.startTime) { _, newTime in
                    editedTime = TimeFormatter.string(from: newTime)
                }
                .onKeyPress(.upArrow) {
                    adjustTime(by: 1)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    adjustTime(by: -1)
                    return .handled
                }

            // Title and link
            VStack(alignment: .leading, spacing: 2) {
                TextField("Chapter Title", text: $editedTitle)
                    #if os(macOS)
                    .textFieldStyle(.plain)
                    #endif
                    .focused($isTitleFocused)
                    .onSubmit {
                        commitTitleChange()
                    }
                    .onChange(of: isTitleFocused) { _, focused in
                        if !focused {
                            commitTitleChange()
                        }
                    }
                    .onChange(of: chapter.title) { _, newTitle in
                        editedTitle = newTitle
                    }

                #if os(macOS)
                // Inline link URL field on macOS
                TextField("Add link...", text: $editedLink)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .focused($isLinkFocused)
                    .onSubmit {
                        commitLinkChange()
                    }
                    .onChange(of: isLinkFocused) { _, focused in
                        if !focused {
                            commitLinkChange()
                        }
                    }
                    .onChange(of: chapter.linkURL) { _, newURL in
                        editedLink = newURL?.absoluteString ?? ""
                    }
                #endif
            }

            Spacer()

            #if os(iOS)
            // Link button on iOS only
            Button {
                showLinkEditor = true
            } label: {
                Image(systemName: "link")
                    .foregroundStyle(chapter.linkURL != nil ? documentTint : .secondary)
            }
            .buttonStyle(.plain)
            #endif

            // Delete button
            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .opacity(showsRowControls ? 1 : 0)
            .allowsHitTesting(showsRowControls)
            .animation(.easeInOut(duration: 0.12), value: showsRowControls)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        #if os(macOS)
        .onHover { hovering in
            isHovering = hovering
        }
        #endif
        .fileImporter(
            isPresented: $showImagePicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleImageFileImport(result)
        }
        .sheet(isPresented: $showLinkEditor) {
            ChapterLinkEditView(
                linkURL: chapter.linkURL,
                onSave: { newURL in
                    onEdit { $0.linkURL = newURL }
                }
            )
        }
    }

    @ViewBuilder
    private var imageView: some View {
        if let imageData = chapter.imageData {
            ChapterArtworkThumbnail(imageData: imageData)
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.secondary.opacity(0.2))
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                }
        }
    }

    private func commitTitleChange() {
        guard editedTitle != chapter.title else { return }
        let title = editedTitle
        onEdit { $0.title = title }
    }

    private func commitLinkChange() {
        let trimmed = editedLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentURL = chapter.linkURL?.absoluteString ?? ""
        guard trimmed != currentURL else { return }

        let newURL: URL?
        if trimmed.isEmpty {
            newURL = nil
        } else {
            var urlString = trimmed
            if !urlString.contains("://") {
                urlString = "https://\(urlString)"
            }
            newURL = URL(string: urlString)
            editedLink = newURL?.absoluteString ?? trimmed
        }
        onEdit { $0.linkURL = newURL }
    }

    private func commitTimeChange() {
        guard let newTime = TimeFormatter.timeInterval(from: editedTime),
              newTime != chapter.startTime
        else {
            // Reset to current value if invalid
            editedTime = TimeFormatter.string(from: chapter.startTime)
            return
        }

        onEdit { $0.startTime = newTime }
    }

    private func adjustTime(by seconds: TimeInterval) {
        let currentTime = TimeFormatter.timeInterval(from: editedTime) ?? chapter.startTime
        let newTime = max(0, currentTime + seconds)
        editedTime = TimeFormatter.string(from: newTime)
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            if let data = data {
                DispatchQueue.main.async {
                    onImageDrop(data)
                }
            }
        }

        return true
    }

    private func handleImageFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }

            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            if let data = try? Data(contentsOf: url) {
                onImageDrop(data)
            }

        case .failure:
            break
        }
    }
}

// MARK: - Chapter Link Edit View

struct ChapterLinkEditView: View {
    let linkURL: URL?
    let onSave: (URL?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText: String = ""

    init(linkURL: URL?, onSave: @escaping (URL?) -> Void) {
        self.linkURL = linkURL
        self.onSave = onSave
        self._urlText = State(initialValue: linkURL?.absoluteString ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                // URL Input Section
                VStack(alignment: .leading, spacing: 8) {
                    // Label with icon
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                        Text("Chapter Link URL")
                            .fontWeight(.medium)
                    }
                    .font(.subheadline)

                    // Text field with rounded rectangle style
                    TextField("Paste URL", text: $urlText)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        #if os(macOS)
                        .textFieldStyle(.plain)
                        #endif
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.secondary.opacity(0.1))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 0.5)
                        )

                    // Helper text
                    Text("Add a URL that podcast players will show for this chapter.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(20)
            .navigationTitle(linkURL != nil ? "Edit Link" : "Add Link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .destructiveAction) {
                    if linkURL != nil {
                        Button("Remove", role: .destructive) {
                            onSave(nil)
                            dismiss()
                        }
                        .foregroundStyle(.red)
                    } else {
                        EmptyView()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveLink()
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 400, height: 180)
        #endif
    }

    private func saveLink() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Add https:// if no scheme is provided
        var urlString = trimmed
        if !urlString.contains("://") {
            urlString = "https://\(urlString)"
        }

        if let url = URL(string: urlString) {
            onSave(url)
        }
        dismiss()
    }
}

#Preview {
    VStack {
        ChapterRowView(
            chapter: Chapter(startTime: 0, title: "Introduction"),
            onEdit: { _ in },
            onDelete: { },
            onImageDrop: { _ in },
            onSeek: { _ in }
        )

        ChapterRowView(
            chapter: Chapter(startTime: 125, title: "Main Topic", linkURL: URL(string: "https://example.com")),
            onEdit: { _ in },
            onDelete: { },
            onImageDrop: { _ in },
            onSeek: { _ in }
        )
    }
    .padding()
}

#Preview("Link Editor - New") {
    ChapterLinkEditView(linkURL: nil) { _ in }
}

#Preview("Link Editor - Existing") {
    ChapterLinkEditView(linkURL: URL(string: "https://example.com")) { _ in }
}
