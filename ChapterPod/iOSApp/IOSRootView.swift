//
//  IOSRootView.swift
//  ChapterPod
//
//  The iPhone and iPad app. One split view: the library (Episodes and
//  Shows) as the sidebar, and the selected episode or show as the detail.
//  On iPhone the split view collapses to a list that pushes the detail.
//

#if os(iOS)
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct IOSRootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var syncService: CloudSyncService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var model = LibraryModel()
    /// Streaming from a show's feed. Lives here so the player survives moving
    /// between shows.
    @StateObject private var feedPlayback = FeedPlaybackModel()

    var body: some View {
        NavigationSplitView {
            LibraryView(model: model)
        } detail: {
            detail
        }
        // Pinned to the whole split view, not to the show page, so an
        // episode streaming from a show keeps its controls while you browse
        // the library. Opening an episode to edit stops the stream.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            FeedPlayerCard(playback: feedPlayback)
        }
        .environmentObject(feedPlayback)
        .environmentObject(model)
        .sheet(isPresented: $model.showingSettings) {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(syncService)
        }
        .sheet(isPresented: Binding(
            get: { model.dashboard.showingAddSheet },
            set: { model.dashboard.showingAddSheet = $0 }
        )) {
            AddShowSheet { newShow in model.selection = .show(newShow.id) }
                .environmentObject(showStore)
        }
        .sheet(isPresented: .init(
            get: { appState.pendingAssociationDocumentID != nil },
            set: { if !$0 { appState.pendingAssociationDocumentID = nil } }
        )) {
            AssociateShowSheet(
                shows: showStore.shows,
                onAssociate: { show in
                    if let documentID = appState.pendingAssociationDocumentID {
                        appState.associate(documentID: documentID, with: show)
                    }
                },
                onSkip: { appState.pendingAssociationDocumentID = nil }
            )
        }
        .fileImporter(
            isPresented: $model.showingAudioImporter,
            allowedContentTypes: [.mp3, .mpeg4Audio, .aiff, .wav],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                model.importAudio(urls: urls, show: model.importTargetShow, appState: appState)
            case .failure(let error):
                appState.errorMessage = error.localizedDescription
            }
            model.importTargetShow = nil
        }
        .alert("Remove this episode?", isPresented: .init(
            get: { appState.pendingCloseDocumentID != nil },
            set: { if !$0 { appState.cancelPendingClose() } }
        )) {
            Button("Remove Episode", role: .destructive) { confirmRemove() }
            Button("Cancel", role: .cancel) { appState.cancelPendingClose() }
        } message: {
            Text("\u{201C}\(appState.pendingCloseEpisodeTitle ?? "This episode")\u{201D} will be removed from Chapterize on all your devices, along with its chapters and transcript. Export the MP3 first if you want to keep your changes.")
        }
        .alert("Delete Show", isPresented: .init(
            get: { model.dashboard.showToDelete != nil },
            set: { if !$0 { model.dashboard.showToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let show = model.dashboard.showToDelete {
                    if model.selection == .show(show.id) { model.selection = nil }
                    showStore.delete(show)
                }
                model.dashboard.showToDelete = nil
            }
            Button("Cancel", role: .cancel) { model.dashboard.showToDelete = nil }
        } message: {
            Text("Its feed and links are removed from Chapterize. Episodes you made for it are kept.")
        }
        .alert("Something Went Wrong", isPresented: .init(
            get: { appState.errorMessage != nil },
            set: { if !$0 { appState.errorMessage = nil } }
        )) {
            Button("OK") { appState.errorMessage = nil }
        } message: {
            Text(appState.errorMessage ?? "")
        }
        .onOpenURL { url in
            // "Open in Chapterize" from Files or a share sheet.
            model.importAudio(urls: [url], appState: appState)
        }
        .onAppear(perform: restoreSelection)
        .onChange(of: model.selection) { _, item in
            switch item {
            case .episode(let id):
                appState.selectDocument(id: id)
                // The player is shared. An episode streaming from a show
                // stops when you open an episode to edit.
                if feedPlayback.episode != nil {
                    feedPlayback.stop(using: audioPlayer)
                }
            case .show(let id):
                model.dashboard.selectedShowID = id
            case nil:
                break
            }
            // nil when no show is on screen, so refreshing every show does
            // not skip the one viewed last.
            if case .show = item {} else { model.dashboard.selectedShowID = nil }
        }
        .onChange(of: appState.pendingShowSelection) { _, id in
            guard let id else { return }
            appState.pendingShowSelection = nil
            model.selection = .show(id)
        }
        .onChange(of: appState.pendingEpisodeSelection) { _, id in
            // Open Episode from Siri, Shortcuts or a Spotlight result. A
            // request, so it navigates even to the episode opened last.
            guard let id else { return }
            appState.pendingEpisodeSelection = nil
            if model.episodes(in: appState).contains(where: { $0.id == id }) {
                model.selection = .episode(id)
            }
        }
        .onChange(of: appState.documents.map(\.id)) { _, ids in
            // The episode on screen is gone (removed here, or deleted on
            // another device). Land on the list or the empty detail; do not
            // follow AppState's neighbour selection into a different episode.
            guard case .episode(let id) = model.selection, !ids.contains(id) else { return }
            if audioPlayer.source == .document(id) { audioPlayer.stop() }
            model.forgetEditor(id: id)
            model.selection = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { savePlaybackPosition() }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .episode(let id):
            if let doc = appState.documents.first(where: { $0.id == id }) {
                EpisodeScreen(document: doc, editor: model.editor(for: doc))
                    .id(doc.id)
            } else {
                emptyDetail
            }
        case .show(let id):
            ShowScreen(showID: id)
                .id(id)
        case nil:
            emptyDetail
        }
    }

    private var emptyDetail: some View {
        ContentUnavailableView {
            Label("No Episode Selected", systemImage: "waveform")
        } description: {
            Text("Choose an episode or a show, or open an audio file to start a new episode.")
        } actions: {
            Button("Open Audio File\u{2026}") { model.showingAudioImporter = true }
                .buttonStyle(.borderedProminent)
        }
    }

    /// iPhone opens on the list, since any selection would push a screen.
    /// iPad restores the episode that was selected last.
    private func restoreSelection() {
        if let id = appState.pendingEpisodeSelection {
            appState.pendingEpisodeSelection = nil
            if model.episodes(in: appState).contains(where: { $0.id == id }) {
                model.selection = .episode(id)
                return
            }
        }
        if let id = appState.pendingShowSelection {
            appState.pendingShowSelection = nil
            model.selection = .show(id)
            return
        }
        if ScreenshotDemo.screen == "shows", let show = showStore.shows.first {
            model.selection = .show(show.id)
            return
        }
        guard horizontalSizeClass == .regular || ScreenshotDemo.isActive else { return }
        let episodes = model.episodes(in: appState)
        if let selected = appState.selectedDocument, episodes.contains(where: { $0 === selected }) {
            model.selection = .episode(selected.id)
        } else if let first = episodes.first {
            model.selection = .episode(first.id)
        }
    }

    private func confirmRemove() {
        guard let id = appState.pendingCloseDocumentID else { return }
        if audioPlayer.source == .document(id) { audioPlayer.stop() }
        if model.selection == .episode(id) { model.selection = nil }
        model.forgetEditor(id: id)
        appState.confirmPendingClose()
    }

    private func savePlaybackPosition() {
        guard case .document(let id) = audioPlayer.source,
              let doc = appState.documents.first(where: { $0.id == id }) else { return }
        doc.savePlaybackPosition(audioPlayer.currentTime)
        doc.pushPlaybackPositionNow()
    }
}

/// A show's page, with the feed player pinned under it.
struct ShowScreen: View {
    let showID: UUID
    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var feedPlayback: FeedPlaybackModel
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var model: LibraryModel

    var body: some View {
        ShowDetailView(showID: showID)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard let show = showStore.show(id: showID) else { return false }
                loadDroppedURLs(providers) { urls in
                    model.importAudio(urls: urls, show: show, appState: appState)
                }
                return true
            }
    }
}

/// Resolves file URLs from a drop, then hands them over on the main actor.
@MainActor
func loadDroppedURLs(_ providers: [NSItemProvider], then handle: @escaping ([URL]) -> Void) {
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in handle([url]) }
        }
    }
}
#endif
