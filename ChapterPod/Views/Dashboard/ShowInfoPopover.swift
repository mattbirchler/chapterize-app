//
//  ShowInfoPopover.swift
//  ChapterPod
//
//  Reference metadata for a show (feed/store URLs, IDs, description) with
//  one-tap copy, shown from the detail header's Info chip. Ported from the
//  Podcast Dashboard project, adapted to Show/ShowStore.
//

import SwiftUI
import ImageIO

struct ShowInfoPopover: View {
    let showID: UUID

    @EnvironmentObject private var showStore: ShowStore

    var body: some View {
        if let show = showStore.show(id: showID) {
            content(for: show)
        }
    }

    private func content(for show: Show) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Show Info")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 9) {
                    InfoCopyRow(label: "Title", value: show.title)
                    if !show.artistName.isEmpty {
                        InfoCopyRow(label: "Artist", value: show.artistName)
                    }
                    if let genre = show.genre {
                        InfoCopyRow(label: "Genre", value: genre)
                    }
                    if let feedURL = show.feedURL, !feedURL.isEmpty {
                        InfoCopyRow(label: "RSS Feed", value: feedURL)
                    }
                    if let appleURL = show.applePodcastsURL {
                        InfoCopyRow(label: "Apple URL", value: appleURL)
                    }
                    if let podcastId = show.podcastId {
                        InfoCopyRow(label: "Podcast ID", value: podcastId)
                    }
                    if let artworkURL = show.artworkURL {
                        InfoCopyRow(label: "Artwork", value: artworkURL)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    EditableInfoRow(
                        label: "Spotify",
                        placeholder: "https://open.spotify.com/show/...",
                        url: urlBinding(\.spotifyURL)
                    )
                    EditableInfoRow(
                        label: "Castro",
                        placeholder: "https://castro.fm/podcast/...",
                        url: urlBinding(\.castroURL)
                    )
                    EditableInfoRow(
                        label: "YouTube",
                        placeholder: "https://youtube.com/@channel",
                        url: urlBinding(\.youtubeChannelURL)
                    )
                }

                Divider()

                AccentColorRow(show: show)

                if let description = show.showDescription, !description.isEmpty {
                    Divider()
                    InfoCopyRow(label: "Description", value: description, isMultiline: true)
                }
            }
            .padding(16)
        }
        #if os(macOS)
        .frame(width: 420, height: 480)
        #endif
    }

    /// Binding into a Show URL field that persists through the store.
    private func urlBinding(_ keyPath: WritableKeyPath<Show, String?>) -> Binding<String?> {
        Binding(
            get: { showStore.show(id: showID)?[keyPath: keyPath] },
            set: { newValue in
                guard var show = showStore.show(id: showID) else { return }
                show[keyPath: keyPath] = newValue
                showStore.update(show)
            }
        )
    }
}

/// The show's accent override: a color well that starts from whatever color
/// the UI is currently using, plus a reset back to automatic. Commits are
/// debounced because a drag in the system color panel fires the binding per
/// tick, and every ShowStore.update rewrites shows.json (artwork included)
/// and notifies sync.
private struct AccentColorRow: View {
    let show: Show

    @EnvironmentObject private var showStore: ShowStore
    @State private var pendingColor: CGColor?
    @State private var commitTask: Task<Void, Never>?
    @State private var automaticColor = CGColor(srgbRed: 0.0, green: 0.53, blue: 1.0, alpha: 1)

    var body: some View {
        HStack(spacing: 10) {
            Text("Accent")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)

            ColorPicker("Accent color", selection: colorSelection, supportsOpacity: false)
                .labelsHidden()

            Text(show.accentColorHex ?? "Automatic")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 6)

            if show.accentColorHex != nil {
                Button("Reset") {
                    resetToAutomatic()
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .help("Return to the artwork-derived color")
            }
        }
        .task(id: show.artworkData?.count ?? -1) {
            if let dominant = await Self.dominantColor(for: show.artworkData) {
                automaticColor = dominant
            }
        }
    }

    private var colorSelection: Binding<CGColor> {
        Binding(
            get: {
                if let pendingColor { return pendingColor }
                if let hex = show.accentColorHex, let c = ShowAccentColor.components(from: hex) {
                    return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
                }
                return automaticColor
            },
            set: { newColor in
                pendingColor = newColor
                commitTask?.cancel()
                commitTask = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    commit(newColor)
                }
            }
        )
    }

    private func commit(_ color: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let srgb = color.converted(to: space, intent: .defaultIntent, options: nil),
              let comps = srgb.components, comps.count >= 3,
              var updated = showStore.show(id: show.id) else { return }
        let hex = ShowAccentColor.hexString(red: comps[0], green: comps[1], blue: comps[2])
        guard updated.accentColorHex != hex else { return }
        updated.accentColorHex = hex
        showStore.update(updated)
    }

    private func resetToAutomatic() {
        commitTask?.cancel()
        pendingColor = nil
        guard var updated = showStore.show(id: show.id), updated.accentColorHex != nil else { return }
        updated.accentColorHex = nil
        showStore.update(updated)
    }

    @concurrent
    private nonisolated static func dominantColor(for data: Data?) async -> CGColor? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return ArtworkColorExtractor.dominantColor(from: image)
    }
}

/// Label | truncated value | copy icon. Multiline variant stacks the value
/// under the label for long text like descriptions.
private struct InfoCopyRow: View {
    let label: String
    let value: String
    var isMultiline = false

    @State private var showCopied = false

    var body: some View {
        if isMultiline {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    labelText
                    Spacer()
                    copyButton
                }
                Text(value)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(spacing: 10) {
                labelText
                    .frame(width: 84, alignment: .leading)
                Text(value)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 6)
                copyButton
            }
        }
    }

    private var labelText: some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var copyButton: some View {
        Button {
            ClipboardManager.copy(value)
            withAnimation { showCopied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation { showCopied = false }
            }
        } label: {
            Image(systemName: showCopied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(showCopied ? Color.green : Color.accentColor)
        }
        .buttonStyle(.plain)
        .help("Copy \(label)")
    }
}

/// A service URL row that can be copied when set and edited inline.
private struct EditableInfoRow: View {
    let label: String
    let placeholder: String
    @Binding var url: String?

    @State private var isEditing = false
    @State private var input = ""
    @State private var showCopied = false

    var body: some View {
        if isEditing {
            HStack(spacing: 8) {
                TextField(placeholder, text: $input)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()
                Button("Save") {
                    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    url = trimmed.isEmpty ? nil : trimmed
                    isEditing = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("Cancel") {
                    isEditing = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            HStack(spacing: 10) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 84, alignment: .leading)
                if let value = url, !value.isEmpty {
                    Text(value)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text("Not set")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if let value = url, !value.isEmpty {
                    Button {
                        ClipboardManager.copy(value)
                        withAnimation { showCopied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            withAnimation { showCopied = false }
                        }
                    } label: {
                        Image(systemName: showCopied ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(showCopied ? Color.green : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .help("Copy \(label) URL")
                }
                Button {
                    input = url ?? ""
                    isEditing = true
                } label: {
                    Image(systemName: url == nil || url?.isEmpty == true ? "plus" : "pencil")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help(url == nil || url?.isEmpty == true ? "Add \(label) URL" : "Edit \(label) URL")
            }
        }
    }
}
