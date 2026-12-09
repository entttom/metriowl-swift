import XCTest
import Security
@testable import MetriOwlSupport

final class KeychainTests: XCTestCase {
    func testAccessibilityIsAfterFirstUnlockThisDeviceOnly() {
        XCTAssertEqual(KeychainSecretStore.accessibility, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertTrue(KeychainSecretStore.accessibility.hasSuffix("ThisDeviceOnly") || KeychainSecretStore.accessibility == "cku")
    }

    /// Writes to the real Keychain (the file keychain on macOS, where `swift test` is not signed) and reads the attribute back.
    func testStoreReadReplaceAndRemove() throws {
        let service = "com.metriowl.tests.\(UUID().uuidString)"
        let store = KeychainSecretStore(service: service, useDataProtectionKeychain: false)
        let account = "key|installation"
        defer { store.removeSecret(account: account) }
        do { try store.store("first", account: account) } catch { throw XCTSkip("Keychain is not available here: \(error)") }
        XCTAssertEqual(store.secret(account: account), "first")
        try store.store("second", account: account)
        XCTAssertEqual(store.secret(account: account), "second")

        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnAttributes as String: true]
        query[kSecAttrSynchronizable as String] = false
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let attributes = result as? [String: Any],
           let accessible = attributes[kSecAttrAccessible as String] as? String {
            XCTAssertEqual(accessible, KeychainSecretStore.accessibility)
        }

        store.removeSecret(account: account)
        XCTAssertNil(store.secret(account: account))
    }
}
