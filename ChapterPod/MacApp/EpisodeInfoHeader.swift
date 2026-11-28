//
//  EpisodeInfoHeader.swift
//  ChapterPod
//
//  The strip across the top of an episode: artwork, title, show, and what
//  the file is. Edits go through EpisodeEditor, so they undo like the rest
//  of the window. The inspector below it is only for the selected chapter.
//

#if os(macOS)
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct EpisodeInfoHeader: View {
    @ObservedObject var editor: EpisodeEditor
    @ObservedObject var document: DocumentState
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var showStore: ShowStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                ImageWell(data: document.episode?.artwork, placeholder: "photo", size: 72, compact: true,
                          help: "Episode artwork. Drop an image here, or click to choose one.") { data in
                    editor.setArtwork(data)
                }
                VStack(alignment: .leading, spacing: 3) {
                    CommitField(label: "Title", value: document.episode?.title ?? "", identity: document.id.uuidString,
                                prompt: "Episode title", inlineFont: .title2.weight(.semibold)) { text in
                        editor.setEpisodeTitle(text)
                    }
                    HStack(spacing: 10) {
                        CommitField(label: "Show name", value: document.episode?.showName ?? "",
                                    identity: document.id.uuidString, prompt: "Show name",
                                    inlineFont: .body, secondary: true) { text in
                            editor.setShowName(text)
                        }
                        .frame(maxWidth: 260)
                        showMenu
                    }
                    Text(infoLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var showMenu: some View {
        Menu {
            ForEach(showStore.shows) { show in
                Button(show.title) { appState.associate(documentID: document.id, with: show) }
            }
            if !showStore.shows.isEmpty { Divider() }
            Button("Save as New Show") {
                let name = document.episode?.showName ?? document.episode?.title ?? "New Show"
                appState.saveAsShow(name: name, artwork: document.episode?.artwork)
                if let show = showStore.shows.last { appState.associate(documentID: document.id, with: show) }
            }
        } label: {
            Label(document.showID.flatMap { showStore.show(id: $0)?.title } ?? "No Linked Show",
                  systemImage: "link")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Linking a show fills in the show name and artwork, and lists the episode under that show")
    }

    private var infoLine: String {
        var parts = [TimeFormatter.string(from: document.episode?.duration ?? 0)]
        let count = document.episode?.chapters.count ?? 0
        parts.append("\(count) chapter\(count == 1 ? "" : "s")")
        if let name = document.originalFileName { parts.append(name) }
        if document.audioByteCount > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: document.audioByteCount, countStyle: .file))
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}
#endif
