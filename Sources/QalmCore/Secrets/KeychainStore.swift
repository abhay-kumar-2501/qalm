import Foundation
import Security
import Synchronization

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

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
    }

    private func baseQuery(account: String) -> [String: Any] {
        Self.baseQuery(service: service, account: account)
    }

    static func baseQuery(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Protection attributes for the stored key: readable only while the Mac is unlocked, never
    /// migrated to another device through a backup, never synced through iCloud Keychain.
    ///
    /// `kSecUseDataProtectionKeychain` is deliberately absent: it needs an application-identifier
    /// entitlement from a provisioning profile, which the ad-hoc signed build does not have.
    /// A pure function so a test can assert on it without touching the real Keychain.
    static func protectionAttributes() -> [String: Any] {
        [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
         kSecAttrSynchronizable as String: false]
    }

    /// True when a stored item's accessibility is weaker than (or not reported as)
    /// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
    static func needsAccessibilityUpgrade(_ accessible: String?) -> Bool {
        accessible != kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
    }

    /// Items whose upgrade was already tried in this process (`service/account`).
    private static let upgradeAttempted = Mutex<Set<String>>([])

    /// Attributes for `SecItemAdd`: the base query, the secret and the protection attributes.
    static func addAttributes(service: String, account: String, data: Data) -> [String: Any] {
        var attributes = baseQuery(service: service, account: account)
        attributes[kSecValueData as String] = data
        attributes.merge(protectionAttributes()) { _, new in new }
        return attributes
    }

    /// Attributes for `SecItemUpdate` when the secret is saved: the new data plus the protection
    /// attributes, which also migrates an item saved with the old, weaker accessibility.
    static func updateAttributes(data: Data) -> [String: Any] {
        var attributes = protectionAttributes()
        attributes[kSecValueData as String] = data
        return attributes
    }

    public func read(account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data else { return nil }
            // Items saved before the this-device-only change are upgraded in place, at most once per
            // account per process: the key is read on every request, and an attribute update is a
            // keychain write that must not repeat on that hot path.
            let accessible = item[kSecAttrAccessible as String] as? String
            if Self.needsAccessibilityUpgrade(accessible),
               Self.upgradeAttempted.withLock({ $0.insert("\(service)/\(account)").inserted }) {
                _ = SecItemUpdate(baseQuery(account: account) as CFDictionary, Self.protectionAttributes() as CFDictionary)
            }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    /// Checks for the item's attributes only: the secret is not decrypted or returned.
    public func exists(account: String) -> Bool { presence(account: account) == .stored }

    /// Like `exists`, but tells "no item" apart from "the keychain didn't answer" (locked, denied).
    public func presence(account: String) -> SecretPresence {
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return Self.presence(for: SecItemCopyMatching(query as CFDictionary, &result))
    }

    static func presence(for status: OSStatus) -> SecretPresence {
        switch status {
        case errSecSuccess: .stored
        case errSecItemNotFound: .absent
        default: .unreadable
        }
    }

    private func postChange(account: String) {
        NotificationCenter.default.post(name: .secretStoreDidChange, object: nil, userInfo: ["account": account])
    }

    public func write(_ value: String, account: String) throws {
        defer { postChange(account: account) }
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let status = SecItemUpdate(query as CFDictionary, Self.updateAttributes(data: data) as CFDictionary)
        if status == errSecItemNotFound {
            let add = Self.addAttributes(service: service, account: account, data: data)
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func delete(account: String) throws {
        defer { postChange(account: account) }
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

/// Whether a secret is stored, with "couldn't tell" kept apart from "no".
public enum SecretPresence: Sendable, Equatable {
    case stored
    case absent
    /// The keychain didn't answer (locked, access denied): the key may well be there.
    case unreadable
}

/// A secret store that can say when it couldn't check, so the UI never claims "no key" on an error.
public protocol SecretPresenceChecking: SecretStoring {
    func presence(account: String) -> SecretPresence
}

extension KeychainStore: SecretPresenceChecking {}
