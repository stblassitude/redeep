import Foundation
import Security

/// Connection passwords in the user's login keychain: one generic-password
/// item per saved connection, with the app's identifier as service and the
/// connection's ID as account. The label names the connection, so the item
/// can be recognized in Keychain Access.
enum PasswordStore {
    struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? String(localized: "error \(status)")
            return String(localized: "The password could not be saved in the keychain: \(message)")
        }
    }

    private static let service = AppPaths.identifier

    /// The stored password, or nil when there is none (or the keychain
    /// cannot be read — the session then connects without a password).
    static func password(for id: UUID) -> String? {
        var query = baseQuery(for: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound {
                print("PasswordStore: reading the password failed: \(status)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Store the password, replacing an existing one. An empty password
    /// removes the item.
    static func setPassword(_ password: String, for id: UUID, label: String) throws {
        guard !password.isEmpty else {
            try deletePassword(for: id)
            return
        }
        let data = Data(password.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: label,
        ]
        var status = SecItemUpdate(baseQuery(for: id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery(for: id)
            item.merge(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Remove the password. No password stored is not an error.
    static func deletePassword(for id: UUID) throws {
        let status = SecItemDelete(baseQuery(for: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    /// The label shown in Keychain Access.
    static func label(for connection: SavedConnection) -> String {
        "Redeep: \(connection.displayName)"
    }

    private static func baseQuery(for id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
        ]
    }
}
