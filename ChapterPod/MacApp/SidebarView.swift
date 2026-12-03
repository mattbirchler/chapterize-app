//
//  SidebarView.swift
//  ChapterPod
//
//  The main window's sidebar: every episode in Chapterize, then your Shows.
//  Selecting an episode opens its editor on the right; selecting a show
//  opens the show page from the Dashboard (feed, stats, playback).
//

#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    let app: MacApp
    @ObservedObject var model: SidebarModel
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var syncService: CloudSyncService
    @StateObject private var dashboard = DashboardModel()
    @State private var isDropTargeted = false

    private var episodes: [DocumentState] { app.libraryDocuments }

    var body: some View {
        List(selection: listSelection) {
            Section("Episodes") {
                if episodes.isEmpty {
                    Text("Open or drop an audio file to start")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                ForEach(episodes, id: \.id) { doc in
                    EpisodeRow(document: doc, syncState: syncState(for: doc))
                        .tag(SidebarItem.episode(doc.id))
                }
            }
            Section("Shows") {
                if showStore.shows.isEmpty {
                    Text("Add a show to see its feed, stats and episodes")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                ForEach(showStore.shows) { show in
                    ShowRowView(show: show)
                        .tag(SidebarItem.show(show.id))
                }
                .onMove { source, destination in
                    showStore.move(fromOffsets: source, toOffset: destination)
                }
            }
        }
        .listStyle(.sidebar)
        // The menu is for the row under the pointer, or for every selected
        // row when that row is part of the selection.
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            contextMenu(for: items)
        }
        .onDeleteCommand { deleteSelection() }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadURLs(providers) { app.importAudio(urls: $0) }
            return true
        }
        .sheet(isPresented: $dashboard.showingAddSheet) {
            AddShowSheet { newShow in model.selection = .show(newShow.id) }
        }
        .alert("Delete Show", isPresented: .init(
            get: { dashboard.showToDelete != nil },
            set: { if !$0 { dashboard.showToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let show = dashboard.showToDelete {
                    if model.selection == .show(show.id) { model.selection = nil }
                    showStore.delete(show)
                }
                dashboard.showToDelete = nil
            }
            Button("Cancel", role: .cancel) { dashboard.showToDelete = nil }
        } message: {
            Text("Its feed and links are removed from Chapterize. Episodes you made for it are kept.")
        }
        .onAppear {
            if let id = appState.pendingShowSelection {
                appState.pendingShowSelection = nil
                model.selection = .show(id)
            }
        }
        .onChange(of: appState.pendingShowSelection) { _, id in
            guard let id else { return }
            appState.pendingShowSelection = nil
            model.selection = .show(id)
        }
        .onChange(of: model.selection) { _, item in
            // nil when no show is on screen, so Refresh All and the
            // background refresh do not skip the show viewed last.
            if case .show(let id) = item { dashboard.selectedShowID = id } else { dashboard.selectedShowID = nil }
        }
        // Checks every show's feed in the background (at most every 15
        // minutes each), which is what puts a "new episodes" badge on a row.
        .task {
            await dashboard.refreshAllShows(showStore: showStore, force: false)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Open Audio File\u{2026}") { app.presentOpenPanel() }
                Button("Add Show\u{2026}") { dashboard.showingAddSheet = true }
            } label: {
                Image(systemName: "plus")
                    .frame(width: 24, height: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open an audio file or add a show")
            Spacer()
            if !showStore.shows.isEmpty {
                Button {
                    Task { await dashboard.refreshAllShows(showStore: showStore, force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Check every show for new episodes")
                .disabled(dashboard.isRefreshingAll)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
    }

    /// Rows highlight as a set so several episodes can be removed at once;
    /// the window keeps showing one of them.
    private var listSelection: Binding<Set<SidebarItem>> {
        Binding(
            get: { model.selectedItems },
            set: { items in
                model.selectedItems = items
                if let shown = model.selection, items.contains(shown) { return }
                // The first highlighted row in sidebar order.
                let order = episodes.map { SidebarItem.episode($0.id) } + showStore.shows.map { SidebarItem.show($0.id) }
                model.selection = order.first(where: items.contains)
            }
        )
    }

    private func selectedEpisodes(in items: Set<SidebarItem>) -> [DocumentState] {
        episodes.filter { items.contains(.episode($0.id)) }
    }

    @ViewBuilder
    private func contextMenu(for items: Set<SidebarItem>) -> some View {
        let docs = selectedEpisodes(in: items)
        if items.count > 1 {
            if docs.count > 1 {
                Button("Remove \(docs.count) Episodes from Library\u{2026}") { app.confirmRemoveFromLibrary(docs) }
            } else if let doc = docs.first {
                Button("Remove from Library\u{2026}") { app.confirmRemoveFromLibrary(doc) }
            }
        } else if let doc = docs.first {
            episodeMenu(doc)
        } else if case .show(let id) = items.first, let show = showStore.show(id: id) {
            Button("Delete Show\u{2026}") { dashboard.showToDelete = show }
        }
    }

    /// The Delete key: asks before removing the highlighted episodes, or
    /// the one highlighted show.
    private func deleteSelection() {
        let docs = selectedEpisodes(in: model.selectedItems)
        if !docs.isEmpty {
            app.confirmRemoveFromLibrary(docs)
        } else if model.selectedItems.count == 1, case .show(let id) = model.selectedItems.first,
                  let show = showStore.show(id: id) {
            dashboard.showToDelete = show
        }
    }

    @ViewBuilder
    private func episodeMenu(_ doc: DocumentState) -> some View {
        if syncState(for: doc) == .failed {
            Button("Retry iCloud Upload") {
                syncService.retryFailedUploads(episodeID: doc.id, chapterIDs: doc.episode?.chapters.map(\.id) ?? [])
            }
            Divider()
        }
        Button("Remove from Library\u{2026}") { app.confirmRemoveFromLibrary(doc) }
    }

    private func syncState(for doc: DocumentState) -> EpisodeSyncState {
        syncService.episodeSyncState(episodeID: doc.id, chapterIDs: doc.episode?.chapters.map(\.id) ?? [])
    }
}

/// The show page on the right of the main window.
struct ShowPage: View {
    let app: MacApp
    let showID: UUID
    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var feedPlayback: FeedPlaybackModel

    var body: some View {
        ShowDetailView(showID: showID)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard let show = showStore.show(id: showID) else { return false }
                loadURLs(providers) { app.importAudio(urls: $0, show: show) }
                return true
            }
            .safeAreaInset(edge: .bottom) {
                FeedPlayerCard(playback: feedPlayback)
            }
    }
}

/// Shown when nothing is selected.
struct EmptyLibraryView: View {
    let app: MacApp
    @State private var isDropTargeted = false

    var body: some View {
        ContentUnavailableView {
            Label("No Episode Selected", systemImage: "waveform")
        } description: {
            Text("Choose an episode in the sidebar, or drop an audio file here to start a new one.")
        } actions: {
            Button("Open Audio File\u{2026}") { app.presentOpenPanel() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(16)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadURLs(providers) { app.importAudio(urls: $0) }
            return true
        }
    }
}

@MainActor
private func loadURLs(_ providers: [NSItemProvider], then handle: @escaping ([URL]) -> Void) {
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in handle([url]) }
        }
    }
}

private struct EpisodeRow: View {
    @ObservedObject var document: DocumentState
    let syncState: EpisodeSyncState

    var body: some View {
        HStack(spacing: 10) {
            ArtworkThumb(data: document.episode?.artwork)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(document.episode?.title.isEmpty == false ? document.episode!.title : "Untitled Episode")
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            syncIcon
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        if document.isConverting { return "Converting\u{2026}" }
        if document.isAwaitingRemoteAudio { return "Downloading from iCloud\u{2026}" }
        let count = document.episode?.chapters.count ?? 0
        var parts = ["\(count) chapter\(count == 1 ? "" : "s")"]
        if let duration = document.episode?.duration, duration > 0 { parts.append(TimeFormatter.durationString(from: duration)) }
        if document.hasUnsavedChanges { parts.append("Edited") }
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder
    private var syncIcon: some View {
        switch syncState {
        case .uploading:
            Image(systemName: "icloud.and.arrow.up").foregroundStyle(.secondary).help("Uploading to iCloud")
        case .synced:
            Image(systemName: "checkmark.icloud").foregroundStyle(.tertiary).help("Saved in iCloud")
        case .failed:
            Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange).help("Upload failed. Right-click to retry.")
        case .waiting, .unavailable:
            EmptyView()
        }
    }
}

private struct ArtworkThumb: View {
    let data: Data?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "waveform").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.4))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .task(id: data) {
            guard let data else { image = nil; return }
            image = ArtworkThumbnailStore.cachedThumbnail(for: data)
            if image == nil { image = await ArtworkThumbnailStore.thumbnail(for: data) }
        }
    }
}

#endif
