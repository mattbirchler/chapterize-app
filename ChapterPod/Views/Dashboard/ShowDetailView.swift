//
//  ShowDetailView.swift
//  ChapterPod
//
//  Show detail page: hero header with artwork-tinted gradient, app link
//  chips, stat tiles, and the recent episodes feed.
//  Adapted from the Podcast Dashboard project's PodcastDetailView.
//

import SwiftUI

struct ShowDetailView: View {
    let showID: UUID

    @EnvironmentObject private var showStore: ShowStore
    @EnvironmentObject private var audioPlayer: AudioPlayerService
    @EnvironmentObject private var feedPlayback: FeedPlaybackModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var isRefreshing = false
    @State private var errorMessage: String?
    @State private var feedUnreachable = false
    @State private var spotifyURLInput = ""
    @State private var showSpotifyURLAlert = false
    @State private var youtubeURLInput = ""
    @State private var showYouTubeURLAlert = false
    @State private var castroURLInput = ""
    @State private var showCastroURLAlert = false
    @State private var showInfoPopover = false
    @State private var showRatingBreakdown = false
    @State private var showConnectFeedSheet = false
    /// Hero gradient tint derived from artwork; accent until extraction lands.
    @State private var heroTint: Color = .accentColor
    /// Legibility-clamped accent for foreground uses (badge, sparkline);
    /// heroTint stays raw for the low-opacity gradient fallback.
    @State private var accentTintVariants: DocumentTint?
    @State private var contentWidth: CGFloat = 0

    private var show: Show? { showStore.show(id: showID) }

    private var accentTint: Color {
        (show?.customAccentTint ?? accentTintVariants)?.resolved(for: colorScheme) ?? .accentColor
    }

    /// The hero gradient color: the user's custom accent when set, otherwise
    /// the raw artwork-derived color.
    private var effectiveHeroTint: Color {
        show?.customAccentColor ?? heroTint
    }

    /// The wide header puts the chip row beside the artwork and the stat tiles
    /// four across; together they need about this much room before anything
    /// clips.
    private static let wideLayoutMinWidth: CGFloat = 740

    /// Decided by the width this view actually gets, not only the size class:
    /// a split view's detail column is regular width but can be far narrower
    /// than the wide header needs (iPhone Duo's inner display, an iPad sharing
    /// the screen, a small Mac window). A width of 0 means the first layout
    /// pass hasn't measured yet, so the size class stands in.
    private var isCompactWidth: Bool {
        if horizontalSizeClass == .compact { return true }
        return contentWidth > 0 && contentWidth < Self.wideLayoutMinWidth
    }

    /// How stale a show's data must be before an automatic (on-appear)
    /// refresh hits the network. Manual refreshes bypass this.
    private static let autoRefreshInterval: TimeInterval = 10 * 60

    var body: some View {
        if let show {
            content(for: show)
        }
    }

    private func content(for show: Show) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heroHeader(for: show)
                if show.hasFeed {
                    episodesSection(for: show)
                        .padding([.horizontal, .bottom], 20)
                        .padding(.top, 16)
                } else {
                    feedlessHint
                        .padding([.horizontal, .bottom], 20)
                        .padding(.top, 16)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            contentWidth = newWidth
        }
        .navigationTitle(show.title)
        #if os(macOS)
        .navigationSubtitle(show.artistName)
        #else
        // The hero header is the title. A large bar title above it said the
        // same thing twice, and on a short display the pair took half the
        // screen. The title still names the screen for the back stack, the app
        // switcher and VoiceOver.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .toolbar {
            if show.hasFeed {
                ToolbarItem {
                    Button {
                        Task { await refresh(force: true) }
                    } label: {
                        // Spins in place while refreshing. Swapping in a
                        // ProgressView made this a custom-view item, which
                        // iPhone Duo's vertical bar can't hold.
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: isRefreshing)
                    }
                    .disabled(isRefreshing)
                    .keyboardShortcut("r", modifiers: .command)
                }
            }
        }
        .alert("Error", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            if let errorMessage {
                Text(errorMessage)
            }
        }
        .alert("Add Spotify URL", isPresented: $showSpotifyURLAlert) {
            TextField("https://open.spotify.com/show/...", text: $spotifyURLInput)
            Button("Cancel", role: .cancel) { }
            Button("Save") {
                updateShow { $0.spotifyURL = trimmedOrNil(spotifyURLInput) }
            }
        } message: {
            Text("Enter the Spotify URL for this show")
        }
        .alert("Add YouTube Channel", isPresented: $showYouTubeURLAlert) {
            TextField("https://youtube.com/@channel", text: $youtubeURLInput)
            Button("Cancel", role: .cancel) { }
            Button("Save") {
                updateShow { $0.youtubeChannelURL = trimmedOrNil(youtubeURLInput) }
            }
        } message: {
            Text("Enter the YouTube channel URL for this show")
        }
        .alert("Add Castro URL", isPresented: $showCastroURLAlert) {
            TextField("https://castro.fm/podcast/...", text: $castroURLInput)
            Button("Cancel", role: .cancel) { }
            Button("Save") {
                updateShow { $0.castroURL = trimmedOrNil(castroURLInput) }
            }
        } message: {
            Text("Enter the Castro URL for this show")
        }
        .sheet(isPresented: $showConnectFeedSheet) {
            ConnectFeedSheet(showID: showID)
        }
        .task(id: showID) {
            feedUnreachable = false
            await refresh(force: false)
        }
        .task(id: show.artworkData?.count ?? -1) {
            accentTintVariants = await Self.clampedTint(show.artworkData)
            if let color = ArtworkColorExtractor.color(for: show.artworkData) {
                heroTint = color
            } else if let color = await ArtworkColorExtractor.color(for: show.artworkURL) {
                heroTint = color
            } else {
                heroTint = .accentColor
            }
        }
    }

    @concurrent
    private nonisolated static func clampedTint(_ data: Data?) async -> DocumentTint? {
        ArtworkColorExtractor.uiTint(for: data)
    }

    // MARK: - Hero header

    private func heroHeader(for show: Show) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 16) {
                ShowArtworkView(show: show, cornerRadius: 14)
                    .frame(width: 92, height: 92)
                    .shadow(color: effectiveHeroTint.opacity(0.35), radius: 12, y: 6)

                VStack(alignment: .leading, spacing: 3) {
                    Text(show.title)
                        .font(.largeTitle.weight(.bold))
                    if !show.artistName.isEmpty {
                        Text(show.artistName)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    // On compact widths the column beside the artwork is far
                    // too narrow for the chips, so they move to their own
                    // full-width scrolling row below.
                    if show.hasFeed && !isCompactWidth {
                        appChipRow(for: show)
                            .padding(.top, 8)
                    }
                }
                Spacer(minLength: 0)
            }

            if show.hasFeed && isCompactWidth {
                ScrollView(.horizontal) {
                    appChipRow(for: show)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
            }

            if show.hasFeed {
                statTiles(for: show)
            }

            if feedUnreachable {
                Label("Feed unreachable, showing Apple data only", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let data = show.artworkData, let image = PlatformImage(data: data) {
                GeometryReader { geo in
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(1.2)
                        .blur(radius: 40)
                        .saturation(1.4)
                        .opacity(colorScheme == .dark ? 0.55 : 0.40)
                        .clipped()
                }
                .overlay {
                    // Veil: fade the backdrop into the page background so the
                    // header melts into the episode list below.
                    Rectangle()
                        .fill(BackgroundStyle.background)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.35), location: 0.7),
                                    .init(color: .black, location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                // Runs the backdrop on under whatever sits beside the page:
                // the floating sidebar, and iPhone Duo's vertical bar, where
                // it used to stop dead at a white strip. The effect clips the
                // view itself, which also contains the scaled, blurred image.
                .backgroundExtensionEffect()
            } else {
                LinearGradient(
                    colors: [effectiveHeroTint.opacity(0.30), effectiveHeroTint.opacity(0.12), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .horizontal)
            }
        }
    }

    private func appChipRow(for show: Show) -> some View {
        HStack(spacing: 6) {
            if let appleURL = show.applePodcastsURL, let url = URL(string: appleURL) {
                AppLinkChip(title: "Apple", tint: .purple, kind: .link(url))
            }

            if let itunesID = show.itunesID {
                if let url = URL(string: "https://overcast.fm/itunes\(itunesID)") {
                    AppLinkChip(title: "Overcast", tint: .orange, kind: .link(url))
                }
                if let url = URL(string: "https://pca.st/itunes/\(itunesID)") {
                    AppLinkChip(title: "Pocket Casts", tint: .red, kind: .link(url))
                }
            }

            if let spotifyURL = show.spotifyURL, let url = URL(string: spotifyURL) {
                AppLinkChip(title: "Spotify", tint: .green, kind: .link(url))
            } else {
                AppLinkChip(title: "Spotify", tint: .green, kind: .add {
                    spotifyURLInput = ""
                    showSpotifyURLAlert = true
                })
            }

            if let youtubeURL = show.youtubeChannelURL, let url = URL(string: youtubeURL) {
                AppLinkChip(title: "YouTube", tint: .red, kind: .link(url))
            } else {
                AppLinkChip(title: "YouTube", tint: .red, kind: .add {
                    youtubeURLInput = ""
                    showYouTubeURLAlert = true
                })
            }

            if let castroURL = show.castroURL, let url = URL(string: castroURL) {
                AppLinkChip(title: "Castro", tint: Color(red: 0x50/255.0, green: 0xB0/255.0, blue: 0x6C/255.0), kind: .link(url))
            } else {
                AppLinkChip(title: "Castro", tint: Color(red: 0x50/255.0, green: 0xB0/255.0, blue: 0x6C/255.0), kind: .add {
                    castroURLInput = ""
                    showCastroURLAlert = true
                })
            }

            infoChip
        }
        // Chips are labelled with short words; never let a tight container
        // squeeze them down to a vertical stack of letters.
        .fixedSize(horizontal: true, vertical: false)
    }

    private var infoChip: some View {
        Button {
            showInfoPopover = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "info.circle")
                Text("Info")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive())
        }
        .buttonStyle(.plain)
        .help("Show feed and store metadata")
        .popover(isPresented: $showInfoPopover, arrowEdge: .bottom) {
            ShowInfoPopover(showID: showID)
                .presentationCompactAdaptation(.sheet)
        }
    }

    @ViewBuilder
    private func statTiles(for show: Show) -> some View {
        // Four across whenever every tile fits at its natural width; otherwise
        // a two-up grid, since squeezing four leaves nothing but truncation.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                statTileContent(for: show, inSingleRow: true)
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                statTileContent(for: show)
            }
        }
    }

    @ViewBuilder
    private func statTileContent(for show: Show, inSingleRow: Bool = false) -> some View {
        StatTile(
            value: "\(show.episodes.count)",
            caption: "Episodes",
            holdsValueWidth: inSingleRow
        )
        if let cadence = ReleaseCadenceService.cadence(for: show.episodes.compactMap(\.releaseDate)) {
            CadenceTile(cadence: cadence, tint: accentTint, holdsCaptionWidth: inSingleRow)
        } else {
            StatTile(
                value: show.latestEpisode?.releaseDate?
                    .formatted(date: .abbreviated, time: .omitted) ?? "-",
                caption: "Latest",
                holdsValueWidth: inSingleRow
            )
        }
        // Hidden for RSS-added and feed-less shows: Apple has no rating
        // for them, so there is nothing to show and no dash to explain.
        if let average = show.ratingAverage, let count = show.ratingCount {
            Button {
                showRatingBreakdown = true
            } label: {
                StatTile(
                    value: String(format: "%.1f ★", average),
                    caption: count == 1 ? "1 rating" : "\(count) ratings",
                    holdsValueWidth: inSingleRow
                )
            }
            .buttonStyle(.plain)
            .help("Ratings by country")
            .popover(isPresented: $showRatingBreakdown, arrowEdge: .bottom) {
                ShowRatingBreakdownView(showID: showID)
                    .environmentObject(showStore)
                    .presentationCompactAdaptation(.sheet)
            }
        }
        StatTile(
            value: show.lastRefreshed?
                .formatted(.relative(presentation: .named)) ?? "-",
            caption: "Refreshed",
            holdsValueWidth: inSingleRow
        )
    }

    // MARK: - Episodes

    private func episodesSection(for show: Show) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent Episodes")
                    .font(.headline)
                Spacer()
                Text("\(show.episodes.count) episodes loaded")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if show.episodes.isEmpty {
                ContentUnavailableView(
                    "No Episodes",
                    systemImage: "waveform",
                    description: Text("This show doesn't have any episodes yet, or we couldn't load them.")
                )
            } else {
                LazyVStack(spacing: 8) {
                    if let latest = show.sortedEpisodes.first {
                        FeedEpisodeRowView(
                            episode: latest,
                            itunesID: show.itunesID,
                            isFeatured: true,
                            featuredTint: accentTint,
                            isCurrentEpisode: feedPlayback.isCurrent(latest),
                            isPlaying: audioPlayer.isPlaying,
                            onPlayToggle: { feedPlayback.playOrToggle(latest, from: show, using: audioPlayer) }
                        )
                    }
                    ForEach(Array(show.sortedEpisodes.dropFirst())) { episode in
                        ExpandableEpisodeRow(
                            episode: episode,
                            itunesID: show.itunesID,
                            isCurrentEpisode: feedPlayback.isCurrent(episode),
                            isPlaying: audioPlayer.isPlaying,
                            onPlayToggle: { feedPlayback.playOrToggle(episode, from: show, using: audioPlayer) }
                        )
                    }
                }
            }
        }
    }

    private var feedlessHint: some View {
        ContentUnavailableView {
            Label("No Feed Connected", systemImage: "dot.radiowaves.left.and.right")
        } description: {
            Text("Connect this show to its Apple Podcasts page or RSS feed to see episodes, stats, and app links. Your artwork stays as it is.")
        } actions: {
            Button("Connect Feed") {
                showConnectFeedSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 24)
    }

    // MARK: - Refresh

    private func refresh(force: Bool) async {
        guard let current = show, current.hasFeed else { return }

        // Opening a show always clears its "new episodes" badge, even when
        // the network refresh is throttled out.
        if current.unseenEpisodeCount != 0 {
            updateShow { $0.unseenEpisodeCount = 0 }
        }

        let feedIsStale = force
            || current.lastRefreshed.map { Date().timeIntervalSince($0) >= Self.autoRefreshInterval } ?? true

        if feedIsStale {
            isRefreshing = true
            let outcome = await ShowRefreshService.refresh(current)
            isRefreshing = false
            guard !Task.isCancelled else { return }
            if force, let fatal = outcome.fatalError {
                errorMessage = fatal
            }
            feedUnreachable = outcome.feedUnreachable
            var updated = outcome.show
            updated.unseenEpisodeCount = 0
            showStore.update(updated)
        }

        // Runs even when the feed refresh was throttled out, and is itself
        // gated to once every 24 hours (see ShowRatingService).
        await refreshRating()
    }

    /// The Apple Podcasts page is far heavier than the feed, so the rating has
    /// its own 24 hour gate that a manual refresh deliberately does not bypass.
    /// Applied through `updateShow` so it merges with, rather than overwrites,
    /// whatever the feed refresh just wrote.
    private func refreshRating() async {
        guard let current = show,
              let rated = await ShowRatingService.refreshIfNeeded(current),
              !Task.isCancelled
        else { return }

        updateShow {
            $0.ratingAverage = rated.ratingAverage
            $0.ratingCount = rated.ratingCount
            $0.ratingFetchedAt = rated.ratingFetchedAt
        }
    }

    // MARK: - Helpers

    private func updateShow(_ mutate: (inout Show) -> Void) {
        guard var current = showStore.show(id: showID) else { return }
        mutate(&current)
        showStore.update(current)
    }

    private func trimmedOrNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
