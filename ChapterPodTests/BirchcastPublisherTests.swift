//
//  BirchcastPublisherTests.swift
//  ChapterPodTests
//
//  A whole send against a stubbed Birchcast: the first send creates a draft
//  and remembers it, the next one updates that draft, and the cases where a
//  send must stop.
//

import CoreGraphics
import XCTest
@testable import Chapterize

@MainActor
final class BirchcastPublisherTests: XCTestCase {

    private let server = URL(string: "https://cast.example.com")!
    private var documents: [DocumentState] = []

    override func tearDown() {
        documents.forEach { $0.cancelAllJobs(); $0.clearWorkingDirectory() }
        documents = []
        super.tearDown()
    }

    private func makeDocument() async throws -> (DocumentState, DocumentStateTests.EpisodeSyncSpy) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ffmpeg-chapters-id3v2.3", withExtension: "mp3"))
        let doc = DocumentState()
        let spy = DocumentStateTests.EpisodeSyncSpy()
        doc.syncNotifier = spy
        doc.importConversionQuality = { nil }
        documents.append(doc)
        await doc.loadAudioFile(from: url, autoTranscribe: false)
        XCTAssertNotNil(doc.episode?.sourceURL)
        return (doc, spy)
    }

    private func makePublisher() -> (BirchcastPublisher, BirchcastAccount) {
        let defaults = UserDefaults(suiteName: "birchcast-publisher-\(UUID().uuidString)")!
        defaults.set(server.absoluteString, forKey: "birchcastServer")
        let tokens = MemoryBirchcastTokenStore()
        tokens.setToken("bc_test", for: server)
        let account = BirchcastAccount(defaults: defaults, tokens: tokens,
                                       session: URLSession(configuration: BirchcastStubProtocol.configuration))
        let publisher = BirchcastPublisher(account: account,
                                           transfer: BirchcastTransfer(configuration: BirchcastStubProtocol.configuration))
        return (publisher, account)
    }

    private func send(_ publisher: BirchcastPublisher, _ doc: DocumentState,
                      show: String = "my-show") async -> Result<BirchcastPublisher.Outcome, Error> {
        await withCheckedContinuation { continuation in
            publisher.send(doc, toShow: show, linkedShow: nil) { continuation.resume(returning: $0) }
        }
    }

    /// A Birchcast that accepts everything. `episodeStatus` answers the
    /// lookup of an existing draft; nil means it was deleted.
    private func installServer(episodeStatus: String? = "draft", rejectAudio: Bool = false) {
        BirchcastStubProtocol.install { request in
            let url = request.url!
            let path = url.path
            if url.host == "storage.example.com" { return (200, [:], Data()) }
            if request.httpMethod == "POST", path.hasSuffix("/shows/my-show/episodes") {
                return BirchcastStubProtocol.json(["episode": [
                    "id": "new-draft", "show": "my-show", "slug": "ep", "status": "draft", "title": "T"
                ]], status: 201)
            }
            if request.httpMethod == "GET", path.hasSuffix("/episodes/old-draft") {
                guard let episodeStatus else {
                    return BirchcastStubProtocol.json(["error": ["code": "not_found", "message": "Episode was not found.", "hint": ""]], status: 404)
                }
                return BirchcastStubProtocol.json(["episode": [
                    "id": "old-draft", "show": "other-show", "slug": "ep", "status": episodeStatus, "title": "T"
                ]])
            }
            if request.httpMethod == "POST", path.hasSuffix("/uploads"), path.contains("/episodes/") {
                return BirchcastStubProtocol.json(["upload_id": "up", "multipart": false,
                                                   "url": "https://storage.example.com/put"], status: 201)
            }
            if path.hasSuffix("/uploads/up/complete") {
                return rejectAudio
                    ? BirchcastStubProtocol.json(["asset": ["id": "up", "kind": "audio", "status": "rejected",
                                                            "error": "Audio codec is opus."]])
                    : BirchcastStubProtocol.json(["asset": ["id": "up", "kind": "audio", "status": "verified",
                                                            "warnings": ["Loudness is -24 LUFS."]]])
            }
            return (500, [:], Data())
        }
    }

    private func paths(_ method: String) -> [String] {
        BirchcastStubProtocol.seen.filter { $0.httpMethod == method && $0.url?.host == "cast.example.com" }
            .map { $0.url!.path }
    }

    func testFirstSendCreatesADraftAndRemembersIt() async throws {
        let (doc, spy) = try await makeDocument()
        let (publisher, account) = makePublisher()
        installServer()

        let outcome = try await send(publisher, doc).get()

        XCTAssertFalse(outcome.updatedExistingDraft)
        XCTAssertEqual(outcome.episodeURL.absoluteString, "https://cast.example.com/admin/shows/my-show/episodes/new-draft")
        // Birchcast's own note on the audio, plus the fixture's 64 px
        // artwork being left out rather than uploaded and rejected.
        XCTAssertTrue(outcome.warnings.contains("Loudness is -24 LUFS."))
        XCTAssertTrue(outcome.warnings.contains { $0.hasPrefix("The artwork wasn't added") })
        XCTAssertFalse(paths("POST").filter { $0.hasSuffix("/uploads") }.count > 1)
        XCTAssertEqual(doc.birchcastEpisode, BirchcastEpisodeLink(server: "https://cast.example.com",
                                                                 showSlug: "my-show", episodeID: "new-draft"))
        // The link syncs as its own key, never as a full-record save.
        XCTAssertTrue(spy.episodeChangedKeys.contains([SyncSchema.EpisodeKey.birchcastEpisode]))
        XCTAssertEqual(account.rememberedShowSlug(for: nil), "my-show")
        XCTAssertFalse(publisher.isSending(doc.id))
        XCTAssertTrue(paths("POST").contains("/api/v1/episodes/new-draft/uploads"))
        // The draft carries the episode title and nothing else, so the
        // show's notes template applies.
        let create = try XCTUnwrap(BirchcastStubProtocol.seen.first { $0.url!.path.hasSuffix("/shows/my-show/episodes") })
        XCTAssertNotNil(create.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testSendingAgainUpdatesTheSameDraft() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, _) = makePublisher()
        doc.setBirchcastEpisode(BirchcastEpisodeLink(server: "https://cast.example.com",
                                                     showSlug: "other-show", episodeID: "old-draft"))
        installServer()

        let outcome = try await send(publisher, doc).get()

        XCTAssertTrue(outcome.updatedExistingDraft)
        XCTAssertEqual(outcome.showSlug, "other-show")
        XCTAssertFalse(paths("POST").contains { $0.hasSuffix("/shows/my-show/episodes") })
        XCTAssertTrue(paths("POST").contains("/api/v1/episodes/old-draft/uploads"))
        XCTAssertEqual(doc.birchcastEpisode?.episodeID, "old-draft")
    }

    func testADeletedDraftIsReplacedByANewOne() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, _) = makePublisher()
        doc.setBirchcastEpisode(BirchcastEpisodeLink(server: "https://cast.example.com",
                                                     showSlug: "other-show", episodeID: "old-draft"))
        installServer(episodeStatus: nil)

        let outcome = try await send(publisher, doc).get()

        XCTAssertFalse(outcome.updatedExistingDraft)
        XCTAssertEqual(doc.birchcastEpisode?.episodeID, "new-draft")
    }

    func testADraftOnAnotherServerIsNotReused() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, _) = makePublisher()
        doc.setBirchcastEpisode(BirchcastEpisodeLink(server: "https://elsewhere.example.com",
                                                     showSlug: "x", episodeID: "old-draft"))
        installServer()

        _ = try await send(publisher, doc).get()

        XCTAssertFalse(paths("GET").contains { $0.hasSuffix("/episodes/old-draft") })
        XCTAssertEqual(doc.birchcastEpisode?.episodeID, "new-draft")
    }

    func testAPublishedEpisodeIsNeverTouched() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, _) = makePublisher()
        doc.setBirchcastEpisode(BirchcastEpisodeLink(server: "https://cast.example.com",
                                                     showSlug: "other-show", episodeID: "old-draft"))
        installServer(episodeStatus: "published")

        let result = await send(publisher, doc)

        guard case .failure(let error as BirchcastError) = result else { return XCTFail("expected a refusal") }
        XCTAssertEqual(error.code, "already_published")
        XCTAssertFalse(paths("POST").contains { $0.hasSuffix("/uploads") })
        XCTAssertFalse(BirchcastStubProtocol.seen.contains { $0.url?.host == "storage.example.com" })
    }

    func testRejectedAudioFailsButKeepsTheDraft() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, _) = makePublisher()
        installServer(rejectAudio: true)

        let result = await send(publisher, doc)

        guard case .failure(let error as BirchcastError) = result else { return XCTFail("expected a failure") }
        XCTAssertEqual(error.message, "Audio codec is opus.")
        // The next send finishes this draft instead of starting another.
        XCTAssertEqual(doc.birchcastEpisode?.episodeID, "new-draft")
        XCTAssertFalse(publisher.isSending(doc.id))
    }

    func testARevokedTokenDisconnectsTheAccount() async throws {
        let (doc, _) = try await makeDocument()
        let (publisher, account) = makePublisher()
        BirchcastStubProtocol.install { _ in
            BirchcastStubProtocol.json(["error": ["code": "unauthorized", "message": "The API token is invalid, expired or revoked.", "hint": ""]], status: 401)
        }

        let result = await send(publisher, doc)

        guard case .failure = result else { return XCTFail("expected a failure") }
        XCTAssertFalse(account.isConnected)
    }

    // MARK: - Artwork

    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0.53, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ImageTranscoder.jpegData(from: try XCTUnwrap(context.makeImage()), quality: 0.8))
    }

    func testArtworkIsCheckedAgainstBirchcastsLimits() async throws {
        if case .ready = await BirchcastPublisher.preparedArtwork(try jpeg(width: 1400, height: 1400)) {} else {
            XCTFail("1400 px square art should be sent")
        }
        if case .unsuitable = await BirchcastPublisher.preparedArtwork(try jpeg(width: 600, height: 600)) {} else {
            XCTFail("600 px art is under Birchcast's minimum")
        }
        if case .unsuitable = await BirchcastPublisher.preparedArtwork(try jpeg(width: 1600, height: 1400)) {} else {
            XCTFail("art that isn't square should be left out")
        }
        // Larger than Birchcast takes: scaled down, not refused.
        guard case .ready(let data) = await BirchcastPublisher.preparedArtwork(try jpeg(width: 3200, height: 3200)) else {
            return XCTFail("oversized art should be scaled down")
        }
        XCTAssertEqual(ImageTranscoder.info(of: data)?.pixelWidth, 3000)
    }
}
