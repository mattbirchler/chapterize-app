//
//  ContentView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @AppStorage("appMode") private var mode: AppMode = .studio

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Collapsed split view: any non-nil selection pushes the detail screen,
    /// so on compact width nothing is ever selected automatically.
    private var isCollapsed: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    // Dashboard state lives here (not inside the Dashboard views) so it
    // survives mode switches and so Studio and Shows can share one
    // NavigationSplitView. A single split view means only the active mode's
    // sidebar and detail are ever mounted, so only one set of toolbar items is
    // contributed to the window: switching modes just swaps the column
    // contents, with no split-view teardown and no merged/duplicated toolbars.
    @StateObject private var dashboard = DashboardModel()

    // Streaming state for Shows lives here too, so the player card survives
    // switching between shows and outlives any one ShowDetailView.
    @StateObject private var feedPlayback = FeedPlaybackModel()

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .environmentObject(feedPlayback)
        .safeAreaInset(edge: .bottom) {
            if mode == .dashboard {
                FeedPlayerCard(playback: feedPlayback)
            }
        }
        .sheet(isPresented: .init(
            get: { appState.pendingAssociationDocumentID != nil },
            set: { if !$0 { appState.pendingAssociationDocumentID = nil } }
        )) {
            AssociateShowSheet(
                shows: appState.showStore.shows,
                onAssociate: { show in
                    if let documentID = appState.pendingAssociationDocumentID {
                        appState.associate(documentID: documentID, with: show)
                    }
                },
                onSkip: {
                    appState.pendingAssociationDocumentID = nil
                }
            )
        }
        .alert("Remove this episode?", isPresented: .init(
            get: { appState.pendingCloseDocumentID != nil },
            set: { if !$0 { appState.cancelPendingClose() } }
        )) {
            Button("Remove Episode", role: .destructive) {
                appState.confirmPendingClose()
            }
            Button("Cancel", role: .cancel) {
                appState.cancelPendingClose()
            }
        } message: {
            if let title = appState.pendingCloseEpisodeTitle {
                Text("\"\(title)\" will be removed from Chapterize along with its chapters and transcript. Export the MP3 first if you want to keep your changes.")
            } else {
                Text("This episode will be removed from Chapterize along with its chapters and transcript. Export the MP3 first if you want to keep your changes.")
            }
        }
        .alert("Error", isPresented: .init(
            get: { appState.errorMessage != nil },
            set: { if !$0 { appState.errorMessage = nil } }
        )) {
            Button("OK") {
                appState.errorMessage = nil
            }
        } message: {
            Text(appState.errorMessage ?? "")
        }
        .onAppear {
            // The screenshot pipeline wants the editor on screen, so demo
            // mode keeps the seeded selection even on a phone.
            if isCollapsed && !ScreenshotDemo.isActive {
                appState.selectedDocumentID = nil
            }
            applyPendingShowSelection()
        }
        .onChange(of: appState.pendingShowSelection) { _, _ in
            applyPendingShowSelection()
        }
        .onChange(of: mode) { _, newMode in
            // Studio and Shows share one player. Going back to the editor hands
            // it over, so a streamed episode does not keep playing under an
            // editor whose transport controls belong to a different file.
            if newMode == .studio {
                feedPlayback.stop(using: audioPlayer)
            }

            guard isCollapsed else { return }
            switch newMode {
            case .studio:
                appState.selectedDocumentID = nil
            case .dashboard:
                dashboard.selectedShowID = nil
            }
        }
    }

    /// OpenShowIntent cannot see the DashboardModel, so it parks the show id on
    /// AppState and this moves it into the Dashboard's selection.
    private func applyPendingShowSelection() {
        guard let showID = appState.pendingShowSelection else { return }
        appState.pendingShowSelection = nil
        dashboard.selectedShowID = showID
    }

    @ViewBuilder
    private var sidebar: some View {
        switch mode {
        case .studio:
            DocumentListView(selectedDocumentID: $appState.selectedDocumentID)
        case .dashboard:
            DashboardSidebar(mode: $mode, model: dashboard)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch mode {
        case .studio:
            if let document = appState.selectedDocument {
                if document.hasEpisode {
                    EpisodeEditorView()
                } else {
                    DropZoneView()
                }
            } else {
                DropZoneView()
            }
        case .dashboard:
            DashboardDetail(mode: $mode, model: dashboard)
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(AppState())
        .environmentObject(AudioPlayerService())
}
