import Foundation
import Security

enum KeychainError: LocalizedError {
    case unreadable(OSStatus)
    case notSaved(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return String(localized: "Your saved sign-in can't be read right now. Unlock the phone and try again.")
        case .notSaved:
            return String(localized: "Couldn't save the sign-in on this phone. Try again.")
        }
    }
}

/// Stores the opaque Bearer session token in the device Keychain.
enum KeychainToken {
    private static var service: String {
        // Bundle.main.bundleIdentifier is always set in the app; the fallback
        // only mirrors the unsigned-local placeholder in project.yml.
        (Bundle.main.bundleIdentifier ?? "com.example.preworkout") + ".auth"
    }
    private static let account = "sessionToken"

    /// The stored token, or nil when nobody is signed in or the Keychain cannot be read now.
    static func get() -> String? {
        try? read()
    }

    /// Nil only when there is no token. Throws when the Keychain refuses to answer
    /// (e.g. before the first unlock after a restart): that is not a sign-out.
    static func read() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw KeychainError.unreadable(status)
        }
        let token = String(data: data, encoding: .utf8)
        return token?.isEmpty == false ? token : nil
    }

    static func set(_ token: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status != errSecSuccess {
            if status != errSecItemNotFound { SecItemDelete(baseQuery as CFDictionary) }
            let item = baseQuery.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.notSaved(status) }
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
