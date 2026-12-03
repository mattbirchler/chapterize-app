//
//  LibraryModel.swift
//  ChapterPod
//
//  The iPhone and iPad app's navigation state: what is selected in the
//  library (an episode or a show), the undo editor for each open episode,
//  and importing audio. Episodes and Shows share one list, the way they
//  share the Mac's sidebar; there is no Studio / Shows mode any more.
//

#if os(iOS)
import Combine
import SwiftUI

enum LibraryItem: Hashable {
    case episode(UUID)
    case show(UUID)
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var selection: LibraryItem?
    @Published var showingAudioImporter = false
    @Published var showingSettings = false
    /// Select mode in the library: tick several episodes, remove them at once.
    @Published var isSelectingEpisodes = false
    @Published var episodesToRemove: Set<UUID> = []
    @Published var confirmingBatchRemoval = false
    /// The show an import from the file picker should be filed under.
    var importTargetShow: Show?

    /// Add-show sheet, show deletion and refresh-all, shared with the
    /// Dashboard code the show pages already use.
    let dashboard = DashboardModel()
    private var dashboardRelay: AnyCancellable?

    init() {
        // The root view presents the dashboard's sheets and alerts, so its
        // changes have to reach whoever observes this model.
        dashboardRelay = dashboard.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// One undo editor per episode, kept while the app runs so each episode
    /// keeps its own undo history as you move between them.
    private var editors: [UUID: EpisodeEditor] = [:]

    func editor(for document: DocumentState) -> EpisodeEditor {
        if let existing = editors[document.id], existing.document === document { return existing }
        let editor = EpisodeEditor(document: document)
        editors[document.id] = editor
        return editor
    }

    func forgetEditor(id: UUID) {
        editors[id] = nil
    }

    func beginSelectingEpisodes(with id: UUID? = nil) {
        episodesToRemove = id.map { [$0] } ?? []
        isSelectingEpisodes = true
    }

    func endSelectingEpisodes() {
        isSelectingEpisodes = false
        episodesToRemove = []
    }

    /// Removes the ticked episodes for good, the same way a single removal
    /// does. The caller has already confirmed.
    func removeSelectedEpisodes(appState: AppState, audioPlayer: AudioPlayerService) {
        for id in episodesToRemove {
            if audioPlayer.source == .document(id) { audioPlayer.stop() }
            if selection == .episode(id) { selection = nil }
            forgetEditor(id: id)
            appState.closeDocument(id: id)
        }
        endSelectingEpisodes()
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "mp4", "m4b", "wav", "aif", "aiff"]

    /// Documents that belong in the library: everything with an episode, or
    /// on its way to having one. The empty placeholder document AppState
    /// always keeps around is not shown.
    func episodes(in appState: AppState) -> [DocumentState] {
        appState.documents.filter { $0.hasEpisode || $0.isLoading || $0.isConverting || $0.isAwaitingRemoteAudio }
    }

    /// Imports audio files and opens the last one.
    func importAudio(urls: [URL], show: Show? = nil, appState: AppState) {
        let audio = urls.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else {
            if !urls.isEmpty {
                appState.errorMessage = "Chapterize opens MP3, M4A, M4B, WAV and AIFF files."
            }
            return
        }
        Task {
            for url in audio {
                let doc = await appState.addDocument(from: url, show: show)
                if doc.hasEpisode || doc.isConverting {
                    selection = .episode(doc.id)
                }
            }
        }
    }
}
#endif
