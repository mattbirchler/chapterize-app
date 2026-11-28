//
//  CompactChapterRow.swift
//  ChapterPod
//
//  iPhone-only chapter presentation: a dense read-only row that opens a
//  sheet for editing, so the list never fights the keyboard.
//

import SwiftUI
import UniformTypeIdentifiers

struct CompactChapterRow: View {
    let chapter: Chapter
    let onSeek: (TimeInterval) -> Void
    let onEdit: () -> Void

    @Environment(\.documentTint) private var documentTint

    var body: some View {
        HStack(spacing: 10) {
            Button {
                onSeek(chapter.startTime)
            } label: {
                Text(TimeFormatter.string(from: chapter.startTime))
                    .font(.system(.subheadline, design: .monospaced))
                    .fontWeight(.medium)
                    .foregroundStyle(documentTint)
            }
            .buttonStyle(.plain)

            Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                .font(.body)
                .lineLimit(1)
                .foregroundStyle(chapter.title.isEmpty ? .secondary : .primary)

            Spacer(minLength: 4)

            if let data = chapter.imageData {
                ChapterArtworkThumbnail(imageData: data)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onEdit()
        }
    }
}

// MARK: - Edit Sheet

struct ChapterEditSheet: View {
    let chapter: Chapter

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var editedTime: String
    @State private var editedTitle: String
    @State private var editedLink: String
    @State private var showImagePicker = false

    init(chapter: Chapter) {
        self.chapter = chapter
        self._editedTime = State(initialValue: TimeFormatter.string(from: chapter.startTime))
        self._editedTitle = State(initialValue: chapter.title)
        self._editedLink = State(initialValue: chapter.linkURL?.absoluteString ?? "")
    }

    /// The chapter as currently stored, so edits stack on the latest state.
    private var storedChapter: Chapter? {
        appState.currentEpisode?.chapters.first { $0.id == chapter.id }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("0:00", text: $editedTime)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { commitTime() }

                        Spacer()

                        Button {
                            nudgeTime(by: -1)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)

                        Button {
                            nudgeTime(by: 1)
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Start Time")
                } footer: {
                    Text("Nudge buttons adjust by one second.")
                }

                Section("Title") {
                    TextField("Chapter title", text: $editedTitle)
                        .onSubmit { commitTitle() }
                }

                Section("Link") {
                    TextField("https://example.com", text: $editedLink)
                        .textContentType(.URL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit { commitLink() }
                }

                Section("Artwork") {
                    HStack {
                        if let data = storedChapter?.imageData {
                            ChapterArtworkThumbnail(imageData: data)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 44, height: 44)
                                .overlay {
                                    Image(systemName: "photo")
                                        .foregroundStyle(.secondary)
                                }
                        }

                        Button(storedChapter?.imageData == nil ? "Choose Image" : "Change Image") {
                            showImagePicker = true
                        }
                        .buttonStyle(.borderless)

                        if storedChapter?.imageData != nil {
                            Button("Remove", role: .destructive) {
                                appState.setChapterImage(chapter, imageData: nil)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Section {
                    Button("Delete Chapter", role: .destructive) {
                        if let stored = storedChapter {
                            appState.deleteChapter(stored)
                        }
                        dismiss()
                    }
                }
            }
            .navigationTitle("Edit Chapter")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        commitAll()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .fileImporter(
            isPresented: $showImagePicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    appState.setChapterImage(chapter, imageData: data)
                }
            }
        }
    }

    private func commitTime() {
        guard var updated = storedChapter,
              let time = TimeFormatter.timeInterval(from: editedTime) else {
            editedTime = TimeFormatter.string(from: storedChapter?.startTime ?? chapter.startTime)
            return
        }
        updated.startTime = time
        appState.updateChapter(updated)
        editedTime = TimeFormatter.string(from: time)
    }

    private func nudgeTime(by delta: TimeInterval) {
        guard var updated = storedChapter else { return }
        updated.startTime = max(0, updated.startTime + delta)
        appState.updateChapter(updated)
        editedTime = TimeFormatter.string(from: updated.startTime)
    }

    private func commitTitle() {
        guard var updated = storedChapter else { return }
        updated.title = editedTitle.trimmingCharacters(in: .whitespaces)
        appState.updateChapter(updated)
    }

    private func commitLink() {
        guard var updated = storedChapter else { return }
        let trimmed = editedLink.trimmingCharacters(in: .whitespaces)
        updated.linkURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        appState.updateChapter(updated)
    }

    private func commitAll() {
        commitTime()
        commitTitle()
        commitLink()
    }
}

#Preview {
    CompactChapterRow(
        chapter: Chapter(startTime: 525, title: "iPhone rumor roundup"),
        onSeek: { _ in },
        onEdit: { }
    )
    .padding()
}
