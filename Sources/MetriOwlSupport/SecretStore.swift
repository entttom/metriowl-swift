import Foundation
import Security

/// Where the installation secret lives.
public protocol SecretStore: Sendable {
    func secret(account: String) -> String?
    func store(_ secret: String, account: String) throws
    func removeSecret(account: String)
}

/// The Keychain, readable after the first unlock and never moved to another device (backup, device transfer).
public struct KeychainSecretStore: SecretStore {
    public static var accessibility: String { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String }

    private let service: String
    private let useDataProtectionKeychain: Bool

    /// - Parameters:
    ///   - service: The Keychain service name.
    ///   - useDataProtectionKeychain: macOS only: the modern keychain that needs a signed app (always on iOS).
    public init(service: String = "com.metriowl.support", useDataProtectionKeychain: Bool = true) {
        self.service = service
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        #if os(macOS)
        if useDataProtectionKeychain { query[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return query
    }

    public func secret(account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func store(_ secret: String, account: String) throws {
        removeSecret(account: account)
        var query = baseQuery(account)
        query[kSecValueData as String] = Data(secret.utf8)
        query[kSecAttrAccessible as String] = Self.accessibility
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SupportError.transport("Keychain error \(status)")
        }
    }

    public func removeSecret(account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }
}

/// For tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func secret(account: String) -> String? { lock.withLock { values[account] } }
    public func store(_ secret: String, account: String) throws { lock.withLock { values[account] = secret } }
    public func removeSecret(account: String) { lock.withLock { values[account] = nil } }
}
