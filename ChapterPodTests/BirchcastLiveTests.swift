//
//  BirchcastLiveTests.swift
//  ChapterPodTests
//
//  A real send against a real Birchcast server. Skipped unless the server
//  is named in the environment, so an ordinary test run never touches the
//  network. To run it against a development server:
//
//    TEST_RUNNER_BIRCHCAST_E2E_URL=http://localhost:3000 \
//    TEST_RUNNER_BIRCHCAST_E2E_TOKEN=<a read+write token> \
//    TEST_RUNNER_BIRCHCAST_E2E_SHOW=<show slug> \
//    xcodebuild test -scheme ChapterPod -destination 'platform=macOS' \
//      -only-testing:ChapterPodTests/BirchcastLiveTests
//
//  The sign-in test also needs something approving device codes on that
//  server while it runs (BIRCHCAST_E2E_APPROVES=1 says so).
//

import XCTest
@testable import Chapterize

@MainActor
final class BirchcastLiveTests: XCTestCase {

    private var documents: [DocumentState] = []

    override func tearDown() {
        documents.forEach { $0.cancelAllJobs(); $0.clearWorkingDirectory() }
        documents = []
        super.tearDown()
    }

    private struct Live {
        var server: URL
        var token: String
        var show: String
    }

    private func live() throws -> Live {
        let env = ProcessInfo.processInfo.environment
        guard let text = env["BIRCHCAST_E2E_URL"], let server = BirchcastClient.normalizedServer(text),
              let token = env["BIRCHCAST_E2E_TOKEN"], let show = env["BIRCHCAST_E2E_SHOW"] else {
            throw XCTSkip("No Birchcast server named in the environment.")
        }
        return Live(server: server, token: token, show: show)
    }

    private func detail(_ live: Live, episodeID: String) async throws -> [String: Any] {
        let request = try BirchcastClient(server: live.server, token: live.token).makeRequest("GET", "/episodes/\(episodeID)")
        let (data, _) = try await URLSession.shared.data(for: request)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object["episode"] as? [String: Any])
    }

    func testSendingAnEpisodeCreatesADraftWithItsChaptersAndTranscript() async throws {
        let live = try live()
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ffmpeg-chapters-id3v2.3", withExtension: "mp3"))
        let doc = DocumentState()
        doc.importConversionQuality = { nil }
        documents.append(doc)
        await doc.loadAudioFile(from: fixture, autoTranscribe: false)
        let chapterCount = try XCTUnwrap(doc.episode?.chapters.count)
        XCTAssertGreaterThan(chapterCount, 0)

        let srt = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).srt")
        try "1\n00:00:00,000 --> 00:00:00,900\nHello from Chapterize.\n".write(to: srt, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: srt) }
        doc.importSRTFile(from: srt)
        XCTAssertFalse(doc.generatedSubtitles.isEmpty)

        let defaults = UserDefaults(suiteName: "birchcast-live-\(UUID().uuidString)")!
        defaults.set(live.server.absoluteString, forKey: "birchcastServer")
        let tokens = MemoryBirchcastTokenStore()
        tokens.setToken(live.token, for: live.server)
        let account = BirchcastAccount(defaults: defaults, tokens: tokens)
        let publisher = BirchcastPublisher(account: account, transfer: BirchcastTransfer(configuration: .ephemeral))

        func send() async throws -> BirchcastPublisher.Outcome {
            try await withCheckedContinuation { continuation in
                publisher.send(doc, toShow: live.show, linkedShow: nil) { continuation.resume(returning: $0) }
            }.get()
        }

        let first = try await send()
        XCTAssertFalse(first.updatedExistingDraft)
        let link = try XCTUnwrap(doc.birchcastEpisode)
        var episode = try await detail(live, episodeID: link.episodeID)
        XCTAssertEqual(episode["status"] as? String, "draft")
        XCTAssertEqual(episode["title"] as? String, doc.episode?.title)
        XCTAssertEqual(episode["chapters_source"] as? String, "audio")
        XCTAssertEqual((episode["chapters"] as? [Any])?.count, chapterCount)
        let files = try XCTUnwrap(episode["files"] as? [String: Any])
        XCTAssertEqual((files["audio"] as? [String: Any])?["status"] as? String, "verified")
        XCTAssertEqual((files["transcript"] as? [String: Any])?["status"] as? String, "verified")
        print("Birchcast live send warnings: \(first.warnings)")

        // Sending again goes to the same draft.
        let second = try await send()
        XCTAssertTrue(second.updatedExistingDraft)
        XCTAssertEqual(doc.birchcastEpisode, link)
        episode = try await detail(live, episodeID: link.episodeID)
        XCTAssertEqual(episode["status"] as? String, "draft")
    }

    func testBrowserSignInAgainstTheServer() async throws {
        let live = try live()
        guard ProcessInfo.processInfo.environment["BIRCHCAST_E2E_APPROVES"] == "1" else {
            throw XCTSkip("Nothing is approving device codes on the server.")
        }
        let defaults = UserDefaults(suiteName: "birchcast-live-\(UUID().uuidString)")!
        let tokens = MemoryBirchcastTokenStore()
        let account = BirchcastAccount(defaults: defaults, tokens: tokens)
        var opened: URL?
        account.connect(server: live.server) { opened = $0 }
        for _ in 0..<300 where !account.isConnected {
            if case .failed(let message) = account.signIn { return XCTFail(message) }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(account.isConnected)
        XCTAssertEqual(opened?.path, "/admin/device")
        // The token it was given works, and cannot publish.
        let me = try await XCTUnwrap(account.client).whoAmI()
        XCTAssertEqual(me.token.scopes?.sorted(), ["read", "write"])
        let shows = try await account.refreshShows()
        XCTAssertTrue(shows.contains { $0.slug == live.show })
    }
}
