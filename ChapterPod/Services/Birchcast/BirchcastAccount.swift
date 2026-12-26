//
//  BirchcastAccount.swift
//  ChapterPod
//
//  The connected Birchcast account: which server, who is signed in, and the
//  token (in the Keychain). Signing in uses Birchcast's device flow, the one
//  its CLI uses: the app asks for a code, opens the approval page in the
//  browser, and polls until the person approves there. A token pasted from
//  Birchcast's admin works too.
//
//  Each device connects on its own. Nothing here syncs over iCloud.
//

import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class BirchcastAccount: ObservableObject {

    static let shared: BirchcastAccount = {
        #if DEBUG
        // For trying the feature against a development server without
        // touching the real settings or Keychain: name the server and a
        // token in the environment and the account lives in memory only.
        let env = ProcessInfo.processInfo.environment
        if let text = env["BIRCHCAST_DEBUG_URL"], let server = BirchcastClient.normalizedServer(text),
           let defaults = UserDefaults(suiteName: "birchcast-debug-\(UUID().uuidString)") {
            let tokens = MemoryBirchcastTokenStore()
            if let token = env["BIRCHCAST_DEBUG_TOKEN"] {
                tokens.setToken(token, for: server)
                defaults.set("Debug Account", forKey: Key.name)
                defaults.set("debug@example.com", forKey: Key.email)
            }
            defaults.set(server.absoluteString, forKey: Key.server)
            return BirchcastAccount(defaults: defaults, tokens: tokens)
        }
        #endif
        return BirchcastAccount()
    }()

    struct Connection: Equatable {
        var server: URL
        var name: String
        var email: String
    }

    enum SignIn: Equatable {
        case idle
        /// Waiting for approval in the browser. The code is shown so it can
        /// be checked against the one on Birchcast's page.
        case waiting(code: String, url: URL)
        case checkingToken
        case failed(String)
    }

    @Published private(set) var connection: Connection?
    @Published private(set) var signIn: SignIn = .idle
    /// The account's shows, as of the last `refreshShows()`.
    @Published private(set) var shows: [BirchcastShow] = []

    var isConnected: Bool { connection != nil }

    private let defaults: UserDefaults
    private let tokens: BirchcastTokenStore
    private let session: URLSession?
    private var signInTask: Task<Void, Never>?

    private enum Key {
        static let server = "birchcastServer"
        static let name = "birchcastUserName"
        static let email = "birchcastUserEmail"
        static let showForShow = "birchcastShowForShow"
        static let lastShow = "birchcastLastShow"
    }

    init(defaults: UserDefaults = .standard,
         tokens: BirchcastTokenStore = KeychainBirchcastTokenStore(),
         session: URLSession? = nil) {
        self.defaults = defaults
        self.tokens = tokens
        self.session = session
        if let text = defaults.string(forKey: Key.server), let server = URL(string: text),
           tokens.token(for: server) != nil {
            connection = Connection(server: server,
                                    name: defaults.string(forKey: Key.name) ?? "",
                                    email: defaults.string(forKey: Key.email) ?? "")
        }
    }

    /// The server last connected to, to prefill the field in Settings.
    var lastServer: URL {
        defaults.string(forKey: Key.server).flatMap(URL.init(string:)) ?? BirchcastClient.defaultServer
    }

    private func makeClient(server: URL, token: String?) -> BirchcastClient {
        var client = BirchcastClient(server: server, token: token)
        if let session { client.session = session }
        return client
    }

    /// A client for the connected account, or nil when not connected.
    var client: BirchcastClient? {
        guard let connection, let token = tokens.token(for: connection.server) else { return nil }
        return makeClient(server: connection.server, token: token)
    }

    // MARK: - Connecting

    static var clientName: String {
        #if os(macOS)
        return "Chapterize for Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "Chapterize for iPad" : "Chapterize for iPhone"
        #endif
    }

    /// Starts the browser sign-in. `open` shows the approval page; it is a
    /// parameter so tests do not launch a browser.
    func connect(server: URL, pollEvery: TimeInterval? = nil, open: @escaping (URL) -> Void = BirchcastAccount.openInBrowser) {
        signInTask?.cancel()
        let client = makeClient(server: server, token: nil)
        signIn = .checkingToken
        signInTask = Task { [weak self] in
            do {
                let code = try await client.startDeviceSignIn(clientName: Self.clientName)
                guard let self, !Task.isCancelled else { return }
                guard let url = URL(string: code.verificationURL) else {
                    self.signIn = .failed("Birchcast didn't send a sign-in page.")
                    return
                }
                self.signIn = .waiting(code: code.userCode, url: url)
                open(url)
                let deadline = Date().addingTimeInterval(code.expiresIn)
                let interval = pollEvery ?? max(code.interval, 1)
                while Date() < deadline {
                    try await Task.sleep(for: .seconds(interval))
                    switch try await client.pollDeviceSignIn(deviceCode: code.deviceCode) {
                    case .pending:
                        continue
                    case .denied:
                        self.signIn = .failed("The request was declined in Birchcast.")
                        return
                    case .expired:
                        self.signIn = .failed("The sign-in code expired. Try connecting again.")
                        return
                    case .approved(let token, let user):
                        self.finishConnecting(server: server, token: token, user: user)
                        return
                    }
                }
                self.signIn = .failed("The sign-in code expired. Try connecting again.")
            } catch is CancellationError {
                // Cancelled from the UI; the state was already reset.
            } catch {
                self?.signIn = .failed(error.localizedDescription)
            }
        }
    }

    /// Connects with a token created in Birchcast's admin. It is checked
    /// against the server before it is saved.
    func connect(server: URL, token: String) {
        signInTask?.cancel()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            signIn = .failed("Paste a token first.")
            return
        }
        signIn = .checkingToken
        let client = makeClient(server: server, token: token)
        signInTask = Task { [weak self] in
            do {
                let me = try await client.whoAmI()
                guard let self, !Task.isCancelled else { return }
                if let scopes = me.token.scopes, !scopes.contains("write") {
                    self.signIn = .failed("That token can't create drafts. Make one with the write scope.")
                    return
                }
                self.finishConnecting(server: server, token: token, user: me.user)
            } catch is CancellationError {
            } catch {
                self?.signIn = .failed(error.localizedDescription)
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signIn = .idle
    }

    private func finishConnecting(server: URL, token: String, user: BirchcastUser) {
        guard tokens.setToken(token, for: server) else {
            signIn = .failed("Chapterize couldn't save the token to the Keychain.")
            return
        }
        defaults.set(server.absoluteString, forKey: Key.server)
        defaults.set(user.name, forKey: Key.name)
        defaults.set(user.email, forKey: Key.email)
        connection = Connection(server: server, name: user.name, email: user.email)
        signIn = .idle
        shows = []
        Task { try? await refreshShows() }
    }

    /// Forgets the account on this device and revokes its token on the
    /// server, so the token stops working everywhere.
    func disconnect() {
        signInTask?.cancel()
        signInTask = nil
        let client = self.client
        if let connection { tokens.setToken(nil, for: connection.server) }
        defaults.removeObject(forKey: Key.name)
        defaults.removeObject(forKey: Key.email)
        connection = nil
        shows = []
        signIn = .idle
        guard let client else { return }
        Task {
            guard let me = try? await client.whoAmI(), me.token.via.hasPrefix("token:") else { return }
            try? await client.revokeToken(id: String(me.token.via.dropFirst("token:".count)))
        }
    }

    /// The server said the token is no longer valid. Drops the connection
    /// so the UI asks to connect again instead of failing the same way.
    func tokenWasRejected() {
        if let connection { tokens.setToken(nil, for: connection.server) }
        connection = nil
        shows = []
    }

    // MARK: - Shows

    @discardableResult
    func refreshShows() async throws -> [BirchcastShow] {
        guard let client else { throw BirchcastError.notConnected }
        do {
            let fetched = try await client.shows()
            shows = fetched
            return fetched
        } catch let error as BirchcastError where error.isUnauthorized {
            tokenWasRejected()
            throw error
        }
    }

    /// The Birchcast show remembered for a Chapterize show (or, with no
    /// linked show, the one used last).
    func rememberedShowSlug(for showID: UUID?) -> String? {
        if let showID {
            let map = defaults.dictionary(forKey: Key.showForShow) as? [String: String]
            return map?[showID.uuidString]
        }
        return defaults.string(forKey: Key.lastShow)
    }

    func remember(showSlug: String, for showID: UUID?) {
        defaults.set(showSlug, forKey: Key.lastShow)
        guard let showID else { return }
        var map = defaults.dictionary(forKey: Key.showForShow) as? [String: String] ?? [:]
        map[showID.uuidString] = showSlug
        defaults.set(map, forKey: Key.showForShow)
    }

    /// Picks the Birchcast show an episode belongs to without asking: the
    /// one remembered for its Chapterize show, else the one whose feed or
    /// title matches that show, else the only show there is.
    func suggestedShow(for show: Show?, documentShowID: UUID?, among candidates: [BirchcastShow]) -> BirchcastShow? {
        let writable = candidates.filter(\.canAddEpisodes)
        if let slug = rememberedShowSlug(for: documentShowID),
           let remembered = writable.first(where: { $0.slug == slug }) {
            return remembered
        }
        if let show, let match = Self.match(feedURL: show.feedURL, title: show.title, in: writable) {
            return match
        }
        return writable.count == 1 ? writable.first : nil
    }

    /// Feed address first (ignoring scheme, case and a trailing slash), then
    /// an exact title, for a show whose directory listing still carries an
    /// older feed address.
    nonisolated static func match(feedURL: String?, title: String, in shows: [BirchcastShow]) -> BirchcastShow? {
        if let wanted = feedKey(feedURL),
           let byFeed = shows.first(where: { feedKey($0.feedURL) == wanted }) {
            return byFeed
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return nil }
        let byTitle = shows.filter { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name }
        return byTitle.count == 1 ? byTitle.first : nil
    }

    private nonisolated static func feedKey(_ text: String?) -> String? {
        guard let text, let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased() else { return nil }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + path.lowercased()
    }

    // MARK: - Browser

    nonisolated static func openInBrowser(_ url: URL) {
        Task { @MainActor in
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
        }
    }
}
