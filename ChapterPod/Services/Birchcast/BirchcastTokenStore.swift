//
//  BirchcastTokenStore.swift
//  ChapterPod
//
//  Where the Birchcast API token lives: the Keychain, one item per server.
//  A protocol so tests can use memory and never touch the real Keychain
//  (unit tests run inside the app).
//

import Foundation
import Security

nonisolated protocol BirchcastTokenStore: Sendable {
    func token(for server: URL) -> String?
    /// Returns false when the token could not be saved.
    @discardableResult
    func setToken(_ token: String?, for server: URL) -> Bool
}

nonisolated struct KeychainBirchcastTokenStore: BirchcastTokenStore {
    private static let service = "birchtree.ChapterPod.birchcast"

    private func query(for server: URL) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: server.absoluteString
        ]
    }

    func token(for server: URL) -> String? {
        var query = query(for: server)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func setToken(_ token: String?, for server: URL) -> Bool {
        let query = query(for: server)
        SecItemDelete(query as CFDictionary)
        guard let token, let data = token.data(using: .utf8) else { return true }
        var item = query
        item[kSecValueData as String] = data
        // Readable after the first unlock, so an upload confirmed in the
        // background on a locked phone still has its token.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// For tests and previews.
nonisolated final class MemoryBirchcastTokenStore: BirchcastTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [URL: String] = [:]

    func token(for server: URL) -> String? {
        lock.lock(); defer { lock.unlock() }
        return tokens[server]
    }

    @discardableResult
    func setToken(_ token: String?, for server: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        tokens[server] = token
        return true
    }
}
