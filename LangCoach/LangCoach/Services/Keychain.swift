import Foundation
import Security

/// Minimal Keychain wrapper for storing secrets (API keys, tokens).
///
/// Items are saved as **synchronizable** when possible, so with iCloud Keychain
/// turned on a key entered on the Mac is already there on the iPhone
/// (end-to-end encrypted by Apple; nothing of ours is involved). Builds that
/// can't use the synced keychain (unsigned developer builds) fall back to a
/// local item, and reads find either kind.
enum Keychain {
    private static let service = "com.byisaacs.LangCoach"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    static func set(_ value: String, account: String, synchronizable: Bool = true) -> Bool {
        // Remove any existing item (synced or local) first.
        delete(account: account)
        guard !value.isEmpty else { return true }

        var query = baseQuery(account: account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if synchronizable {
            var synced = query
            synced[kSecAttrSynchronizable as String] = true
            if SecItemAdd(synced as CFDictionary, nil) == errSecSuccess { return true }
        }
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func get(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        var query = baseQuery(account: account)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
    }
}
