//
//  DashboardView.swift
//  ChapterPod
//
//  Dashboard mode: shows sidebar + show detail. The sidebar and detail plug
//  into the single shared NavigationSplitView owned by ContentView, so
//  switching between Studio and Shows swaps only the column contents. All
//  mutable Dashboard state lives in DashboardModel (owned by ContentView) so
//  it persists across mode switches.
//

import SwiftUI
import Combine
import UniformTypeIdentifiers

/// Mutable state for Dashboard mode. Held by ContentView as a `@StateObject`
/// and shared by `DashboardSidebar` and `DashboardDetail`.
@MainActor
final class DashboardModel: ObservableObject {
    @Published var selectedShowID: Show.ID?
    @Published var showingAddSheet = false
    @Published var isRefreshingAll = false
    @Published var errorMessage: String?
    @Published var showToDelete: Show?
    @Published var dropTargetedShowID: Show.ID?
    @Published var detailDropTargeted = false

    /// Background-refresh every show, tallying newly found episodes into each
    /// show's unread badge. Throttled to once per 15 minutes per show unless
    /// forced by the Refresh All button. The selected show refreshes itself.
    func refreshAllShows(showStore: ShowStore, force: Bool) async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer { isRefreshingAll = false }
        for show in showStore.shows {
            if Task.isCancelled { return }
            guard show.hasFeed, show.id != selectedShowID else { continue }
            if !force, let last = show.lastRefreshed, Date().timeIntervalSince(last) < 15 * 60 { continue }
            let outcome = await ShowRefreshService.refresh(show)
            var updated = outcome.show
            if outcome.insertedCount > 0 {
                updated.unseenEpisodeCount += outcome.insertedCount
            }
            showStore.update(updated)
        }
    }
}

// MARK: - Sidebar

struct DashboardSidebar: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore
    @Binding var mode: AppMode
    @ObservedObject var model: DashboardModel

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        VStack(spacing: 0) {
            ModeSwitcher(mode: $mode)

            SidebarSwitcherDivider()

            showList
                #if os(iOS)
                // Collapsed, the detail column (and its empty state) is off
                // screen, so the list carries it instead of sitting blank.
                .overlay {
                    if showStore.shows.isEmpty && horizontalSizeClass == .compact {
                        NoShowsView { model.showingAddSheet = true }
                    }
                }
                #endif

            // The Mac keeps its bottom-of-sidebar add row. On iOS the toolbar's
            // Add Show is always right there, and the row made a third Add
            // Show on the empty screen while taking height from the list.
            #if os(macOS)
            Divider()

            addShowButton
            #endif
        }
        .modifier(CollapsedSidebarChrome())
        .navigationSplitViewColumnWidth(min: 200, ideal: 250)
        #if os(macOS)
        .navigationTitle("Shows")
        #else
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.refreshAllShows(showStore: showStore, force: true) }
                } label: {
                    Label("Refresh All", systemImage: "arrow.clockwise")
                }
                .help("Check every show for new episodes")
                .disabled(model.isRefreshingAll)
            }
            ToolbarItem {
                Button {
                    model.showingAddSheet = true
                } label: {
                    Label("Add Show", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $model.showingAddSheet) {
            AddShowSheet { newShow in
                model.selectedShowID = newShow.id
            }
        }
        .alert("Error", isPresented: .init(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
            }
        }
        .alert("Delete Show", isPresented: .init(
            get: { model.showToDelete != nil },
            set: { if !$0 { model.showToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { model.showToDelete = nil }
            Button("Delete", role: .destructive) {
                if let show = model.showToDelete {
                    if model.selectedShowID == show.id { model.selectedShowID = nil }
                    showStore.delete(show)
                }
                model.showToDelete = nil
            }
        } message: {
            if let show = model.showToDelete {
                Text("Are you sure you want to delete \"\(show.title)\"? This cannot be undone.")
            }
        }
        .onAppear {
            // Collapsed split view: auto-selecting would push the show's
            // detail screen instead of landing on the list.
            #if os(iOS)
            if horizontalSizeClass == .compact && !ScreenshotDemo.isActive { return }
            #endif
            if model.selectedShowID == nil {
                model.selectedShowID = showStore.shows.first?.id
            }
        }
        .onChange(of: model.selectedShowID) { _, newValue in
            // Opening a show clears its "new episodes" badge immediately.
            if let id = newValue, var show = showStore.show(id: id), show.unseenEpisodeCount != 0 {
                show.unseenEpisodeCount = 0
                showStore.update(show)
            }
        }
        .task {
            await model.refreshAllShows(showStore: showStore, force: false)
        }
    }

    // MARK: Sidebar pieces (split out so each expression type-checks quickly)

    private var showList: some View {
        List(selection: $model.selectedShowID) {
            ForEach(showStore.shows) { show in
                ShowRowView(show: show)
                    .tag(show.id)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button(role: .destructive) {
                            model.showToDelete = show
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .onDrop(of: [.fileURL], isTargeted: Binding(
                        get: { model.dropTargetedShowID == show.id },
                        set: { targeted in
                            model.dropTargetedShowID = targeted
                                ? show.id
                                : (model.dropTargetedShowID == show.id ? nil : model.dropTargetedShowID)
                        }
                    )) { providers in
                        handleAudioDrop(providers, onto: show)
                    }
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(model.dropTargetedShowID == show.id ? 0.15 : 0))
                    )
            }
            .onMove { offsets, destination in
                showStore.move(fromOffsets: offsets, toOffset: destination)
            }
            .onDelete { offsets in
                if let index = offsets.first {
                    model.showToDelete = showStore.shows[index]
                }
            }
        }
        .listStyle(.sidebar)
    }

    #if os(macOS)
    private var addShowButton: some View {
        Button {
            model.showingAddSheet = true
        } label: {
            Label("Add Show", systemImage: "plus")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding()
    }
    #endif

    /// An audio file dropped onto a show: import it as a Studio document
    /// pre-associated with the show, then switch to Studio.
    private func handleAudioDrop(_ providers: [NSItemProvider], onto show: Show) -> Bool {
        DashboardDrop.handle(providers, onto: show, appState: appState, mode: $mode)
    }
}

// MARK: - Empty state

/// Shown wherever the user lands with no shows yet: the detail column on
/// regular width, the list itself when the split view is collapsed.
private struct NoShowsView: View {
    let onAdd: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Shows", systemImage: "mic.slash")
        } description: {
            Text("Add a show to see its feed, episodes, and links here.")
        } actions: {
            Button("Add Show", action: onAdd)
        }
    }
}

// MARK: - Detail

struct DashboardDetail: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore
    @Binding var mode: AppMode
    @ObservedObject var model: DashboardModel

    var body: some View {
        if let id = model.selectedShowID, showStore.show(id: id) != nil {
            ShowDetailView(showID: id)
                .onDrop(of: [.fileURL], isTargeted: $model.detailDropTargeted) { providers in
                    guard let show = showStore.show(id: id) else { return false }
                    return handleAudioDrop(providers, onto: show)
                }
                .overlay {
                    if model.detailDropTargeted, let show = showStore.show(id: id) {
                        dropAffordance(showTitle: show.title)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: model.detailDropTargeted)
        } else if showStore.shows.isEmpty {
            NoShowsView { model.showingAddSheet = true }
        } else {
            ContentUnavailableView(
                "Select a Show",
                systemImage: "sidebar.left",
                description: Text("Choose a show from the sidebar to view its details.")
            )
        }
    }

    private func handleAudioDrop(_ providers: [NSItemProvider], onto show: Show) -> Bool {
        DashboardDrop.handle(providers, onto: show, appState: appState, mode: $mode)
    }

    /// Full-bleed affordance shown over the detail while a file drag hovers,
    /// signalling the drop will import an episode for this show.
    private func dropAffordance(showTitle: String) -> some View {
        ZStack {
            Color.accentColor.opacity(0.08)
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 3, dash: [12, 8])
                )
                .padding(16)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 40, weight: .medium))
                Text("Drop to start an episode for \"\(showTitle)\"")
                    .font(.headline)
            }
            .foregroundStyle(Color.accentColor)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Drop to import

/// Shared audio-drop import used by both the Dashboard sidebar rows and the
/// detail: import the dropped file as a Studio document pre-associated with the
/// show, then switch to Studio.
private enum DashboardDrop {
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "mp4", "m4b", "m4p", "wav", "wave", "aiff", "aif"
    ]

    @MainActor
    static func handle(_ providers: [NSItemProvider], onto show: Show, appState: AppState, mode: Binding<AppMode>) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  supportedExtensions.contains(url.pathExtension.lowercased()) else { return }
            Task { @MainActor in
                await appState.addDocument(from: url, show: show)
                mode.wrappedValue = .studio
            }
        }
        return true
    }
}

// MARK: - Show Row

struct ShowRowView: View {
    let show: Show
    @Environment(\.colorScheme) private var colorScheme
    @State private var badgeTint: DocumentTint?

    var body: some View {
        HStack(spacing: 12) {
            ShowArtworkView(show: show, cornerRadius: 6)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(show.title)
                    .font(.headline)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if show.unseenEpisodeCount > 0 {
                Text("\(show.unseenEpisodeCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((show.customAccentTint ?? badgeTint)?.resolved(for: colorScheme) ?? Color.accentColor, in: Capsule())
                    .help("\(show.unseenEpisodeCount) new episode\(show.unseenEpisodeCount == 1 ? "" : "s")")
            }
        }
        .padding(.vertical, 4)
        .task(id: show.artworkData?.count ?? -1) {
            badgeTint = await Self.tint(for: show.artworkData)
        }
    }

    /// "Artist · 3 days ago" caption; either part may be missing.
    private var subtitle: String {
        var parts: [String] = []
        if !show.artistName.isEmpty { parts.append(show.artistName) }
        if let date = show.latestEpisode?.releaseDate {
            parts.append(date.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    @concurrent
    private nonisolated static func tint(for data: Data?) async -> DocumentTint? {
        ArtworkColorExtractor.uiTint(for: data)
    }
}

// MARK: - Show Artwork

/// Artwork for a show: cached data first, then the remote URL, then a
/// placeholder.
struct ShowArtworkView: View {
    let show: Show
    var cornerRadius: CGFloat = 6

    var body: some View {
        Group {
            if let data = show.artworkData, let image = PlatformImage(data: data) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let urlString = show.artworkURL, let url = URL(string: urlString) {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    placeholder
                }
            } else {
                placeholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.secondary.opacity(0.2))
            .overlay {
                Image(systemName: "mic")
                    .foregroundStyle(.tertiary)
            }
    }
}
