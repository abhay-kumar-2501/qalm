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
}
