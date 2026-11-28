//
//  DocumentRowView.swift
//  ChapterPod
//

import SwiftUI

struct DocumentRowView: View {
    @ObservedObject var document: DocumentState
    @EnvironmentObject private var syncService: CloudSyncService

    var body: some View {
        HStack(spacing: 12) {
            // Artwork thumbnail
            if let artworkData = document.episode?.artwork,
               let image = platformImage(from: artworkData) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 40, height: 40)
                    .overlay {
                        Image(systemName: "waveform")
                            .foregroundStyle(.secondary)
                    }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(documentTitle)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)

                if let episode = document.episode {
                    Text(subtitleText(for: episode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // Only shown when there is something worth saying: a transfer
                // in flight, or a failure the user can act on.
                transferStatusLine
            }

            Spacer(minLength: 0)

            trailingIndicator
        }
        .padding(.vertical, 4)
    }

    // MARK: - Trailing icon

    @ViewBuilder private var trailingIndicator: some View {
        if document.isAwaitingRemoteAudio {
            Image(systemName: "icloud.and.arrow.down")
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse)
                .help(downloadHelp)
                .accessibilityLabel(downloadHelp)
        } else if document.hasEpisode {
            syncStateIcon
        }
    }

    /// Answers "is this episode safely in iCloud yet?" at a glance: a pulsing
    /// up arrow while any of its records (audio included) is still uploading,
    /// a checkmark once the cloud holds everything, and a warning badge when a
    /// save gave up so it can never quietly look finished.
    @ViewBuilder private var syncStateIcon: some View {
        switch syncState {
        case .uploading:
            Image(systemName: "icloud.and.arrow.up")
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse)
                .help(uploadHelp)
                .accessibilityLabel(uploadHelp)
        case .synced:
            Image(systemName: "checkmark.icloud")
                .foregroundStyle(.secondary)
                .help("Synced to iCloud")
                .accessibilityLabel("Synced to iCloud")
        case .failed:
            Image(systemName: "exclamationmark.icloud")
                .foregroundStyle(.orange)
                .help("This episode could not be uploaded to iCloud")
                .accessibilityLabel("Upload to iCloud failed")
        case .waiting:
            Image(systemName: "icloud")
                .foregroundStyle(.tertiary)
                .help("Waiting to upload to iCloud")
                .accessibilityLabel("Waiting to upload to iCloud")
        case .unavailable:
            EmptyView()
        }
    }

    // MARK: - Status line

    /// CloudKit reports no byte progress through CKSyncEngine, so this shows
    /// what is actually known rather than inventing a percentage: the
    /// direction, the size of the audio being moved, and how long it has been
    /// going. The bar is deliberately indeterminate for the same reason.
    @ViewBuilder private var transferStatusLine: some View {
        if syncState == .failed {
            HStack(spacing: 6) {
                Text("Upload failed")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Retry") {
                    syncService.retryFailedUploads(
                        episodeID: document.id,
                        chapterIDs: document.episode?.chapters.map(\.id) ?? []
                    )
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
        } else if let descriptor = activeTransferDescriptor {
            VStack(alignment: .leading, spacing: 3) {
                // Re-renders once a second only while a transfer is live, so
                // idle rows keep their static bodies.
                TimelineView(.periodic(from: descriptor.startedAt ?? .now, by: 1)) { context in
                    Text(statusText(for: descriptor, now: context.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
            }
            .padding(.top, 1)
        }
    }

    /// What is moving right now, if anything. Downloads are tracked on the
    /// document (it is the thing waiting), uploads on the sync service (it is
    /// the thing sending).
    private var activeTransferDescriptor: TransferDescriptor? {
        if document.isAwaitingRemoteAudio {
            return TransferDescriptor(
                verb: "Downloading",
                byteCount: document.audioByteCount,
                startedAt: document.awaitingRemoteAudioSince
            )
        }
        if let transfer = syncService.audioTransfer(episodeID: document.id) {
            return TransferDescriptor(
                verb: "Uploading",
                byteCount: transfer.byteCount,
                startedAt: transfer.startedAt
            )
        }
        return nil
    }

    private struct TransferDescriptor {
        var verb: String
        var byteCount: Int64
        var startedAt: Date?
    }

    private func statusText(for descriptor: TransferDescriptor, now: Date) -> String {
        var parts = [descriptor.verb]
        if descriptor.byteCount > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: descriptor.byteCount, countStyle: .file))
        }
        var text = parts.joined(separator: " ")
        if let startedAt = descriptor.startedAt {
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            // Below a couple of seconds an elapsed counter is just noise.
            if elapsed >= 2 {
                text += " · \(Self.elapsedString(elapsed))"
            }
        }
        return text
    }

    /// Compact elapsed time: 45s, 2m 14s, 1h 3m.
    static func elapsedString(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }

    // MARK: - Helpers

    private var syncState: EpisodeSyncState {
        syncService.episodeSyncState(
            episodeID: document.id,
            chapterIDs: document.episode?.chapters.map(\.id) ?? []
        )
    }

    private var downloadHelp: String {
        guard document.audioByteCount > 0 else { return "Downloading audio from iCloud" }
        let size = ByteCountFormatter.string(fromByteCount: document.audioByteCount, countStyle: .file)
        return "Downloading \(size) of audio from iCloud"
    }

    private var uploadHelp: String {
        guard let transfer = syncService.audioTransfer(episodeID: document.id),
              let size = transfer.formattedSize else { return "Uploading to iCloud" }
        return "Uploading \(size) of audio to iCloud"
    }

    private var documentTitle: String {
        if let title = document.episode?.title, !title.isEmpty {
            return title
        }
        if let filename = document.originalFileName {
            return filename
        }
        return "New Document"
    }

    private func subtitleText(for episode: Episode) -> String {
        let chapterCount = episode.chapters.count
        let chapterLabel = chapterCount == 1 ? "1 chapter" : "\(chapterCount) chapters"
        let duration = TimeFormatter.durationString(from: episode.duration)
        return "\(chapterLabel) · \(duration)"
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        PlatformImage(data: data)
    }
}
