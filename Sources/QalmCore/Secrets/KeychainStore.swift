import Foundation
import Security

public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
    public var description: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain error \(status): \(text)"
    }
}

/// Generic passwords in the login Keychain, service `dev.qalm.qalm`.
public struct KeychainStore: SecretStoring {
    public static let defaultService = "dev.qalm.qalm"
    /// Account under which the Anthropic API key is stored.
    public static let anthropicAPIKeyAccount = "anthropic-api-key"

    public let service: String
    /// New items are `WhenUnlockedThisDeviceOnly` and never synchronised (the vault's secrets).
    public let thisDeviceOnly: Bool

    public init(service: String = KeychainStore.defaultService, thisDeviceOnly: Bool = false) {
        self.service = service
        self.thisDeviceOnly = thisDeviceOnly
    }

    private func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read(account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    /// Checks for the item's attributes only: the secret is not decrypted or returned.
    public func exists(account: String) -> Bool {
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    private func postChange(account: String) {
        NotificationCenter.default.post(name: .secretStoreDidChange, object: nil, userInfo: ["account": account])
    }

    public func write(_ value: String, account: String) throws {
        defer { postChange(account: account) }
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            try add(value, account: account)
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    /// Adds a new item; never replaces one (an existing item throws errSecDuplicateItem).
    public func add(_ value: String, account: String) throws {
        var add = baseQuery(account: account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = thisDeviceOnly ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                                                           : kSecAttrAccessibleWhenUnlocked
        if thisDeviceOnly { add[kSecAttrSynchronizable as String] = false }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Account names of every item under `service` (attributes only, no secret is read).
    public func accounts() throws -> [String] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }

    public func delete(account: String) throws {
        defer { postChange(account: account) }
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}
