//
//  EpisodeHeaderView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct EpisodeHeaderView: View {
    let episode: Episode
    /// Set by the editor when the window is short, so the tight header is not
    /// only an iPhone-width thing: iPhone Duo's displays and a landscape
    /// iPhone are short at any width.
    var isCondensed = false
    @EnvironmentObject private var appState: AppState
    @State private var editedTitle: String = ""
    @State private var editedShowName: String = ""
    @State private var isArtworkTargeted = false
    @State private var showImagePicker = false
    @State private var showSaveProfileSheet = false
    @FocusState private var isTitleFocused: Bool
    @FocusState private var isShowNameFocused: Bool
    @Environment(\.documentTint) private var documentTint

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// iPhone gets a tighter one-block header so the chapter list keeps the room.
    private var isCompact: Bool {
        #if os(iOS)
        return isCondensed || horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    // Artwork size: smaller on iPhone for more screen space
    private var artworkSize: CGFloat {
        #if os(iOS)
        return isCompact ? 36 : 40
        #else
        return 80
        #endif
    }
    private var artworkCornerRadius: CGFloat {
        #if os(iOS)
        return 6
        #else
        return 8
        #endif
    }

    var body: some View {
        HStack(spacing: 12) {
            // Artwork
            artworkView
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius))
                .shadow(color: episode.artwork != nil ? documentTint.opacity(0.35) : .clear, radius: 10, y: 5)
                .onDrop(of: [.image], isTargeted: $isArtworkTargeted) { providers in
                    handleArtworkDrop(providers)
                }
                .overlay {
                    if isArtworkTargeted {
                        RoundedRectangle(cornerRadius: artworkCornerRadius)
                            .strokeBorder(documentTint, lineWidth: 2)
                    }
                }
                .onTapGesture {
                    showImagePicker = true
                }
                .contextMenu {
                    Button {
                        showImagePicker = true
                    } label: {
                        Label("Change Artwork", systemImage: "photo")
                    }

                    if episode.artwork != nil || episode.showName != nil {
                        Button {
                            showSaveProfileSheet = true
                        } label: {
                            Label("Save as Show", systemImage: "rectangle.stack.badge.plus")
                        }
                    }
                }

            // Info
            VStack(alignment: .leading, spacing: isCompact ? 1 : 4) {
                TextField("Podcast title", text: $editedShowName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textFieldStyle(.plain)
                    .focused($isShowNameFocused)
                    .onSubmit {
                        updateShowName()
                    }
                    .onChange(of: isShowNameFocused) { oldValue, newValue in
                        if !newValue && editedShowName != (episode.showName ?? "") {
                            updateShowName()
                        }
                    }
                    .onChange(of: episode.showName) { oldValue, newValue in
                        editedShowName = newValue ?? ""
                    }
                    .onAppear {
                        editedShowName = episode.showName ?? ""
                    }

                TextField("Episode title", text: $editedTitle)
                    .font(.headline)
                    .textFieldStyle(.plain)
                    .focused($isTitleFocused)
                    .onSubmit {
                        updateTitle()
                    }
                    .onChange(of: isTitleFocused) { oldValue, newValue in
                        if !newValue && editedTitle != episode.title {
                            updateTitle()
                        }
                    }
                    .onChange(of: episode.title) { oldValue, newValue in
                        editedTitle = newValue
                    }
                    .onAppear {
                        editedTitle = episode.title
                    }

                if !isCompact {
                    HStack(spacing: 12) {
                        if episode.duration > 0 {
                            Label(TimeFormatter.durationString(from: episode.duration), systemImage: "clock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Label("\(episode.chapters.count) chapters", systemImage: "list.bullet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()
        }
        .fileImporter(
            isPresented: $showImagePicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleArtworkFileImport(result)
        }
        .sheet(isPresented: $showSaveProfileSheet) {
            SaveProfileSheet(
                defaultName: episode.showName ?? episode.title,
                artwork: episode.artwork
            )
            .environmentObject(appState)
        }
    }

    @ViewBuilder
    private var artworkView: some View {
        if let artworkData = episode.artwork,
           let image = platformImage(from: artworkData) {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            RoundedRectangle(cornerRadius: artworkCornerRadius)
                .fill(Color.secondary.opacity(0.2))
                .overlay {
                    Image(systemName: "music.note")
                        .font(artworkSize > 60 ? .largeTitle : .title3)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func updateTitle() {
        let trimmed = editedTitle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            editedTitle = episode.title
            return
        }
        appState.updateEpisodeTitle(trimmed)
    }

    private func updateShowName() {
        let trimmed = editedShowName.trimmingCharacters(in: .whitespaces)
        // Allow empty show name (will clear it)
        let newValue: String? = trimmed.isEmpty ? nil : trimmed
        if newValue != episode.showName {
            appState.updateShowName(newValue)
        }
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }

    private func handleArtworkDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            if let data = data {
                DispatchQueue.main.async {
                    appState.setEpisodeArtwork(data)
                }
            }
        }

        return true
    }

    private func handleArtworkFileImport(_ result: Result<[URL], Error>) {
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
                appState.setEpisodeArtwork(data)
            }

        case .failure:
            break
        }
    }
}

// MARK: - Save Show Sheet

struct SaveProfileSheet: View {
    let defaultName: String
    let artwork: Data?

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        artworkPreview
                            .frame(width: 100, height: 100)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Show Name") {
                    TextField("Show name", text: $name)
                }
            }
            .navigationTitle("Save as Show")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveProfile()
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
        .onAppear {
            name = defaultName
        }
        #if os(macOS)
        .frame(width: 380, height: 300)
        #endif
    }

    @ViewBuilder
    private var artworkPreview: some View {
        if let artworkData = artwork,
           let image = platformImage(from: artworkData) {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.secondary.opacity(0.2))
                .overlay {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }

    private func saveProfile() {
        appState.saveAsShow(
            name: name.trimmingCharacters(in: .whitespaces),
            artwork: artwork
        )
    }
}

// MARK: - Platform Image Type Alias

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage

extension Image {
    init(platformImage: NSImage) {
        self.init(nsImage: platformImage)
    }
}
#else
import UIKit
typealias PlatformImage = UIImage

extension Image {
    init(platformImage: UIImage) {
        self.init(uiImage: platformImage)
    }
}
#endif

#Preview {
    EpisodeHeaderView(episode: Episode(
        title: "Our 2026 Tech Predictions",
        showName: "Comfort Zone",
        chapters: [
            Chapter(startTime: 0, title: "Intro"),
            Chapter(startTime: 120, title: "Main")
        ]
    ))
    .environmentObject(AppState())
    .padding()
}
