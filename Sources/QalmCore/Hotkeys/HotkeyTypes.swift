import Foundation

public struct HotkeyID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String              // "<feature>.<action>", e.g. "windows.leftHalf"
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

public struct HotkeyDescriptor: Sendable {
    public let id: HotkeyID
    public let title: String                 // shown in Settings
    public let feature: FeatureID
    public let defaultCombo: KeyCombo?
    public init(id: HotkeyID, title: String, feature: FeatureID, defaultCombo: KeyCombo?) {
        self.id = id
        self.title = title
        self.feature = feature
        self.defaultCombo = defaultCombo
    }
}

public enum HotkeyConflict: Equatable, Sendable {
    case reservedBySystem(name: String)            // static table, section 4.3 step 1
    case systemShortcutEnabled(name: String?)      // CopySymbolicHotKeys, step 2
    case duplicateInQalm(HotkeyID)                 // step 3
    case registrationFailed(osStatus: Int32)       // RegisterEventHotKey, step 4

    /// One-line explanation for logs and places that cannot look a shortcut up. Never shows an
    /// internal ID; use `explanation(titleOf:)` where the registry is at hand.
    public var message: String { explanation(titleOf: { _ in nil }) }

    /// One-line explanation for Settings and the status menu. `titleOf` gives the name the user
    /// sees for another qalm shortcut ("Show command bar"), never its internal ID.
    public func explanation(titleOf: (HotkeyID) -> String?) -> String {
        switch self {
        case .reservedBySystem(let name): return "Reserved: \(name)"
        case .systemShortcutEnabled(let name?): return "Used by a macOS shortcut: \(name)"
        case .systemShortcutEnabled(nil): return "Used by an enabled macOS keyboard shortcut"
        case .duplicateInQalm(let id):
            if let title = titleOf(id), !title.isEmpty { return "Already used by \(title)" }
            return "Already used by another qalm shortcut"
        case .registrationFailed(let status):
            return "macOS refused the shortcut (error \(status)); another app may be using it"
        }
    }
}

public enum HotkeyState: Equatable, Sendable {
    case active(KeyCombo)
    case unbound
    case featureDisabled(KeyCombo?)
    case suspended(KeyCombo)                       // frontmost app is on the exclusion list
    case conflict(KeyCombo, HotkeyConflict)

    /// The combo this state refers to, if any.
    public var combo: KeyCombo? {
        switch self {
        case .active(let c), .suspended(let c), .conflict(let c, _): return c
        case .featureDisabled(let c): return c
        case .unbound: return nil
        }
    }

    public var isConflict: Bool {
        if case .conflict = self { return true }
        return false
    }
}

@MainActor public protocol HotkeyRegistering: AnyObject {
    /// Declare once, in the feature's init. The centre registers and unregisters with the system.
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void)
    func state(of id: HotkeyID) -> HotkeyState
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { get }
    /// Dry run of the clash check. nil means the combo can be used.
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict?
    /// nil unbinds. Persists on success. Returns the resulting state.
    @discardableResult func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState
    func resetToDefault(_ id: HotkeyID) -> HotkeyState
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken
}
