import Foundation

public struct SettingKey<Value: Codable & Sendable & Equatable>: Sendable {
    public let name: String                  // "<feature>.<name>", e.g. "clipboard.maxItems"
    public let defaultValue: Value
    public init(_ name: String, default defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }
}

@MainActor public protocol SettingsStoring: AnyObject {
    func get<V>(_ key: SettingKey<V>) -> V
    func set<V>(_ key: SettingKey<V>, _ value: V)
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken
}

public protocol SecretStoring: Sendable {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
    /// True when a non-empty value is stored for `account`. Implementations should answer
    /// without reading the secret itself; errors count as "not stored".
    func exists(account: String) -> Bool
}

public extension SecretStoring {
    /// Fallback for stores that cannot check presence cheaply: reads the value.
    func exists(account: String) -> Bool {
        guard let value = (try? read(account: account)) ?? nil else { return false }
        return !value.isEmpty
    }
}

public extension Notification.Name {
    /// Posted on the default center after `KeychainStore` writes or deletes a secret.
    /// `userInfo["account"]` is the account name. The value itself is never included.
    static let secretStoreDidChange = Notification.Name("dev.avionics.secretStoreDidChange")
}
