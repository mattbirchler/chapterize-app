//
//  BirchcastClient.swift
//  ChapterPod
//
//  A thin client for a Birchcast server's /api/v1 (github.com/mattbirchler,
//  hosted at birchcast.app, also self-hosted). It covers only what sending
//  an episode needs: device sign-in, the account's shows, creating a draft,
//  and the upload slot / confirm / status calls. Files never pass through
//  the API: `BirchcastTransfer` PUTs them straight to storage.
//
//  Everything here is `nonisolated`: the project defaults to MainActor, and
//  hashing a 150 MB MP3 on the main thread would stall the app.
//

import CryptoKit
import Foundation

/// An error from the server, or one shaped like it. Birchcast answers every
/// failure with a message and a hint saying what to do next; both are shown.
nonisolated struct BirchcastError: LocalizedError, Equatable, Sendable {
    var code: String
    var message: String
    var hint: String = ""
    var status: Int?

    var errorDescription: String? {
        hint.isEmpty ? message : "\(message) \(hint)"
    }

    /// The token was revoked, expired or never valid.
    var isUnauthorized: Bool { status == 401 }
    var isNotFound: Bool { status == 404 }

    static let notConnected = BirchcastError(
        code: "not_connected",
        message: "Chapterize isn't connected to Birchcast.",
        hint: "Connect your account in Settings."
    )
}

nonisolated struct BirchcastShow: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var title: String
    var feedURL: String?
    var role: String?

    /// Viewers can read a show but not add drafts to it.
    var canAddEpisodes: Bool { role != "viewer" }

    enum CodingKeys: String, CodingKey {
        case id, slug, title, role
        case feedURL = "feed_url"
    }
}

nonisolated struct BirchcastUser: Decodable, Equatable, Sendable {
    var email: String
    var name: String
}

nonisolated struct BirchcastWhoAmI: Decodable, Sendable {
    struct Token: Decodable, Sendable {
        /// "token:<id>", which is how the app finds its own token to revoke.
        var via: String
        var scopes: [String]?
    }
    var user: BirchcastUser
    var token: Token
}

nonisolated struct BirchcastEpisode: Decodable, Equatable, Sendable {
    var id: String
    var show: String
    var slug: String
    var status: String
    var title: String
}

nonisolated enum BirchcastFileKind: String, Sendable {
    case audio, image, transcript
}

nonisolated struct BirchcastAsset: Decodable, Equatable, Sendable {
    var id: String
    var kind: String
    /// pending, uploaded, verified or rejected.
    var status: String
    var error: String?
    var warnings: [String]?

    var isSettled: Bool { status == "verified" || status == "rejected" }
}

/// Where to PUT a file. Small files get one URL; files over the server's
/// multipart threshold (100 MB) get one URL per part.
nonisolated struct BirchcastUploadSlot: Decodable, Sendable {
    struct Part: Decodable, Sendable {
        var partNumber: Int
        var url: String
    }
    var uploadID: String
    var multipart: Bool
    var partSize: Int64?
    var parts: [Part]?
    var url: String?
    var headers: [String: String]?

    enum CodingKeys: String, CodingKey {
        case multipart, parts, url, headers
        case uploadID = "upload_id"
        case partSize = "part_size"
    }
}

nonisolated struct BirchcastDeviceCode: Decodable, Sendable {
    var deviceCode: String
    var userCode: String
    var verificationURL: String
    var interval: Double
    var expiresIn: Double

    enum CodingKeys: String, CodingKey {
        case interval
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURL = "verification_uri_complete"
        case expiresIn = "expires_in"
    }
}

nonisolated enum BirchcastDevicePoll: Equatable, Sendable {
    case pending
    case denied
    case expired
    case approved(token: String, user: BirchcastUser)
}

nonisolated struct BirchcastClient: Sendable {
    static let defaultServer = URL(string: "https://birchcast.app")!

    /// The scopes the app asks for. No "publish": everything it sends stays
    /// a draft, and a leaked token cannot put an episode in a feed.
    static let scopes = "read,write"

    let server: URL
    let token: String?
    var session: URLSession = BirchcastClient.apiSession

    private static let apiSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }()

    // MARK: - Server address

    /// Turns what someone typed ("birchcast.app", "https://pod.example.com/")
    /// into a server address. Plain http is accepted only for a server on
    /// this machine, which is how a development server is reached.
    static func normalizedServer(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let isLocal = host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost")
        guard scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.url
    }

    /// The page in Birchcast's admin where a draft is finished and published.
    func adminURL(show slug: String, episodeID: String) -> URL {
        server.appendingPathComponent("admin/shows/\(slug)/episodes/\(episodeID)")
    }

    // MARK: - Requests

    func makeRequest(
        _ method: String,
        _ path: String,
        query: [String: String] = [:],
        body: [String: Any]? = nil,
        headers: [String: String] = [:],
        anonymous: Bool = false
    ) throws -> URLRequest {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            throw BirchcastError(code: "bad_server", message: "The Birchcast server address isn't valid.")
        }
        parts.path = "/api/v1" + path
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = parts.url else {
            throw BirchcastError(code: "bad_server", message: "The Birchcast server address isn't valid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("chapterize-app", forHTTPHeaderField: "User-Agent")
        if !anonymous {
            guard let token, !token.isEmpty else { throw BirchcastError.notConnected }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Reads the server's `{error: {code, message, hint}}` body, or falls
    /// back to the status code when the answer is not Birchcast's JSON.
    static func error(status: Int, body: Data) -> BirchcastError {
        struct Envelope: Decodable {
            struct Body: Decodable {
                var code: String?
                var message: String?
                var hint: String?
            }
            var error: Body
        }
        if let parsed = try? JSONDecoder().decode(Envelope.self, from: body),
           let message = parsed.error.message, !message.isEmpty {
            return BirchcastError(code: parsed.error.code ?? "error", message: message,
                                  hint: parsed.error.hint ?? "", status: status)
        }
        return BirchcastError(code: "http", message: "Birchcast answered with status \(status).",
                              hint: "Check the server address in Settings.", status: status)
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type = T.self) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw BirchcastError(code: "network",
                                 message: "Couldn't reach \(server.host ?? "Birchcast"): \(error.localizedDescription)",
                                 hint: "Check your connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, body: data) }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BirchcastError(code: "bad_response",
                                 message: "Birchcast sent an answer Chapterize couldn't read.",
                                 hint: "Check the server address in Settings.", status: status)
        }
    }

    // MARK: - Sign-in

    func startDeviceSignIn(clientName: String) async throws -> BirchcastDeviceCode {
        try await send(makeRequest("POST", "/auth/device",
                                   body: ["client_name": clientName, "scopes": Self.scopes],
                                   anonymous: true))
    }

    func pollDeviceSignIn(deviceCode: String) async throws -> BirchcastDevicePoll {
        struct Answer: Decodable {
            var status: String
            var token: String?
            var user: BirchcastUser?
        }
        let answer: Answer = try await send(makeRequest("POST", "/auth/device/token",
                                                        body: ["device_code": deviceCode],
                                                        anonymous: true))
        switch answer.status {
        case "pending": return .pending
        case "denied": return .denied
        case "approved":
            guard let token = answer.token, let user = answer.user else { return .expired }
            return .approved(token: token, user: user)
        default: return .expired
        }
    }

    func whoAmI() async throws -> BirchcastWhoAmI {
        try await send(makeRequest("GET", "/whoami"))
    }

    /// Revokes one of the account's tokens. Used on Disconnect, so a token
    /// the app no longer holds stops working.
    func revokeToken(id: String) async throws {
        struct Answer: Decodable { var ok: Bool? }
        let _: Answer = try await send(makeRequest("DELETE", "/tokens/\(id)"))
    }

    // MARK: - Shows and episodes

    func shows() async throws -> [BirchcastShow] {
        struct Answer: Decodable { var shows: [BirchcastShow] }
        let answer: Answer = try await send(makeRequest("GET", "/shows"))
        return answer.shows
    }

    private struct EpisodeAnswer: Decodable { var episode: BirchcastEpisode }

    /// Creates a draft. Notes are left out on purpose, so the draft starts
    /// from the show's own notes template. The idempotency key makes a retry
    /// after a dropped connection return the first draft instead of a second.
    func createDraft(show slug: String, title: String, idempotencyKey: String) async throws -> BirchcastEpisode {
        let answer: EpisodeAnswer = try await send(makeRequest(
            "POST", "/shows/\(slug)/episodes",
            body: ["title": title],
            headers: ["Idempotency-Key": idempotencyKey]
        ))
        return answer.episode
    }

    func episode(id: String) async throws -> BirchcastEpisode {
        let answer: EpisodeAnswer = try await send(makeRequest("GET", "/episodes/\(id)"))
        return answer.episode
    }

    // MARK: - Uploads

    private struct AssetAnswer: Decodable { var asset: BirchcastAsset }

    func requestUpload(episodeID: String, kind: BirchcastFileKind, filename: String,
                       bytes: Int64, sha256: String) async throws -> BirchcastUploadSlot {
        try await send(makeRequest("POST", "/episodes/\(episodeID)/uploads", body: [
            "kind": kind.rawValue, "filename": filename, "bytes": bytes, "sha256": sha256
        ]))
    }

    /// Tells the server the bytes are in storage. It waits up to 30 seconds
    /// for its file checks before answering, so small files settle here.
    func completeUpload(id: String, parts: [(number: Int, etag: String)]) async throws -> BirchcastAsset {
        let body: [String: Any] = parts.isEmpty ? [:] : [
            "parts": parts.map { ["partNumber": $0.number, "etag": $0.etag] }
        ]
        var request = try makeRequest("POST", "/uploads/\(id)/complete", query: ["wait": "30"], body: body)
        request.timeoutInterval = 90
        let answer: AssetAnswer = try await send(request)
        return answer.asset
    }

    func upload(id: String) async throws -> BirchcastAsset {
        let answer: AssetAnswer = try await send(makeRequest("GET", "/uploads/\(id)"))
        return answer.asset
    }

    /// The whole upload of one file: slot, bytes, confirm, then wait for the
    /// server's checks. A rejected file throws with the server's reason.
    ///
    /// - Parameter progress: bytes sent so far and the file's size.
    func uploadFile(
        _ file: URL,
        kind: BirchcastFileKind,
        filename: String,
        episodeID: String,
        transfer: BirchcastTransfer,
        checkTimeout: TimeInterval = 600,
        pollInterval: TimeInterval = 2,
        progress: @escaping @Sendable (_ sent: Int64, _ total: Int64) -> Void = { _, _ in }
    ) async throws -> BirchcastAsset {
        let bytes = try Self.byteCount(of: file)
        let digest = try await Self.sha256(of: file)
        let slot = try await requestUpload(episodeID: episodeID, kind: kind, filename: filename,
                                           bytes: bytes, sha256: digest)
        progress(0, bytes)
        let parts = try await transfer.send(file, bytes: bytes, to: slot) { sent in progress(sent, bytes) }
        progress(bytes, bytes)

        var asset = try await completeUpload(id: slot.uploadID, parts: parts)
        let deadline = Date().addingTimeInterval(checkTimeout)
        while !asset.isSettled, Date() < deadline {
            try await Task.sleep(for: .seconds(pollInterval))
            asset = try await upload(id: slot.uploadID)
        }
        if asset.status == "rejected" {
            throw BirchcastError(code: "rejected",
                                 message: asset.error ?? "Birchcast's file checks rejected \(filename).",
                                 status: 422)
        }
        guard asset.status == "verified" else {
            throw BirchcastError(code: "timeout",
                                 message: "Birchcast is still checking \(filename).",
                                 hint: "Open the draft in Birchcast to see how it ended.")
        }
        return asset
    }

    // MARK: - File helpers

    static func byteCount(of file: URL) throws -> Int64 {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size > 0 else {
            throw BirchcastError(code: "empty_file", message: "\(file.lastPathComponent) is empty.")
        }
        return Int64(size)
    }

    /// Streamed, so a large episode is never held in memory, and run off the
    /// main actor.
    @concurrent
    static func sha256(of file: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Birchcast accepts only ASCII letters, digits, '-', '_' and '.' in a
    /// file name. The server cleans names too; doing it here keeps the name
    /// in storage predictable.
    static func safeFilename(_ name: String, extension ext: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            let ok = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" )
            if ok {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !out.isEmpty {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty { out = "episode" }
        return String(out.prefix(120)) + "." + ext
    }
}
