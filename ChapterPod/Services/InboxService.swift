//
//  InboxService.swift
//  ChapterPod
//
//  Ingests documents staged by the chapterize CLI. The CLI assembles each
//  drop in Staging/<UUID> inside the shared app group container, writes
//  manifest.json last, then renames the folder into Inbox/<UUID>. That
//  rename is what the directory watcher sees, so every event corresponds
//  to a complete drop.
//

#if os(macOS)
import AppKit
import Combine
import Foundation

@MainActor
final class InboxService: ObservableObject {
    static let appGroupID = "ZPU7B69KH3.birchtree.ChapterPod"

    struct InboxManifest: Codable {
        let schemaVersion: Int
        let audioFilename: String
        let subtitleFilename: String?
        let sourcePath: String
        let cliVersion: String
        let createdAt: String
        /// Optional show name passed via the CLI `--show` flag. Absent in
        /// drops from older CLI versions.
        let showName: String?
        /// Optional episode title (CLI `--title`, 1.2+).
        let title: String?
        /// Optional chapters file in the drop (CLI `--chapters`, 1.2+):
        /// Podcasting 2.0 JSON or `TIME - Title` text. Replaces whatever
        /// chapters the audio carried.
        let chaptersFilename: String?
    }

    struct Drop {
        let folderURL: URL
        let manifest: InboxManifest
        let audioURL: URL
        let subtitleURL: URL?
        let chaptersURL: URL?

        /// The drop's folder name, which the CLI uses as its id.
        var id: String { folderURL.lastPathComponent }
    }

    private let rootURL: URL?
    private weak var appState: AppState?
    private var watcher: DispatchSourceFileSystemObject?
    private var activationObserver: NSObjectProtocol?
    private var started = false
    private var isIngesting = false
    private var rescanRequested = false

    private var inboxURL: URL? {
        rootURL?.appendingPathComponent("Inbox", isDirectory: true)
    }

    private var stagingURL: URL? {
        rootURL?.appendingPathComponent("Staging", isDirectory: true)
    }

    init(rootURL: URL? = nil) {
        self.rootURL = rootURL ?? FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID)
    }

    // MARK: - Lifecycle

    func start(appState: AppState) {
        guard !started, let inboxURL else { return }
        started = true
        self.appState = appState

        try? FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)
        pruneStaleStaging(olderThan: 3600)
        if let rootURL {
            InboxReceiptStore.prune(root: rootURL, olderThan: 86_400)
        }
        startWatching(inboxURL)

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.ingestPendingDrops()
            }
        }

        Task { await ingestPendingDrops() }
    }

    deinit {
        watcher?.cancel()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    private func startWatching(_ inboxURL: URL) {
        let fd = open(inboxURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.ingestPendingDrops()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: - Scanning

    /// Complete drops (folder + parseable manifest + audio file), oldest
    /// first. Malformed drops are deleted; folders without a manifest are
    /// left alone because a copy may still be in progress.
    func collectDrops() -> [Drop] {
        guard let inboxURL else { return [] }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: inboxURL, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var drops: [Drop] = []
        for folder in children {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                continue
            }
            let manifestURL = folder.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else { continue }
            do {
                let data = try Data(contentsOf: manifestURL)
                let manifest = try JSONDecoder().decode(InboxManifest.self, from: data)
                let audioURL = folder.appendingPathComponent(manifest.audioFilename)
                guard fm.fileExists(atPath: audioURL.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                func companion(_ name: String?) throws -> URL? {
                    guard let name else { return nil }
                    let url = folder.appendingPathComponent(name)
                    guard fm.fileExists(atPath: url.path) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    return url
                }
                drops.append(Drop(
                    folderURL: folder, manifest: manifest,
                    audioURL: audioURL, subtitleURL: try companion(manifest.subtitleFilename),
                    chaptersURL: try companion(manifest.chaptersFilename)))
            } catch {
                print("⚠️ [Inbox] Removing malformed drop \(folder.lastPathComponent): \(error)")
                writeReceipt(.failed(dropID: folder.lastPathComponent,
                                     error: "The drop was incomplete or its manifest could not be read."))
                try? fm.removeItem(at: folder)
            }
        }
        return drops.sorted { $0.manifest.createdAt < $1.manifest.createdAt }
    }

    // MARK: - Ingestion

    func ingestPendingDrops() async {
        guard let appState else { return }
        if isIngesting {
            rescanRequested = true
            return
        }
        isIngesting = true
        defer { isIngesting = false }

        for drop in collectDrops() {
            // Match the CLI-supplied show name to an existing show (if any) so
            // the import can pre-associate exactly like the in-app sheet.
            let matchedShow = InboxShowMatcher.match(name: drop.manifest.showName, in: appState.showStore.shows)

            // Background ingestion: never show the associate sheet (it would
            // pop over whatever the user is doing).
            let doc = await appState.addDocument(from: drop.audioURL, show: matchedShow, allowAssociationPrompt: false, autoTranscribe: drop.subtitleURL == nil)

            // Background conversion reads from the drop folder; wait for it
            // to finish before deleting the folder.
            while doc.isLoading || doc.isConverting {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }

            guard doc.errorMessage == nil, doc.episode != nil else {
                writeReceipt(.failed(dropID: drop.id,
                                     error: doc.errorMessage ?? "The audio file could not be opened."))
                try? FileManager.default.removeItem(at: drop.folderURL)
                continue
            }

            // A name was given but matched no show: label the episode with the
            // typed name without creating a show.
            if matchedShow == nil, let name = InboxShowMatcher.normalizedName(drop.manifest.showName) {
                doc.applyImportedShowName(name)
            }

            var warnings: [String] = []
            if let title = drop.manifest.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                doc.updateEpisodeTitle(title)
            }

            var chaptersSource: InboxReceipt.ChaptersSource = (doc.episode?.chapters.isEmpty ?? true) ? .none : .audio
            if let chaptersURL = drop.chaptersURL {
                do {
                    doc.replaceChapters(try await InboxChapterLoader.load(from: chaptersURL))
                    chaptersSource = .file
                } catch {
                    warnings.append("Chapters file \(chaptersURL.lastPathComponent) was not used: \(error.localizedDescription)")
                }
            }

            if let subtitleURL = drop.subtitleURL {
                doc.importSRTFile(from: subtitleURL)
                if let message = doc.errorMessage {
                    warnings.append("Subtitles \(subtitleURL.lastPathComponent) were not used: \(message)")
                }
            }

            writeReceipt(receipt(for: doc, drop: drop, showMatched: matchedShow != nil,
                                 chaptersSource: chaptersSource, warnings: warnings))
            try? FileManager.default.removeItem(at: drop.folderURL)
        }

        if rescanRequested {
            rescanRequested = false
            await ingestPendingDrops()
        }
    }

    // MARK: - Receipts

    private func receipt(for doc: DocumentState, drop: Drop, showMatched: Bool,
                         chaptersSource: InboxReceipt.ChaptersSource, warnings: [String]) -> InboxReceipt {
        let transcribing: Bool
        if case .transcribing = doc.transcriptionState { transcribing = true } else { transcribing = false }
        let chapters = doc.episode?.chapters ?? []
        return InboxReceipt(
            dropID: drop.id, status: .imported, error: nil,
            documentID: doc.id.uuidString,
            title: doc.episode?.title,
            showName: doc.episode?.showName,
            showMatched: showMatched,
            durationSeconds: doc.episode?.duration,
            chapterCount: chapters.count,
            chaptersSource: chapters.isEmpty ? .none : chaptersSource,
            transcriptLines: doc.generatedSubtitles.count,
            transcribing: transcribing,
            warnings: warnings,
            appVersion: InboxReceipt.currentAppVersion,
            finishedAt: ISO8601DateFormatter().string(from: Date()))
    }

    private func writeReceipt(_ receipt: InboxReceipt) {
        guard let rootURL else { return }
        do {
            try InboxReceiptStore.write(receipt, root: rootURL)
        } catch {
            print("⚠️ [Inbox] Could not write receipt for \(receipt.dropID): \(error)")
        }
    }

    // MARK: - Staging cleanup

    /// Removes Staging leftovers abandoned by a crashed CLI run.
    func pruneStaleStaging(olderThan age: TimeInterval) {
        guard let stagingURL else { return }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: stagingURL, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date(timeIntervalSinceNow: -age)
        for child in children {
            let modified = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: child)
            }
        }
    }
}
#endif
