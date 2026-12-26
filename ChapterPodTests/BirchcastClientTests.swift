//
//  BirchcastClientTests.swift
//  ChapterPodTests
//
//  The Birchcast client, uploader and account against a stubbed network.
//  Nothing here reaches a real server or the real Keychain.
//

import Foundation
import Testing
@testable import Chapterize

/// Answers every request from a handler the test installs.
final class BirchcastStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func install(_ handler: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        requests = []
    }

    static var seen: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    static func json(_ object: Any, status: Int = 200) -> (Int, [String: String], Data) {
        (status, ["Content-Type": "application/json"], try! JSONSerialization.data(withJSONObject: object))
    }

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BirchcastStubProtocol.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        let (status, headers, body) = handler?(request) ?? (500, [:], Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
@MainActor
struct BirchcastClientTests {

    private let server = URL(string: "https://cast.example.com")!

    private func client(token: String? = "bc_test") -> BirchcastClient {
        var client = BirchcastClient(server: server, token: token)
        client.session = URLSession(configuration: BirchcastStubProtocol.configuration)
        return client
    }

    private func tempFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("birchcast-test-\(UUID().uuidString).mp3")
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    // MARK: - Pure pieces

    @Test func serverAddressesAreNormalized() {
        #expect(BirchcastClient.normalizedServer("birchcast.app")?.absoluteString == "https://birchcast.app")
        #expect(BirchcastClient.normalizedServer(" https://Pod.Example.com/admin?x=1 ")?.absoluteString == "https://pod.example.com")
        #expect(BirchcastClient.normalizedServer("http://localhost:3000")?.absoluteString == "http://localhost:3000")
        #expect(BirchcastClient.normalizedServer("http://pod.example.com") == nil)
        #expect(BirchcastClient.normalizedServer("") == nil)
    }

    @Test func requestsCarryTheTokenAndBody() throws {
        let request = try client().makeRequest("POST", "/shows/my-show/episodes",
                                               body: ["title": "Episode 1"],
                                               headers: ["Idempotency-Key": "k1"])
        #expect(request.url?.absoluteString == "https://cast.example.com/api/v1/shows/my-show/episodes")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer bc_test")
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "k1")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func aRequestWithoutATokenIsRefusedLocally() {
        #expect(throws: BirchcastError.notConnected) {
            _ = try client(token: nil).makeRequest("GET", "/shows")
        }
    }

    @Test func serverErrorsKeepTheirMessageAndHint() {
        let body = #"{"error":{"code":"forbidden","message":"You can't add episodes to this show.","hint":"Ask the owner for the editor role."}}"#
        let error = BirchcastClient.error(status: 403, body: Data(body.utf8))
        #expect(error.code == "forbidden")
        #expect(error.errorDescription == "You can't add episodes to this show. Ask the owner for the editor role.")
        let plain = BirchcastClient.error(status: 502, body: Data("<html>".utf8))
        #expect(plain.code == "http")
        #expect(plain.status == 502)
    }

    @Test func fileNamesAreMadeSafeForStorage() {
        #expect(BirchcastClient.safeFilename("Épisode 12: Café & Friends!", extension: "mp3") == "Episode-12-Cafe-Friends.mp3")
        #expect(BirchcastClient.safeFilename("日本語", extension: "srt") == "episode.srt")
        #expect(BirchcastClient.safeFilename("plain_name", extension: "mp3") == "plain_name.mp3")
    }

    @Test func partRangesCoverTheWholeFile() {
        let ranges = BirchcastTransfer.partRanges(bytes: 40, partSize: 16, count: 3)
        #expect(ranges == [0..<16, 16..<32, 32..<40])
        #expect(BirchcastTransfer.partRanges(bytes: 32, partSize: 16, count: 3).count == 2)
    }

    @Test func showsMatchByFeedThenTitle() {
        let shows = [
            BirchcastShow(id: "1", slug: "comfort-zone", title: "Comfort Zone",
                          feedURL: "https://comfort-zone.birchcast.app/feed.xml", role: "owner"),
            BirchcastShow(id: "2", slug: "abc", title: "A Better Computer",
                          feedURL: "https://abc.birchcast.app/feed.xml", role: "owner")
        ]
        #expect(BirchcastAccount.match(feedURL: "http://Comfort-Zone.birchcast.app/feed.xml/", title: "Something else", in: shows)?.slug == "comfort-zone")
        #expect(BirchcastAccount.match(feedURL: "https://feeds.example.com/old", title: "a better computer ", in: shows)?.slug == "abc")
        #expect(BirchcastAccount.match(feedURL: nil, title: "Unknown", in: shows) == nil)
    }

    // MARK: - Network

    @Test func signInPollReadsEveryState() async throws {
        BirchcastStubProtocol.install { _ in BirchcastStubProtocol.json(["status": "pending"]) }
        #expect(try await client(token: nil).pollDeviceSignIn(deviceCode: "bcd_x") == .pending)
        BirchcastStubProtocol.install { _ in BirchcastStubProtocol.json(["status": "denied"]) }
        #expect(try await client(token: nil).pollDeviceSignIn(deviceCode: "bcd_x") == .denied)
        BirchcastStubProtocol.install { _ in
            BirchcastStubProtocol.json(["status": "approved", "token": "bc_new",
                                        "user": ["email": "host@example.com", "name": "Host"]])
        }
        let approved = try await client(token: nil).pollDeviceSignIn(deviceCode: "bcd_x")
        #expect(approved == .approved(token: "bc_new", user: BirchcastUser(email: "host@example.com", name: "Host")))
        // Polling never sends a token: there is none yet.
        #expect(BirchcastStubProtocol.seen.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    @Test func aSmallFileUploadsInOnePutAndWaitsForItsChecks() async throws {
        let file = try tempFile(bytes: 4096)
        defer { try? FileManager.default.removeItem(at: file) }
        BirchcastStubProtocol.install { request in
            let path = request.url!.path
            if path.hasSuffix("/episodes/ep1/uploads") {
                return BirchcastStubProtocol.json([
                    "upload_id": "up1", "multipart": false,
                    "url": "https://storage.example.com/put/ep1.mp3",
                    "headers": ["Content-Type": "audio/mpeg"]
                ], status: 201)
            }
            if request.url!.host == "storage.example.com" { return (200, [:], Data()) }
            if path.hasSuffix("/uploads/up1/complete") {
                return BirchcastStubProtocol.json(["asset": ["id": "up1", "kind": "audio", "status": "uploaded"]])
            }
            return BirchcastStubProtocol.json(["asset": ["id": "up1", "kind": "audio", "status": "verified", "warnings": ["Loudness is low."]]])
        }
        let transfer = BirchcastTransfer(configuration: BirchcastStubProtocol.configuration)
        let asset = try await client().uploadFile(file, kind: .audio, filename: "ep1.mp3", episodeID: "ep1",
                                                  transfer: transfer, pollInterval: 0.01)
        #expect(asset.status == "verified")
        #expect(asset.warnings == ["Loudness is low."])
        let put = BirchcastStubProtocol.seen.first { $0.url?.host == "storage.example.com" }
        #expect(put?.httpMethod == "PUT")
        #expect(put?.value(forHTTPHeaderField: "Content-Type") == "audio/mpeg")
        // The storage PUT is presigned; the API token must not travel with it.
        #expect(put?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aLargeFileUploadsInPartsAndReportsTheirReceipts() async throws {
        let file = try tempFile(bytes: 40)
        defer { try? FileManager.default.removeItem(at: file) }
        BirchcastStubProtocol.install { request in
            let path = request.url!.path
            if path.hasSuffix("/episodes/ep1/uploads") {
                return BirchcastStubProtocol.json([
                    "upload_id": "up2", "multipart": true, "part_size": 16,
                    "parts": (1...3).map { ["partNumber": $0, "url": "https://storage.example.com/part/\($0)"] }
                ], status: 201)
            }
            if request.url!.host == "storage.example.com" {
                return (200, ["ETag": "\"etag-\(request.url!.lastPathComponent)\""], Data())
            }
            return BirchcastStubProtocol.json(["asset": ["id": "up2", "kind": "audio", "status": "verified"]])
        }
        let transfer = BirchcastTransfer(configuration: BirchcastStubProtocol.configuration)
        _ = try await client().uploadFile(file, kind: .audio, filename: "ep1.mp3", episodeID: "ep1",
                                          transfer: transfer, pollInterval: 0.01)
        let complete = try #require(BirchcastStubProtocol.seen.first { $0.url!.path.hasSuffix("/complete") })
        let body = try #require(complete.httpBody ?? complete.httpBodyStream.map { stream in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            return data
        })
        let parsed = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let parts = parsed?["parts"] as? [[String: Any]]
        #expect(parts?.map { $0["partNumber"] as? Int } == [1, 2, 3])
        #expect(parts?.map { $0["etag"] as? String } == ["\"etag-1\"", "\"etag-2\"", "\"etag-3\""])
    }

    @Test func aRejectedFileThrowsTheServersReason() async throws {
        let file = try tempFile(bytes: 128)
        defer { try? FileManager.default.removeItem(at: file) }
        BirchcastStubProtocol.install { request in
            if request.url!.path.hasSuffix("/episodes/ep1/uploads") {
                return BirchcastStubProtocol.json(["upload_id": "up3", "multipart": false,
                                                   "url": "https://storage.example.com/put/x"], status: 201)
            }
            if request.url!.host == "storage.example.com" { return (200, [:], Data()) }
            return BirchcastStubProtocol.json(["asset": ["id": "up3", "kind": "image", "status": "rejected",
                                                         "error": "Artwork is 600 px wide."]])
        }
        let transfer = BirchcastTransfer(configuration: BirchcastStubProtocol.configuration)
        await #expect(throws: BirchcastError(code: "rejected", message: "Artwork is 600 px wide.", status: 422)) {
            _ = try await client().uploadFile(file, kind: .image, filename: "art.jpg", episodeID: "ep1",
                                              transfer: transfer, pollInterval: 0.01)
        }
    }

    // MARK: - Account

    private func account() -> (BirchcastAccount, MemoryBirchcastTokenStore, UserDefaults) {
        let suite = "birchcast-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tokens = MemoryBirchcastTokenStore()
        let account = BirchcastAccount(defaults: defaults, tokens: tokens,
                                       session: URLSession(configuration: BirchcastStubProtocol.configuration))
        return (account, tokens, defaults)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func browserSignInConnectsOnceApproved() async {
        let polls = Counter()
        BirchcastStubProtocol.install { request in
            let path = request.url!.path
            if path.hasSuffix("/auth/device") {
                return BirchcastStubProtocol.json([
                    "device_code": "bcd_1", "user_code": "ABCD-1234",
                    "verification_uri_complete": "https://cast.example.com/admin/device?code=ABCD-1234",
                    "interval": 2, "expires_in": 600
                ])
            }
            if path.hasSuffix("/auth/device/token") {
                return polls.next() < 2
                    ? BirchcastStubProtocol.json(["status": "pending"])
                    : BirchcastStubProtocol.json(["status": "approved", "token": "bc_fresh",
                                                  "user": ["email": "host@example.com", "name": "Host"]])
            }
            return BirchcastStubProtocol.json(["shows": []])
        }
        let (account, tokens, defaults) = account()
        let opened = Counter()
        account.connect(server: server, pollEvery: 0.01) { _ in _ = opened.next() }
        await waitUntil { account.isConnected }
        #expect(account.connection == .init(server: server, name: "Host", email: "host@example.com"))
        #expect(tokens.token(for: server) == "bc_fresh")
        #expect(opened.value == 1)
        #expect(account.signIn == .idle)

        // A second launch finds the same account.
        let relaunched = BirchcastAccount(defaults: defaults, tokens: tokens)
        #expect(relaunched.connection?.email == "host@example.com")
    }

    @Test func aDeclinedSignInSaysSo() async {
        BirchcastStubProtocol.install { request in
            request.url!.path.hasSuffix("/auth/device")
                ? BirchcastStubProtocol.json(["device_code": "bcd_1", "user_code": "ABCD-1234",
                                              "verification_uri_complete": "https://cast.example.com/admin/device?code=ABCD-1234",
                                              "interval": 2, "expires_in": 600])
                : BirchcastStubProtocol.json(["status": "denied"])
        }
        let (account, tokens, _) = account()
        account.connect(server: server, pollEvery: 0.01) { _ in }
        await waitUntil { if case .failed = account.signIn { return true } else { return false } }
        #expect(account.signIn == .failed("The request was declined in Birchcast."))
        #expect(!account.isConnected)
        #expect(tokens.token(for: server) == nil)
    }

    @Test func aPastedTokenWithoutWriteAccessIsRefused() async {
        BirchcastStubProtocol.install { _ in
            BirchcastStubProtocol.json(["user": ["email": "host@example.com", "name": "Host"],
                                        "token": ["via": "token:t1", "scopes": ["read"]]])
        }
        let (account, tokens, _) = account()
        account.connect(server: server, token: "bc_readonly")
        await waitUntil { if case .failed = account.signIn { return true } else { return false } }
        #expect(!account.isConnected)
        #expect(tokens.token(for: server) == nil)
    }

    @Test func aRememberedShowWinsOverAMatch() {
        let (account, _, _) = account()
        let shows = [
            BirchcastShow(id: "1", slug: "one", title: "One", feedURL: "https://one.example.com/feed.xml", role: "owner"),
            BirchcastShow(id: "2", slug: "two", title: "Two", feedURL: "https://two.example.com/feed.xml", role: "editor"),
            BirchcastShow(id: "3", slug: "three", title: "Three", feedURL: nil, role: "viewer")
        ]
        var local = Show(title: "One")
        local.feedURL = "https://one.example.com/feed.xml"
        #expect(account.suggestedShow(for: local, documentShowID: local.id, among: shows)?.slug == "one")
        account.remember(showSlug: "two", for: local.id)
        #expect(account.suggestedShow(for: local, documentShowID: local.id, among: shows)?.slug == "two")
        // A show the account can only view is never offered.
        account.remember(showSlug: "three", for: local.id)
        #expect(account.suggestedShow(for: local, documentShowID: local.id, among: shows)?.slug == "one")
    }
}

/// A thread-safe counter for stub handlers.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return count - 1
    }
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }
}
