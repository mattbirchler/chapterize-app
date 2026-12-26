//
//  BirchcastPublisher.swift
//  ChapterPod
//
//  Sends an episode to the connected Birchcast account as a draft. Shared by
//  the Mac and iOS front ends.
//
//  One send: write the export to a temp file (the same bytes Export MP3
//  writes, so chapters, links and chapter art ride in the ID3 tag, which is
//  where Birchcast reads them from), create the draft or find the one this
//  episode already has, then upload the audio, the transcript and the
//  episode artwork. Nothing is ever published from here.
//

import Combine
import Foundation

@MainActor
final class BirchcastPublisher: ObservableObject {

    static let shared = BirchcastPublisher(account: .shared, transfer: .shared)

    /// What a running send is doing, for the progress UI.
    struct Job: Equatable {
        var label: String
        /// 0 to 1 while bytes are moving, nil while there is nothing to measure.
        var progress: Double?
    }

    struct Outcome: Equatable {
        /// The draft's page in Birchcast's admin.
        var episodeURL: URL
        var showSlug: String
        /// False for the first send, true when an existing draft was updated.
        var updatedExistingDraft: Bool
        /// Things that did not stop the send but are worth knowing: a
        /// transcript or artwork Birchcast would not take, its notes on the audio.
        var warnings: [String]
    }

    @Published private(set) var jobs: [UUID: Job] = [:]

    private let account: BirchcastAccount
    private let transfer: BirchcastTransfer
    private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Birchcast's own limits for episode artwork.
    nonisolated static let artworkPixelRange = 1400...3000

    init(account: BirchcastAccount, transfer: BirchcastTransfer) {
        self.account = account
        self.transfer = transfer
    }

    func isSending(_ documentID: UUID) -> Bool { jobs[documentID] != nil }

    /// Why this episode cannot be sent right now, or nil when it can. The
    /// same jobs that hold up Export MP3 hold this up.
    static func blockReason(for document: DocumentState) -> String? {
        if document.episode?.sourceURL == nil || document.isAwaitingRemoteAudio {
            return "Please wait for the audio to finish downloading from iCloud."
        }
        if document.isConverting { return "Please wait for audio conversion to complete." }
        if document.isEnhancing { return "Please wait for audio enhancement to complete." }
        return nil
    }

    /// The draft this episode already has on the connected server, if any.
    func existingLink(for document: DocumentState) -> BirchcastEpisodeLink? {
        guard let link = document.birchcastEpisode, let server = account.connection?.server,
              link.belongs(to: server) else { return nil }
        return link
    }

    /// Starts a send. `showSlug` is where a new draft goes; an episode that
    /// already has a draft goes back to that draft whatever is passed.
    func send(_ document: DocumentState, toShow showSlug: String, linkedShow: Show?,
              completion: @escaping (Result<Outcome, Error>) -> Void) {
        let id = document.id
        guard tasks[id] == nil else { return }
        jobs[id] = Job(label: "Preparing for Birchcast", progress: nil)
        tasks[id] = Task { [weak self] in
            let result: Result<Outcome, Error>
            do {
                guard let self else { return }
                result = .success(try await self.run(document, showSlug: showSlug, linkedShow: linkedShow))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.tasks[id] = nil
            self.jobs[id] = nil
            if case .failure(let error as BirchcastError) = result, error.isUnauthorized {
                self.account.tokenWasRejected()
            }
            completion(result)
        }
    }

    func cancel(_ documentID: UUID) {
        tasks[documentID]?.cancel()
    }

    // MARK: - The send

    private func run(_ document: DocumentState, showSlug: String, linkedShow: Show?) async throws -> Outcome {
        guard let client = account.client, let server = account.connection?.server else {
            throw BirchcastError.notConnected
        }
        if let reason = Self.blockReason(for: document) {
            throw BirchcastError(code: "busy", message: reason)
        }
        guard let episode = document.episode else { throw BirchcastError.notConnected }
        let id = document.id

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("birchcast-send-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // 1. The same file Export MP3 writes, verified by reading it back.
        let baseName = (document.originalFileName ?? episode.title)
        let audioName = BirchcastClient.safeFilename(
            (baseName as NSString).deletingPathExtension.isEmpty ? episode.title : (baseName as NSString).deletingPathExtension,
            extension: "mp3"
        )
        let audioFile = folder.appendingPathComponent(audioName)
        try await ID3Service.export(episode, toFileAt: audioFile)
        try Task.checkCancellation()

        // 2. The draft: the one this episode already has, or a new one.
        jobs[id] = Job(label: "Creating the draft", progress: nil)
        var draft: BirchcastEpisode?
        if let link = existingLink(for: document) {
            do {
                let found = try await client.episode(id: link.episodeID)
                guard found.status != "published" else {
                    throw BirchcastError(
                        code: "already_published",
                        message: "This episode is already published on Birchcast.",
                        hint: "Chapterize only sends drafts. Replace the audio in Birchcast instead."
                    )
                }
                draft = found
            } catch let error as BirchcastError where error.isNotFound {
                // The draft was deleted in Birchcast. Start a new one.
                draft = nil
            }
        }
        let updatedExisting = draft != nil
        if draft == nil {
            let title = episode.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "chapterize-\(id.uuidString)-\(UUID().uuidString)"
            let created = try await Self.retryingOnce {
                try await client.createDraft(show: showSlug, title: title.isEmpty ? "Untitled Episode" : title,
                                             idempotencyKey: key)
            }
            draft = created
            // Recorded before any upload: if the upload fails, the next
            // send finishes this draft instead of leaving it orphaned.
            document.setBirchcastEpisode(BirchcastEpisodeLink(server: server.absoluteString,
                                                              showSlug: created.show, episodeID: created.id))
        }
        guard let draft else { throw BirchcastError.notConnected }
        try Task.checkCancellation()

        // 3. What else goes with the audio.
        var warnings: [String] = []
        var transcriptFile: URL?
        if !document.generatedSubtitles.isEmpty {
            let file = folder.appendingPathComponent("transcript.srt")
            try document.generatedSubtitles.toSRTString().write(to: file, atomically: true, encoding: .utf8)
            transcriptFile = file
        }
        var artworkFile: URL?
        if let artwork = episode.artwork, artwork != linkedShow?.artworkData {
            // Art identical to the show's is the show's art, which Birchcast
            // already has; only an episode's own artwork is worth sending.
            switch await Self.preparedArtwork(artwork) {
            case .ready(let data):
                let file = folder.appendingPathComponent("artwork.jpg")
                try data.write(to: file)
                artworkFile = file
            case .unsuitable(let reason):
                warnings.append(reason)
            }
        }

        let sizes = [audioFile, transcriptFile, artworkFile].map { url in
            url.flatMap { try? BirchcastClient.byteCount(of: $0) } ?? 0
        }
        let total = max(sizes.reduce(0, +), 1)
        var sentBefore: Int64 = 0
        func report(_ label: String) -> @Sendable (Int64, Int64) -> Void {
            let base = sentBefore
            return { [weak self] sent, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.jobs[id] != nil else { return }
                    self.jobs[id] = Job(label: label, progress: Double(base + sent) / Double(total))
                }
            }
        }

        // 4. Audio first. If it fails, the send fails.
        let audio = try await client.uploadFile(audioFile, kind: .audio, filename: audioName,
                                                episodeID: draft.id, transfer: transfer,
                                                progress: report("Sending to Birchcast"))
        warnings.append(contentsOf: audio.warnings ?? [])
        sentBefore += sizes[0]

        // 5. Transcript and artwork. Birchcast refusing either one is a
        //    note on the result, not a failed send: the audio is there.
        if let transcriptFile {
            do {
                _ = try await client.uploadFile(transcriptFile, kind: .transcript, filename: "transcript.srt",
                                                episodeID: draft.id, transfer: transfer,
                                                progress: report("Sending the transcript"))
            } catch let error as BirchcastError where error.code == "rejected" {
                warnings.append("The transcript wasn't added: \(error.message)")
            }
            sentBefore += sizes[1]
        }
        if let artworkFile {
            do {
                _ = try await client.uploadFile(artworkFile, kind: .image, filename: "artwork.jpg",
                                                episodeID: draft.id, transfer: transfer,
                                                progress: report("Sending the artwork"))
            } catch let error as BirchcastError where error.code == "rejected" {
                warnings.append("The artwork wasn't added: \(error.message)")
            }
        }

        account.remember(showSlug: draft.show, for: document.showID)
        return Outcome(episodeURL: client.adminURL(show: draft.show, episodeID: draft.id),
                       showSlug: draft.show,
                       updatedExistingDraft: updatedExisting,
                       warnings: warnings)
    }

    /// One more try after a dropped connection. Safe for creating a draft
    /// because both tries carry the same idempotency key.
    private static func retryingOnce<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as BirchcastError where error.code == "network" {
            try await Task.sleep(for: .seconds(1))
            return try await work()
        }
    }

    // MARK: - Artwork

    enum PreparedArtwork: Equatable {
        case ready(Data)
        case unsuitable(String)
    }

    /// Birchcast takes square JPEG or PNG artwork from 1400 to 3000 px.
    /// Anything larger is scaled down; anything it would refuse is left out
    /// with the reason, so the send does not spend an upload finding out.
    @concurrent
    nonisolated static func preparedArtwork(_ data: Data) async -> PreparedArtwork {
        guard let jpeg = ImageTranscoder.jpeg(from: data, maxPixelSize: artworkPixelRange.upperBound, quality: 0.9),
              let info = ImageTranscoder.info(of: jpeg) else {
            return .unsuitable("The artwork wasn't added: it isn't an image Birchcast can read.")
        }
        guard info.pixelWidth == info.pixelHeight else {
            return .unsuitable("The artwork wasn't added: Birchcast needs square artwork, and this is \(info.pixelWidth) x \(info.pixelHeight).")
        }
        guard info.pixelWidth >= artworkPixelRange.lowerBound else {
            return .unsuitable("The artwork wasn't added: Birchcast needs at least \(artworkPixelRange.lowerBound) px, and this is \(info.pixelWidth) px.")
        }
        return .ready(jpeg)
    }
}
