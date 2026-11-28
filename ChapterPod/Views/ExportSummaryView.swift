//
//  ExportSummaryView.swift
//  ChapterPod
//

import SwiftUI

struct ExportSummaryView: View {
    let episode: Episode
    let onExport: () -> Void

    @Environment(\.dismiss) private var dismiss

    private func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }

    private var emptyTitleChapters: [Chapter] {
        episode.chapters.filter { $0.title.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var duplicateTimestamps: [TimeInterval: [Chapter]] {
        Dictionary(grouping: episode.chapters, by: { $0.startTime })
            .filter { $0.value.count > 1 }
    }

    private var hasWarnings: Bool {
        !emptyTitleChapters.isEmpty || !duplicateTimestamps.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Episode info
                    VStack(spacing: 8) {
                        if let artworkData = episode.artwork,
                           let image = platformImage(from: artworkData) {
                            Image(platformImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 120, maxHeight: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .shadow(radius: 2)
                        }

                        Text(episode.title)
                            .font(.headline)

                        Text("\(episode.chapters.count) chapters \u{00B7} \(TimeFormatter.durationString(from: episode.duration))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color(white: 0.5, opacity: 0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    // Warnings
                    if hasWarnings {
                        VStack(alignment: .leading, spacing: 8) {
                            if !emptyTitleChapters.isEmpty {
                                let timestamps = emptyTitleChapters.map { TimeFormatter.string(from: $0.startTime) }.joined(separator: ", ")
                                let noun = emptyTitleChapters.count == 1 ? "chapter has" : "chapters have"
                                Label {
                                    Text("\(emptyTitleChapters.count) \(noun) no title (\(timestamps))")
                                        .font(.subheadline)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.yellow)
                                }
                            }
                            if !duplicateTimestamps.isEmpty {
                                let timestamps = duplicateTimestamps.keys.sorted().map { TimeFormatter.string(from: $0) }.joined(separator: ", ")
                                let noun = duplicateTimestamps.count == 1 ? "timestamp is" : "timestamps are"
                                Label {
                                    Text("\(duplicateTimestamps.count) \(noun) used by multiple chapters (\(timestamps))")
                                        .font(.subheadline)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.yellow)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color.yellow.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    // Chapters list
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Chapters")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 8)

                        VStack(spacing: 1) {
                            ForEach(episode.chapters) { chapter in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(TimeFormatter.string(from: chapter.startTime))
                                        .font(.body)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 44, alignment: .trailing)

                                    if let imageData = chapter.imageData,
                                       let image = platformImage(from: imageData) {
                                        Image(platformImage: image)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 36, height: 36)
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                                            .font(.body)
                                            .foregroundStyle(chapter.title.isEmpty ? .secondary : .primary)
                                            .italic(chapter.title.isEmpty)

                                        if let url = chapter.linkURL {
                                            Link(destination: url) {
                                                Text(url.absoluteString)
                                                    .font(.caption)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                        }
                                    }

                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.background)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding()
            }
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor))
            #else
            .background(Color(uiColor: .systemGroupedBackground))
            #endif
            .navigationTitle("Export")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        dismiss()
                        onExport()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 300, idealHeight: 450)
        #endif
    }
}

#Preview {
    ExportSummaryView(
        episode: Episode(
            title: "Test Episode",
            duration: 5000,
            chapters: [
                Chapter(startTime: 0, title: "Introduction"),
                Chapter(startTime: 120, title: "Main Topic", linkURL: URL(string: "https://example.com")),
                Chapter(startTime: 120, title: "Duplicate Timestamp"),
                Chapter(startTime: 600, title: "")
            ]
        ),
        onExport: {}
    )
}
