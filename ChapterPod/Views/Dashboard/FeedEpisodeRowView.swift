//
//  FeedEpisodeRowView.swift
//  ChapterPod
//
//  One published episode from the show's feed: copy the title, download the
//  audio, copy the Apple Podcasts URL or embed code, and read/copy the show
//  notes as HTML or Markdown. Ported from the Podcast Dashboard project's
//  EpisodeRowView.
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct FeedEpisodeRowView: View {
    let episode: FeedEpisode
    /// The show's numeric iTunes ID; nil for RSS-only and feed-less shows
    /// (Apple URL and embed chips are hidden without it).
    let itunesID: String?
    /// Featured (latest-episode) treatment: tinted gradient card + New badge.
    var isFeatured = false
    var featuredTint: Color = .accentColor
    /// Playback. `onPlayToggle` nil hides the play button entirely; the two
    /// flags come from the Dashboard's player rather than being observed here,
    /// so a ticking playhead does not re-render the whole episode list.
    var isCurrentEpisode = false
    var isPlaying = false
    var onPlayToggle: (() -> Void)?

    @State private var isExpanded = false
    @State private var showCopiedTitle = false
    @State private var isDownloading = false
    @State private var rowWidth: CGFloat = 0

    /// Below this the badge and buttons squeeze the title down to a few words
    /// per line ("Zosia Mamet and Jake S...").
    private static let narrowRowMaxWidth: CGFloat = 460

    private var isNarrow: Bool {
        rowWidth > 0 && rowWidth < Self.narrowRowMaxWidth
    }
    @State private var downloadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                artworkView

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(episode.title)
                            .font(.headline)
                            .lineLimit(isExpanded ? nil : 2)
                        Button {
                            ClipboardManager.copy(episode.title)
                            withAnimation { showCopiedTitle = true }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                withAnimation { showCopiedTitle = false }
                            }
                        } label: {
                            Image(systemName: showCopiedTitle ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(showCopiedTitle ? Color.green : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .help("Copy episode title")
                        Spacer(minLength: 8)
                        if !isNarrow {
                            trailingControls
                        }
                    }

                    // Narrow rows hand the title the whole line and park the
                    // badge and buttons beside the date instead, where there
                    // is room to spare.
                    let meta = episode.formattedMeta
                    if isNarrow {
                        HStack(spacing: 8) {
                            Text(meta)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            trailingControls
                        }
                    } else if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    chipRow
                        .padding(.top, 5)
                }
            }

            if let error = downloadError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if isExpanded {
                showNotesPanel
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            rowWidth = newWidth
        }
        .background {
            if isFeatured {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(
                        colors: [featuredTint.opacity(0.22), featuredTint.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(featuredTint.opacity(0.3)))
            } else {
                RoundedRectangle(cornerRadius: 12).fill(cardBackground)
            }
        }
        .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
    }

    private var cardBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    @ViewBuilder
    private var artworkView: some View {
        if let artworkURL = episode.artworkURL, let url = URL(string: artworkURL) {
            AsyncImage(url: url) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.gray.opacity(0.3))
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 9))
        } else {
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 44, height: 44)
        }
    }

    @ViewBuilder
    private var playButton: some View {
        if let onPlayToggle, episode.episodeURL != nil {
            Button(action: onPlayToggle) {
                Image(systemName: isCurrentEpisode && isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(isCurrentEpisode ? featuredTint : Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(isCurrentEpisode && isPlaying ? "Pause" : "Play episode")
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        if let episodeURL = episode.episodeURL {
            Button {
                Task { await downloadAudio(from: episodeURL) }
            } label: {
                if isDownloading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .buttonStyle(.plain)
            .disabled(isDownloading)
            .help("Download audio file")
        }
    }

    private var hasNotes: Bool {
        episode.rssDescription != nil
            || !(episode.episodeDescription ?? "").isEmpty
    }

    private var isNewRelease: Bool {
        guard let date = episode.releaseDate else { return false }
        return Date().timeIntervalSince(date) < 7 * 24 * 3600
    }

    @ViewBuilder
    private var trailingControls: some View {
        if isFeatured && isNewRelease {
            Text("New")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(featuredTint, in: Capsule())
        }
        playButton
        downloadButton
    }

    /// Scrolls sideways rather than squeezing: three chips in a narrow row
    /// were truncating to "Cop...", "Em..." and "Sho...".
    private var chipRow: some View {
        ScrollView(.horizontal) {
            chips
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private var chips: some View {
        HStack(spacing: 6) {
            if let appleURL = applePodcastsURL {
                ActionChip(label: "Copy URL", systemImage: "doc.on.doc", showsCopiedFeedback: true) {
                    ClipboardManager.copy(appleURL)
                }
            }

            if let embedCode = embedCode {
                ActionChip(label: "Embed", systemImage: "chevron.left.forwardslash.chevron.right", showsCopiedFeedback: true) {
                    ClipboardManager.copy(embedCode)
                }
            }

            // RSS-only episode (not yet in Apple's index): the Apple URL/embed
            // would be dead links, so offer the working enclosure URL instead.
            if episode.trackId == 0, let mp3URL = episode.episodeURL {
                ActionChip(label: "MP3", systemImage: "doc.on.doc", showsCopiedFeedback: true) {
                    ClipboardManager.copy(mp3URL)
                }
                .help("Apple hasn't indexed this episode yet, so this copies the direct MP3 link")
            }

            if hasNotes {
                ActionChip(
                    label: isExpanded ? "Hide Notes" : "Show Notes",
                    systemImage: isExpanded ? "chevron.up" : "chevron.down"
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                }
            }
        }
    }

    private var showNotesPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Show Notes")
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if let html = episode.rssDescription {
                    ActionChip(label: "HTML", isCompact: true, showsCopiedFeedback: true) {
                        ClipboardManager.copy(html)
                    }
                    ActionChip(label: "Markdown", isCompact: true, showsCopiedFeedback: true) {
                        ClipboardManager.copy(HTMLToMarkdown.convert(html))
                    }
                }
            }

            Text(renderedNotes)
                .font(.subheadline)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(panelBackground, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private var panelBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .tertiarySystemBackground)
        #endif
    }

    /// Show notes as formatted text: RSS HTML → Markdown → AttributedString,
    /// falling back to the plain description when unavailable or unparsable.
    private var renderedNotes: AttributedString {
        if let html = episode.rssDescription {
            let markdown = HTMLToMarkdown.convert(html)
            if let attributed = try? AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                return attributed
            }
        }
        return AttributedString(episode.episodeDescription ?? "")
    }

    // MARK: - Apple links

    private var episodeSlug: String {
        episode.title
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\s-]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Apple Podcasts episode URL. Nil for un-indexed (trackId == 0) episodes
    /// or shows without an iTunes ID, where the link would be dead.
    private var applePodcastsURL: String? {
        guard episode.trackId != 0, let itunesID else { return nil }
        let trackId = episode.trackId
        return "https://podcasts.apple.com/us/podcast/\(episodeSlug)/id\(itunesID)?i=\(trackId)&itscg=30200&itsct=podcast_box&ls=1&mttnsubad=\(trackId)"
    }

    /// Apple Podcasts embed player iframe. Same dead-link guard as the URL.
    private var embedCode: String? {
        guard episode.trackId != 0, let itunesID else { return nil }
        let trackId = episode.trackId
        let embedURL = "https://embed.podcasts.apple.com/us/podcast/\(episodeSlug)/id\(itunesID)?i=\(trackId)&amp;itscg=30200&amp;itsct=podcast_box_player&amp;ls=1&amp;mttnsubad=\(trackId)&amp;theme=auto"
        return """
        <iframe height="175" width="100%" title="Media player" src="\(embedURL)" id="embedPlayer" style="border:0;border-radius:12px;width:100%;height:175px;max-width:660px" sandbox="allow-forms allow-popups allow-same-origin allow-scripts allow-top-navigation-by-user-activation" allow="autoplay *; encrypted-media *; clipboard-write"></iframe>
        """
    }

    // MARK: - Download

    private func downloadAudio(from urlString: String) async {
        guard let url = URL(string: urlString) else {
            downloadError = "Invalid URL"
            return
        }

        isDownloading = true
        downloadError = nil

        do {
            let (tempURL, response) = try await URLSession.shared.download(from: url)

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                throw URLError(.badServerResponse)
            }

            let fileName = suggestedFileName(from: response, url: url)

            #if os(macOS)
            saveFileWithPanel(tempURL: tempURL, suggestedName: fileName)
            #else
            saveFileToDocuments(tempURL: tempURL, fileName: fileName)
            #endif
        } catch {
            downloadError = "Download failed: \(error.localizedDescription)"
        }

        isDownloading = false
    }

    private func suggestedFileName(from response: URLResponse, url: URL) -> String {
        if let suggestedName = response.suggestedFilename, !suggestedName.isEmpty {
            return suggestedName
        }

        let sanitizedTitle = episode.title
            .replacingOccurrences(of: "[^a-zA-Z0-9\\s]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .prefix(50)

        return "\(sanitizedTitle).mp3"
    }

    #if os(macOS)
    private func saveFileWithPanel(tempURL: URL, suggestedName: String) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.audio, .mp3]
        savePanel.nameFieldStringValue = suggestedName
        savePanel.canCreateDirectories = true

        if savePanel.runModal() == .OK, let destinationURL = savePanel.url {
            do {
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            } catch {
                downloadError = "Failed to save file: \(error.localizedDescription)"
            }
        }
    }
    #else
    private func saveFileToDocuments(tempURL: URL, fileName: String) {
        do {
            let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let destinationURL = documentsURL.appendingPathComponent(fileName)

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        } catch {
            downloadError = "Failed to save file: \(error.localizedDescription)"
        }
    }
    #endif
}

#Preview {
    FeedEpisodeRowView(
        episode: FeedEpisode(
            trackId: 1,
            title: "Episode 100: The Future of Podcasting",
            episodeDescription: "In this episode, we discuss the future of podcasting.",
            rssDescription: "<p>In this episode, we discuss the <strong>future of podcasting</strong>.</p>",
            releaseDate: Date(),
            durationMillis: 3_600_000,
            episodeURL: "https://example.com/episode.mp3"
        ),
        itunesID: "123456789"
    )
    .padding()
}

// MARK: - Shared meta text

extension FeedEpisode {
    /// "Jul 18 · 1:12:04" style date-and-duration line.
    var formattedMeta: String {
        var parts: [String] = []
        if let date = releaseDate {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if let millis = durationMillis, millis > 0 {
            let hours = millis / 3_600_000
            let minutes = (millis % 3_600_000) / 60_000
            let seconds = (millis % 60_000) / 1000
            parts.append(hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
                : String(format: "%d:%02d", minutes, seconds))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Expandable Episode Row

/// Older episodes render as a compact one-line row that expands in place to
/// the full card, so every action stays one tap away without the list
/// drowning in chips.
struct ExpandableEpisodeRow: View {
    let episode: FeedEpisode
    let itunesID: String?
    var isCurrentEpisode = false
    var isPlaying = false
    var onPlayToggle: (() -> Void)?

    @State private var isExpanded = false

    var body: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded = false }
                } label: {
                    Label("Collapse", systemImage: "chevron.up")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                FeedEpisodeRowView(
                    episode: episode,
                    itunesID: itunesID,
                    isCurrentEpisode: isCurrentEpisode,
                    isPlaying: isPlaying,
                    onPlayToggle: onPlayToggle
                )
            }
        } else {
            // The play button is a sibling of the expand button, not nested
            // inside its label, so both stay independently tappable.
            HStack(spacing: 10) {
                compactPlayButton

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded = true }
                } label: {
                    compactRow
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                #if os(macOS)
                RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
                #else
                RoundedRectangle(cornerRadius: 9).fill(Color(uiColor: .secondarySystemBackground))
                #endif
            }
        }
    }

    @ViewBuilder
    private var compactPlayButton: some View {
        if let onPlayToggle, episode.episodeURL != nil {
            Button(action: onPlayToggle) {
                Image(systemName: isCurrentEpisode && isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.body)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(isCurrentEpisode && isPlaying ? "Pause" : "Play episode")
        }
    }

    /// One line when the title fits beside the date; otherwise the title gets
    /// two lines with the date under it. The single line used to win no matter
    /// what, which on a narrow row read "Thrive: The..." next to a date shown
    /// in full.
    private var compactRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                compactArtwork

                Text(episode.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                Spacer(minLength: 8)

                compactMeta

                compactChevron
            }

            HStack(spacing: 10) {
                compactArtwork

                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    compactMeta
                }

                Spacer(minLength: 8)

                compactChevron
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var compactMeta: some View {
        Text(episode.formattedMeta)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var compactChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }

    @ViewBuilder
    private var compactArtwork: some View {
        if let artworkURL = episode.artworkURL, let url = URL(string: artworkURL) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 5).fill(Color.gray.opacity(0.3))
            }
            .frame(width: 26, height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        } else {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 26, height: 26)
        }
    }
}
