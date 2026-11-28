//
//  LibraryView.swift
//  ChapterPod
//
//  Episodes, then Shows, in one list: the first screen on iPhone and the
//  sidebar on iPad, matching the Mac's sidebar.
//

#if os(iOS)
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var syncService: CloudSyncService
    @State private var isDropTargeted = false

    var body: some View {
        let episodes = model.episodes(in: appState)
        List(selection: $model.selection) {
            Section("Episodes") {
                if episodes.isEmpty {
                    Button {
                        model.showingAudioImporter = true
                    } label: {
                        Label("Open an audio file to start", systemImage: "plus.circle")
                    }
                }
                ForEach(episodes, id: \.id) { doc in
                    LibraryEpisodeRow(document: doc, syncState: syncState(for: doc))
                        .tag(LibraryItem.episode(doc.id))
                        .swipeActions(edge: .trailing) {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                appState.requestCloseDocument(id: doc.id)
                            }
                        }
                        .contextMenu {
                            if syncState(for: doc) == .failed {
                                Button("Retry iCloud Upload", systemImage: "arrow.clockwise.icloud") {
                                    syncService.retryFailedUploads(episodeID: doc.id, chapterIDs: doc.episode?.chapters.map(\.id) ?? [])
                                }
                            }
                            Button("Remove from Chapterize\u{2026}", systemImage: "trash", role: .destructive) {
                                appState.requestCloseDocument(id: doc.id)
                            }
                        }
                }
            }
            Section("Shows") {
                if showStore.shows.isEmpty {
                    Button {
                        model.dashboard.showingAddSheet = true
                    } label: {
                        Label("Add a show to see its feed and stats", systemImage: "plus.circle")
                    }
                }
                ForEach(showStore.shows) { show in
                    ShowRowView(show: show)
                        .tag(LibraryItem.show(show.id))
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                model.dashboard.showToDelete = show
                            }
                        }
                        .contextMenu {
                            Button("Add Episode for This Show\u{2026}", systemImage: "waveform.badge.plus") {
                                model.importTargetShow = show
                                model.showingAudioImporter = true
                            }
                            Button("Delete Show\u{2026}", systemImage: "trash", role: .destructive) {
                                model.dashboard.showToDelete = show
                            }
                        }
                }
                .onMove { source, destination in
                    showStore.move(fromOffsets: source, toOffset: destination)
                }
            }
        }
        .navigationTitle("My Shows")
        .refreshable {
            await model.dashboard.refreshAllShows(showStore: showStore, force: true)
        }
        // Checks every show's feed in the background (at most every 15
        // minutes each), which is what puts a "new episodes" badge on a row.
        .task {
            await model.dashboard.refreshAllShows(showStore: showStore, force: false)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    model.showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Open Audio File\u{2026}", systemImage: "waveform.badge.plus") {
                        model.importTargetShow = nil
                        model.showingAudioImporter = true
                    }
                    .keyboardShortcut("o", modifiers: .command)
                    Button("Add Show\u{2026}", systemImage: "antenna.radiowaves.left.and.right") {
                        model.dashboard.showingAddSheet = true
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedURLs(providers) { urls in
                model.importAudio(urls: urls, appState: appState)
            }
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func syncState(for doc: DocumentState) -> EpisodeSyncState {
        syncService.episodeSyncState(episodeID: doc.id, chapterIDs: doc.episode?.chapters.map(\.id) ?? [])
    }
}

/// One episode in the library.
struct LibraryEpisodeRow: View {
    @ObservedObject var document: DocumentState
    let syncState: EpisodeSyncState

    var body: some View {
        HStack(spacing: 12) {
            ArtworkSquare(data: document.episode?.artwork, size: 44, radius: 7, placeholder: "waveform")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            syncIcon
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        let title = document.episode?.title.trimmingCharacters(in: .whitespaces) ?? ""
        if !title.isEmpty { return title }
        return document.originalFileName ?? "Untitled Episode"
    }

    private var detail: String {
        if document.isConverting { return "Converting to MP3\u{2026}" }
        if document.isAwaitingRemoteAudio { return "Downloading from iCloud\u{2026}" }
        if document.isLoading { return "Opening\u{2026}" }
        let count = document.episode?.chapters.count ?? 0
        var parts = ["\(count) chapter\(count == 1 ? "" : "s")"]
        if let duration = document.episode?.duration, duration > 0 {
            parts.append(TimeFormatter.durationString(from: duration))
        }
        if document.hasUnsavedChanges { parts.append("Edited") }
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder
    private var syncIcon: some View {
        switch syncState {
        case .uploading:
            Image(systemName: "icloud.and.arrow.up")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Uploading to iCloud")
        case .synced:
            Image(systemName: "checkmark.icloud")
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Saved in iCloud")
        case .failed:
            Image(systemName: "exclamationmark.icloud")
                .foregroundStyle(.orange)
                .accessibilityLabel("iCloud upload failed. Touch and hold to retry.")
        case .waiting, .unavailable:
            EmptyView()
        }
    }
}

/// Artwork decoded off the main thread at thumbnail size, or a placeholder.
struct ArtworkSquare: View {
    let data: Data?
    let size: CGFloat
    var radius: CGFloat = 6
    var placeholder: String? = "photo"
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius)
                .fill(Color.secondary.opacity(0.15))
            if let image, data != nil {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let placeholder {
                Image(systemName: placeholder)
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .task(id: data) {
            guard let data else { image = nil; return }
            image = ArtworkThumbnailStore.cachedThumbnail(for: data)
            if image == nil { image = await ArtworkThumbnailStore.thumbnail(for: data) }
        }
    }
}
#endif
