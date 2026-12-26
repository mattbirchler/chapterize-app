//
//  ExportReviewSheet.swift
//  ChapterPod
//
//  Shown before the save panel: everything that is about to be written
//  into the MP3 (artwork, title, show, every chapter with its image and
//  link) plus any problems worth fixing first.
//

import SwiftUI

struct ExportReviewSheet: View {
    let episode: Episode
    /// Set when a Birchcast account is connected: the sheet then offers to
    /// send the episode there as well as saving it.
    var birchcast: BirchcastOption? = nil
    let onFinish: (_ export: Bool) -> Void

    struct BirchcastOption {
        /// "Send to Birchcast", or "Update Birchcast Draft" for an episode
        /// that already has one.
        var title: String
        /// True when the sheet was opened to send, so Return sends.
        var isDefault: Bool
        var action: () -> Void
    }

    private var untitled: [Chapter] {
        episode.chapters.filter { $0.title.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Start times (to a tenth of a second) used by more than one chapter.
    private var sharedStarts: [TimeInterval] {
        Dictionary(grouping: episode.chapters, by: { ($0.startTime * 10).rounded() })
            .filter { $0.value.count > 1 }
            .keys.sorted().map { $0 / 10 }
    }

    private var warnings: [String] {
        var list: [String] = []
        if episode.chapters.isEmpty { list.append("The episode has no chapters.") }
        if !untitled.isEmpty {
            let times = untitled.map { MacTime.format($0.startTime) }.joined(separator: ", ")
            list.append("\(untitled.count) chapter\(untitled.count == 1 ? " has" : "s have") no title (\(times)).")
        }
        if !sharedStarts.isEmpty {
            list.append("More than one chapter starts at \(sharedStarts.map { MacTime.format($0) }.joined(separator: ", ")).")
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(20)
            Divider()
            if !warnings.isEmpty {
                warningBox
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
            }
            chapterList
            Divider()
            // One row when it fits. With the Birchcast button on an iPhone
            // it does not, and the summary moves to its own line.
            ViewThatFits(in: .horizontal) {
                HStack {
                    summary
                    Spacer()
                    buttons
                }
                VStack(alignment: .trailing, spacing: 10) {
                    summary.frame(maxWidth: .infinity, alignment: .leading)
                    HStack { buttons }
                }
            }
            .padding(16)
        }
        #if os(macOS)
        .frame(width: 560, height: 620)
        #endif
    }

    private var summary: some View {
        Text(summaryLine)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Cancel") { onFinish(false) }
            .keyboardShortcut(.cancelAction)
        if let birchcast {
            if birchcast.isDefault {
                Button("Export\u{2026}") { onFinish(true) }
                Button(birchcast.title, action: birchcast.action)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(birchcast.title, action: birchcast.action)
                Button("Export\u{2026}") { onFinish(true) }
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            Button("Export\u{2026}") { onFinish(true) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var summaryLine: String {
        let withLinks = episode.chapters.filter { $0.linkURL != nil }.count
        let withImages = episode.chapters.filter { $0.imageData != nil }.count
        return "\(withLinks) link\(withLinks == 1 ? "" : "s") \u{00B7} \(withImages) image\(withImages == 1 ? "" : "s")"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Thumbnail(data: episode.artwork, size: 96, radius: 10, placeholder: "photo")
            VStack(alignment: .leading, spacing: 4) {
                Text("Export MP3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(episode.title.isEmpty ? "Untitled Episode" : episode.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                if let show = episode.showName, !show.isEmpty {
                    Text(show)
                        .foregroundStyle(.secondary)
                }
                Text("\(episode.chapters.count) chapter\(episode.chapters.count == 1 ? "" : "s") \u{00B7} \(TimeFormatter.durationString(from: episode.duration))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if episode.artwork == nil {
                    Text("No episode artwork")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var warningBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(warnings, id: \.self) { warning in
                Label {
                    Text(warning)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var chapterList: some View {
        List(episode.chapters) { chapter in
            HStack(alignment: .center, spacing: 10) {
                Text(MacTime.format(chapter.startTime))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 56, alignment: .trailing)
                Thumbnail(data: chapter.imageData, size: 36, radius: 5, placeholder: nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(chapter.title.isEmpty ? "Untitled" : chapter.title)
                        .foregroundStyle(chapter.title.isEmpty ? .secondary : .primary)
                        .italic(chapter.title.isEmpty)
                        .lineLimit(1)
                    if let url = chapter.linkURL {
                        Link(destination: url) {
                            Text(url.absoluteString)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .help(url.absoluteString)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
        #if os(macOS)
        .listStyle(.inset(alternatesRowBackgrounds: true))
        #else
        .listStyle(.plain)
        #endif
        .overlay {
            if episode.chapters.isEmpty {
                Text("No chapters")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A square image decoded off the main thread, or an empty well.
private struct Thumbnail: View {
    let data: Data?
    let size: CGFloat
    let radius: CGFloat
    let placeholder: String?
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius)
                .fill(Color.secondary.opacity(data == nil ? 0.12 : 0.2))
            if let image, data != nil {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let placeholder {
                Image(systemName: placeholder)
                    .font(.system(size: size / 3))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .accessibilityHidden(data == nil)
        .task(id: data) {
            guard let data else { image = nil; return }
            image = ArtworkThumbnailStore.cachedThumbnail(for: data)
            if image == nil { image = await ArtworkThumbnailStore.thumbnail(for: data) }
        }
    }
}
