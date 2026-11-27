import Foundation
import Security

struct KeychainError: LocalizedError {
    let operation: String
    let key: String
    let status: OSStatus

    var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "no system message"
        return "Keychain \(operation) of \"\(key)\" failed (OSStatus \(status)): \(message)"
    }
}

/// Generic-password items scoped to this app, readable only while the device is unlocked
/// and never migrated to another device.
struct KeychainStore: Sendable {
    let service: String

    init(service: String = "com.ainanban.AiNanBan") {
        self.service = service
    }

    func read(_ key: String) throws -> Data? {
        var query = identity(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(operation: "read", key: key, status: status) }
        return result as? Data
    }

    func write(_ data: Data, for key: String) throws {
        let update = SecItemUpdate(
            identity(for: key) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(operation: "update", key: key, status: update) }

        var item = identity(for: key)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw KeychainError(operation: "add", key: key, status: add) }
    }

    func delete(_ key: String) throws {
        let status = SecItemDelete(identity(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(operation: "delete", key: key, status: status)
        }
    }

    private func identity(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}
