//
//  AddShowSheet.swift
//  ChapterPod
//
//  Add a show by searching Apple Podcasts (or by pasting an Apple Podcasts
//  URL/ID), or from a raw RSS feed URL. Ported from the Podcast Dashboard
//  project's add sheet, including its layout.
//
//  The Apple field is one input, not two: anything that parses as an Apple
//  Podcasts URL or bare collection ID is looked up directly, and anything
//  else is treated as a search term.
//

import SwiftUI

struct AddShowSheet: View {
    var onAdded: (Show) -> Void

    @EnvironmentObject private var showStore: ShowStore
    @Environment(\.dismiss) private var dismiss

    @State private var source: AddSource = .applePodcasts
    @State private var feedInput = ""
    @State private var spotifyInput = ""
    @State private var youtubeInput = ""
    @State private var castroInput = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchResults: [PodcastSearchResult] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchTask: Task<Void, Never>?

    enum AddSource: String, CaseIterable {
        case applePodcasts = "Apple Podcasts"
        case rssFeed = "RSS Feed"

        var feedSource: ShowFeedService.Source {
            switch self {
            case .applePodcasts: return .applePodcasts
            case .rssFeed: return .rssFeed
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Add Show", confirmTitle: "Add", confirmDisabled: confirmDisabled) {
                dismiss()
            } onConfirm: {
                Task { await addShow() }
            }

            Divider()

            VStack(alignment: .leading, spacing: 24) {
                Picker("Add from", selection: $source) {
                    ForEach(AddSource.allCases, id: \.self) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                FeedURLField(source: source, text: $feedInput) {
                    if showsSearchResults {
                        searchTask?.cancel()
                        searchTask = Task { await runSearch(term: trimmedInput, debounce: false) }
                    } else {
                        Task { await addShow() }
                    }
                }

                if showsSearchResults {
                    searchResultsSection
                } else {
                    optionalLinksSection
                }

                if isLoading {
                    SheetLoadingRow(text: "Fetching show...")
                }

                Spacer()
            }
            .padding(24)
        }
        .onChange(of: feedInput) { _, newValue in
            scheduleSearch(for: newValue)
        }
        .onChange(of: source) { _, _ in
            searchTask?.cancel()
            searchResults = []
            hasSearched = false
            isSearching = false
        }
        .onDisappear { searchTask?.cancel() }
        #if os(macOS)
        .frame(width: 420, height: 500)
        #endif
        .background(SheetStyle.backgroundColor)
        .alert("Couldn't Add Show", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            if let errorMessage {
                Text(errorMessage)
            }
        }
    }

    private var trimmedInput: String {
        feedInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the Apple field holds a pasted link or bare collection ID
    /// rather than a search term.
    private var isDirectAppleInput: Bool {
        iTunesAPIService.podcastId(from: trimmedInput) != nil
    }

    private var showsSearchResults: Bool {
        source == .applePodcasts && !trimmedInput.isEmpty && !isDirectAppleInput
    }

    private var confirmDisabled: Bool {
        // With a search term the user picks a result instead, so there is
        // nothing for Add to confirm.
        trimmedInput.isEmpty || isLoading || showsSearchResults
    }

    // MARK: - Sections

    private var optionalLinksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                Text("Optional Links")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text("You can add these later from the show's page.")
                .font(.caption)
                .foregroundStyle(.tertiary)

            OptionalLinkField(
                icon: "music.note",
                iconColor: .green,
                placeholder: "Spotify URL",
                text: $spotifyInput
            )
            OptionalLinkField(
                icon: "play.rectangle.fill",
                iconColor: .red,
                placeholder: "YouTube Channel URL",
                text: $youtubeInput
            )
            OptionalLinkField(
                icon: "radio",
                iconColor: Color(red: 0x50/255.0, green: 0xB0/255.0, blue: 0x6C/255.0),
                placeholder: "Castro URL",
                text: $castroInput
            )
        }
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        if !searchResults.isEmpty {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(searchResults) { result in
                        PodcastSearchResultRow(
                            result: result,
                            isAlreadyAdded: isAlreadyAdded(result),
                            action: { Task { await add(result) } }
                        )
                    }
                }
            }
            .frame(maxHeight: 260)
        } else if isSearching {
            SheetLoadingRow(text: "Searching...")
        } else if hasSearched {
            VStack(spacing: 4) {
                Text("No shows found")
                    .font(.subheadline.weight(.medium))
                Text("Try a different title, or paste the show's Apple Podcasts link.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    private func isAlreadyAdded(_ result: PodcastSearchResult) -> Bool {
        showStore.shows.contains { $0.podcastId == result.podcastId }
    }

    // MARK: - Search

    /// Debounced so a fast typist makes one request, not one per keystroke.
    private func scheduleSearch(for input: String) {
        searchTask?.cancel()
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)

        guard source == .applePodcasts,
              !term.isEmpty,
              iTunesAPIService.podcastId(from: term) == nil
        else {
            searchResults = []
            hasSearched = false
            isSearching = false
            return
        }

        searchTask = Task { await runSearch(term: term, debounce: true) }
    }

    private func runSearch(term: String, debounce: Bool) async {
        if debounce {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }

        isSearching = true
        defer { isSearching = false }

        let results = (try? await iTunesAPIService.shared.searchPodcasts(term: term)) ?? []
        guard !Task.isCancelled else { return }

        searchResults = results
        hasSearched = true
    }

    // MARK: - Add

    private func add(_ result: PodcastSearchResult) async {
        guard !isAlreadyAdded(result), !isLoading else { return }
        searchTask?.cancel()
        isLoading = true
        defer { isLoading = false }

        do {
            var show = try await ShowFeedService.fetchShow(
                source: .applePodcasts,
                input: result.podcastId
            )
            applyOptionalLinks(to: &show)
            finishAdd(show)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addShow() async {
        let input = trimmedInput
        guard !input.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            var show = try await ShowFeedService.fetchShow(source: source.feedSource, input: input)
            if showStore.shows.contains(where: { $0.podcastId == show.podcastId }) {
                errorMessage = "This show has already been added."
                return
            }
            applyOptionalLinks(to: &show)
            finishAdd(show)
        } catch {
            switch source {
            case .applePodcasts:
                errorMessage = error.localizedDescription
            case .rssFeed:
                errorMessage = "Couldn't read that RSS feed. Check the URL and try again."
            }
        }
    }

    private func applyOptionalLinks(to show: inout Show) {
        let spotify = spotifyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let youtube = youtubeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let castro = castroInput.trimmingCharacters(in: .whitespacesAndNewlines)
        show.spotifyURL = spotify.isEmpty ? nil : spotify
        show.youtubeChannelURL = youtube.isEmpty ? nil : youtube
        show.castroURL = castro.isEmpty ? nil : castro
    }

    private func finishAdd(_ show: Show) {
        showStore.add(show)
        onAdded(show)
        dismiss()
    }
}

// MARK: - Shared sheet styling

/// Platform background/field/separator colors used by the add and connect
/// sheets, matching the Podcast Dashboard design.
enum SheetStyle {
    static var backgroundColor: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    static var fieldBackgroundColor: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    static var separatorColor: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
    }
}

/// Cancel | centered title | prominent confirm button header row.
struct SheetHeader: View {
    let title: String
    let confirmTitle: String
    let confirmDisabled: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)

            HStack {
                Button("Cancel", action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                Spacer()

                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(confirmDisabled)
            }
        }
        .padding(.horizontal)
        .padding(.top, 12)
        .frame(height: 64)
        .background(SheetStyle.backgroundColor)
    }
}

/// The required feed URL field: icon + label + "Required" badge over a
/// bordered input.
struct FeedURLField: View {
    let source: AddShowSheet.AddSource
    @Binding var text: String
    var onSubmit: () -> Void

    private var isSearch: Bool { source == .applePodcasts }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: isSearch ? "magnifyingglass" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(.primary)
                Text(isSearch ? "Find a Show" : "RSS Feed URL")
                    .font(.subheadline.weight(.medium))
                Text("Required")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
            }

            TextField(isSearch ? "Search by title, or paste an Apple Podcasts link" : "Paste RSS feed URL", text: $text)
                .textFieldStyle(.plain)
                .padding(10)
                .background(SheetStyle.fieldBackgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(SheetStyle.separatorColor, lineWidth: 1)
                )
                #if os(iOS)
                .textInputAutocapitalization(isSearch ? .sentences : .never)
                .keyboardType(isSearch ? .default : .URL)
                .submitLabel(isSearch ? .search : .done)
                #endif
                .autocorrectionDisabled()
                .onSubmit(onSubmit)
        }
    }
}

/// One Apple Podcasts search result. Shows already in the library stay
/// visible but disabled with an "Added" badge, so it is clear why the show
/// you are looking for cannot be picked.
struct PodcastSearchResultRow: View {
    let result: PodcastSearchResult
    let isAlreadyAdded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                artwork

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(result.artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if result.episodeCount > 0 {
                        Text(result.episodeCount == 1 ? "1 episode" : "\(result.episodeCount) episodes")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isAlreadyAdded {
                    Text("Added")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(SheetStyle.fieldBackgroundColor, in: Capsule())
                }
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isAlreadyAdded)
        .opacity(isAlreadyAdded ? 0.5 : 1)
        .accessibilityLabel("\(result.title), \(result.artistName)")
        .accessibilityHint(isAlreadyAdded ? "Already added" : "Adds this show")
    }

    private var artwork: some View {
        AsyncImage(url: result.artworkURL.flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            SheetStyle.fieldBackgroundColor
                .overlay(
                    Image(systemName: "mic.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                )
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// One optional service link input: colored icon + borderless field on a
/// subdued rounded background.
struct OptionalLinkField: View {
    let icon: String
    let iconColor: Color
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
                .foregroundStyle(iconColor)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()
        }
        .padding(10)
        .background(SheetStyle.fieldBackgroundColor.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(SheetStyle.separatorColor.opacity(0.5), lineWidth: 1)
        )
    }
}

/// Centered spinner + caption row shown while a sheet fetches feed data.
struct SheetLoadingRow: View {
    let text: String

    var body: some View {
        HStack {
            Spacer()
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.vertical, 8)
    }
}

#Preview {
    AddShowSheet { _ in }
        .environmentObject(ShowStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("AddShowPreview"),
            legacyProfilesURL: FileManager.default.temporaryDirectory.appendingPathComponent("none.json")
        ))
}
